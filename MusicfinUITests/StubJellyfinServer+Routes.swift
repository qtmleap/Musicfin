import Foundation
import Synchronization

// MARK: - ルーティング

nonisolated extension StubJellyfinServer {
    func respond(to request: Request) -> Response {
        let path = request.segments
        let isRead = request.method == "GET" || request.method == "HEAD"
        let isWrite = request.method == "POST" || request.method == "DELETE"

        if isOffline { return .empty(503) }
        // 正しいヘッダーが添えてあっても断る。見逃すと、旧来の名前を送り続ける後戻りがヘッダーに隠れて残る。
        guard request.query["api_key"] == nil else { return .empty(401) }
        guard Self.isPublic(path) || Self.token(in: request) == activeToken else { return .empty(401) }
        if let response = respondToPlaylists(request) { return response }
        if isRead, path.count == 3, path[0] == "Items", path[2] == "Download" {
            return download(path[1])
        }
        if isRead, path == ["System", "Info", "Public"] {
            return .json([
                "ServerName": "Stub Jellyfin", "Version": "10.10.0", "Id": "stub-server-1",
                "StartupWizardCompleted": true,
            ])
        }
        if path.first == "QuickConnect" || path == ["Users", "AuthenticateWithQuickConnect"] {
            return quickConnect(request)
        }
        if request.method == "POST", path == ["Users", "AuthenticateByName"] {
            return authenticate(request.body)
        }
        if isRead, path == ["Items"] {
            return items(request.query)
        }
        if isRead, path == ["MusicGenres"] {
            return musicGenres()
        }
        if isRead, path.count == 3, path[0] == "Items", path[2] == "InstantMix" {
            return instantMix(from: path[1], query: request.query)
        }
        if isRead, path == ["Artists", "AlbumArtists"] {
            return page(library.artists, query: request.query)
        }
        if isRead, path.count == 2, path[0] == "Items" {
            guard let item = playlistItems.first(where: { $0.id == path[1] }) ?? library.itemsByID[path[1]] else {
                return .empty(404)
            }
            return .json(item.json(isFavorite: favoriteIDs.contains(item.id)))
        }
        if isRead, path.count == 4, path[0] == "Items", path[2] == "Images", path[3] == "Primary" {
            return Response(headers: ["Content-Type": "image/png"], body: artwork(for: path[1]))
        }
        if isRead, Self.isAudioStream(path) {
            return audioResponse(range: request.headers["range"])
        }
        if isRead, path.count == 3, path[0] == "Audio", path[2] == "Lyrics" {
            return lyrics()
        }
        if isWrite, path.count >= 2, path[0] == "Sessions", path[1] == "Playing" {
            return .empty(204)
        }
        if isWrite, let itemID = Self.favoriteItemID(path) {
            return setFavorite(request.method == "POST", itemID: itemID)
        }
        return .empty(404)
    }

    // MARK: - 認証

    /// 実サーバーがトークンなしで応える経路。画像もここに含まれ、失効しても 401 にはならない。
    private static func isPublic(_ path: [String]) -> Bool {
        path == ["System", "Info", "Public"] || path.first == "QuickConnect"
            || path == ["Users", "AuthenticateByName"] || path == ["Users", "AuthenticateWithQuickConnect"]
            || (path.count >= 3 && path[0] == "Items" && path[2] == "Images")
    }

    /// 再生器はヘッダーを付けられないので、音声の配信だけはクエリのトークンを認める。
    /// 他の経路でも認めると、ヘッダーを付け忘れた要求が通ってしまう。
    private static func token(in request: Request) -> String? {
        if let match = request.headers["authorization"]?.firstMatch(of: /Token="([^"]*)"/) { return String(match.1) }
        return isAudioStream(request.segments) ? request.query["apikey"] : nil
    }

    private static func isAudioStream(_ path: [String]) -> Bool {
        path.count == 3 && path[0] == "Audio" && path[2] == "universal"
    }

    private func authenticate(_ body: Data) -> Response {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        guard object?["Username"] as? String == Self.username, object?["Pw"] as? String == Self.password else {
            return .empty(401)
        }
        return authenticated
    }

    private var authenticated: Response {
        .json([
            "User": ["Id": "user-1", "Name": Self.username],
            "AccessToken": activeToken,
            "ServerId": "stub-server-1",
        ])
    }

    /// 承認は最後に発行したコードだけに効かせる。取り消した試行を引き継ぐ不具合を、承認済みとして通さないため。
    private func quickConnect(_ request: Request) -> Response {
        switch (request.method, request.segments.last) {
        case ("GET", "Enabled"):
            // 有効と答えないと Quick Connect の入口が出ない。断片の `true` は `JSONSerialization` では書き出せない。
            return Response(headers: ["Content-Type": "application/json"], body: Data("true".utf8))
        case ("POST", "Initiate"):
            let attempt = state.withLock { state in
                state.quickConnectAttempts += 1
                return state.quickConnectAttempts
            }
            return .json(Self.quickConnectStatus(attempt: attempt, isApproved: false))
        case ("GET", "Connect"):
            let secret = request.query["secret"]
            return state.withLock { state in
                let issued = (1...max(1, state.quickConnectAttempts)).first { Self.secret(attempt: $0) == secret }
                guard state.quickConnectAttempts > 0, let issued else { return .empty(404) }
                let isApproved = state.isQuickConnectApproved && issued == state.quickConnectAttempts
                return .json(Self.quickConnectStatus(attempt: issued, isApproved: isApproved))
            }
        case ("POST", "AuthenticateWithQuickConnect"):
            let object = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
            let secret = object?["Secret"] as? String
            let isValid = state.withLock { state in
                state.isQuickConnectApproved && state.quickConnectAttempts > 0
                    && secret == Self.secret(attempt: state.quickConnectAttempts)
            }
            return isValid ? authenticated : .empty(401)
        default:
            // 10.9 以降と同じく、GET での開始などは受け付けない。
            return .empty(405)
        }
    }

    private static func secret(attempt: Int) -> String { "stub-secret-\(attempt)" }

    /// 画面で見分けられるよう、試行ごとに違う 6 桁にする。
    static func quickConnectCode(attempt: Int) -> String { String(100_000 + attempt * 111) }

    private static func quickConnectStatus(attempt: Int, isApproved: Bool) -> [String: Any] {
        ["Authenticated": isApproved, "Secret": secret(attempt: attempt), "Code": quickConnectCode(attempt: attempt)]
    }

    // MARK: - 一覧

    private func items(_ query: [String: String]) -> Response {
        let kinds = Set(
            (query["includeitemtypes"] ?? "").split(separator: ",").compactMap { StubItem.Kind(rawValue: String($0)) })
        if let term = query["searchterm"] {
            if shouldFailSearch { return .empty(500) }
            let candidates = library.tracksByName + library.albumsByName + library.artists + playlistItems
            return page(candidates.filter { kinds.contains($0.kind) && matches($0, term: term) }, query: query)
        }
        if let parent = query["parentid"] {
            return page(playlistTracks(parent) ?? library.tracksByContainer[parent] ?? [], query: query)
        }
        if let artistID = query["albumartistids"] {
            return page(library.albumsByName.filter { $0.artistID == artistID }, query: query)
        }
        if let genreID = query["genreids"] {
            return page(albums(inGenre: genreID, kinds: kinds), query: query)
        }
        if let artistID = query["artistids"] {
            return page(items(byArtist: artistID, kinds: kinds), query: query)
        }
        if let filters = query["filters"] {
            // 再生履歴は空にして、ホームの内容を最近追加とお気に入りだけに固定する。
            guard filters == "IsFavorite" else { return page([], query: query) }
            if shouldFailHomeFeed { return .empty(500) }
            let favorites = favoriteIDs
            let candidates = library.tracksByName + library.albumsByName
            return page(candidates.filter { kinds.contains($0.kind) && favorites.contains($0.id) }, query: query)
        }
        if kinds == [.audio] {
            return shouldFailSongs ? .empty(500) : page(tracks(sortedBy: query["sortby"] ?? ""), query: query)
        }
        if kinds == [.album] {
            return page(albums(sortedBy: query["sortby"] ?? "", order: query["sortorder"] ?? ""), query: query)
        }
        return page(kinds == [.playlist] ? playlistItems : [], query: query)
    }

    /// 実サーバーの曲の SortName は「0001 - 0003 - 曲名」なので、曲名順にはならない。
    /// 名前順で返すと、番号順のページに頼った画面の不具合を見逃す。
    private func tracks(sortedBy sort: String) -> [StubItem] {
        guard sort.hasPrefix("SortName") else { return library.tracksByName }
        // 名前順の並びを番号で束ねれば、比べ直さずに同じ番号の中が名前順になる。
        let groups = Dictionary(grouping: library.tracksByName, by: \.number)
        return groups.sorted { $0.key < $1.key }.flatMap(\.value)
    }

    private func albums(sortedBy sort: String, order: String) -> [StubItem] {
        func byName(_ left: StubItem, _ right: StubItem) -> Bool {
            left.name.localizedStandardCompare(right.name) == .orderedAscending
        }
        if sort == "DateCreated", order == "Descending" { return library.albums.reversed() }
        if sort.hasPrefix("AlbumArtist") {
            return library.albums.sorted {
                $0.artist == $1.artist
                    ? byName($0, $1) : $0.artist.localizedStandardCompare($1.artist) == .orderedAscending
            }
        }
        if sort.hasPrefix("ProductionYear") {
            return library.albums.sorted { $0.year == $1.year ? byName($0, $1) : $0.year > $1.year }
        }
        return library.albumsByName
    }

    /// アルバムだけは演者の名前でも見つかる。他の種別まで広げると、演者の名前で全曲が並んでしまう。
    private func matches(_ item: StubItem, term: String) -> Bool {
        item.name.localizedCaseInsensitiveContains(term)
            || (item.kind == .album && item.artist.localizedCaseInsensitiveContains(term))
    }

    private func albums(inGenre genreID: String, kinds: Set<StubItem.Kind>) -> [StubItem] {
        // アプリはサーバーの ID で引くが、名前で代用する呼び方も通す。
        let name = library.musicGenres.first { $0.id == genreID }?.name ?? genreID
        return kinds.contains(.album) ? library.albumsByName.filter { $0.genre == name } : []
    }

    private func items(byArtist artistID: String, kinds: Set<StubItem.Kind>) -> [StubItem] {
        let albums = library.albumsByName.filter { $0.artistID == artistID }
        // 曲は実サーバーと同じく、作品ごとに収録順で並べる。
        let tracks = albums.flatMap { library.tracksByContainer[$0.id] ?? [] }.sorted {
            ($0.albumName, $0.number) < ($1.albumName, $1.number)
        }
        return (kinds.contains(.album) ? albums : []) + (kinds.contains(.audio) ? tracks : [])
    }

    private func musicGenres() -> Response {
        let genres = isEmptyLibrary ? [] : library.musicGenres
        return .json(["Items": genres.map(\.json), "TotalRecordCount": genres.count, "StartIndex": 0])
    }

    /// 起点の曲を先頭に置き、残りは起点ごとに違う位置から並べる。乱数にしないのは、検証を再現できるようにするため。
    private func instantMix(from itemID: String, query: [String: String]) -> Response {
        guard let item = library.itemsByID[itemID] else { return .empty(404) }
        let seeds: [StubItem] =
            switch item.kind {
            case .audio: [item]
            case .album, .playlist: library.tracksByContainer[item.id] ?? []
            case .artist: items(byArtist: item.id, kinds: [.audio])
            }
        let all = library.tracksByName
        let start = all.firstIndex { $0.id == seeds.first?.id } ?? 0
        let seedIDs = Set(seeds.map(\.id))
        let others = (all[start...] + all[..<start]).filter { !seedIDs.contains($0.id) }
        return page(seeds + others, query: query)
    }

    /// 総数は切り出す前の件数で返す。アプリは続きの有無をこの値で決める。
    func page(_ items: [StubItem], query: [String: String]) -> Response {
        // 一覧の応答はすべてここを通るので、経路ごとの消し忘れが起きない。
        let items = isEmptyLibrary ? [] : items
        let start = max(0, Int(query["startindex"] ?? "") ?? 0)
        let limit = max(0, Int(query["limit"] ?? "") ?? items.count)
        let favorites = favoriteIDs
        // 無作為の指定はお気に入りの絞り込みとも組み合わさるので、切り出しの直前でまとめて混ぜる。
        let ordered = query["sortby"] == "Random" ? items.shuffled() : items
        return .json([
            "Items": ordered.dropFirst(start).prefix(limit).map { $0.json(isFavorite: favorites.contains($0.id)) },
            "TotalRecordCount": items.count,
            "StartIndex": start,
        ])
    }

    /// 曲やアーティストは自分の画像を持たないので、画像のあるアルバムを代わりに見せる。
    private func artwork(for id: String) -> Data {
        guard let item = library.itemsByID[id] else { return StubMedia.pixel }
        let albumID =
            switch item.kind {
            case .album: item.id
            case .audio: item.albumID
            case .artist: library.albums.first { $0.artistID == item.id }?.id
            case .playlist: library.tracksByContainer[item.id]?.first?.albumID
            }
        return albumID.flatMap { library.artworkByAlbum[$0] } ?? StubMedia.pixel
    }

    private func lyrics() -> Response {
        if shouldFailLyrics { return .empty(500) }
        switch lyricsMode {
        case .synced: return .json(StubMedia.lyrics(lineCount: library.lyricLineCount, isSynced: true))
        case .unsynced: return .json(StubMedia.lyrics(lineCount: library.lyricLineCount, isSynced: false))
        // 歌詞なしは Jellyfin と同じく 404 で表す。
        case .notFound: return .empty(404)
        case .serverError: return .empty(500)
        }
    }

    // MARK: - お気に入り

    /// アプリが使う 10.9 以降の経路と、旧来の経路の両方を受け付ける。
    static func favoriteItemID(_ path: [String]) -> String? {
        if path.count == 2, path[0] == "UserFavoriteItems" { return path[1] }
        if path.count == 4, path[0] == "Users", path[2] == "FavoriteItems" { return path[3] }
        return nil
    }

    private func setFavorite(_ isFavorite: Bool, itemID: String) -> Response {
        guard library.itemsByID[itemID] != nil else { return .empty(404) }
        // 失敗の判定と更新を分けると、切り替えと入れ違った要求が失敗しながら状態だけ変えてしまう。
        return state.withLock { state in
            guard !state.shouldFailFavorite else { return .empty(500) }
            if isFavorite {
                state.favoriteIDs.insert(itemID)
            } else {
                state.favoriteIDs.remove(itemID)
            }
            return .json(["IsFavorite": isFavorite, "ItemId": itemID])
        }
    }

    // MARK: - 音声

    /// ダウンロードは拡張子をヘッダーから決めるので、ファイル名と種別を添える。
    private func download(_ itemID: String) -> Response {
        if shouldFailAudio { return .empty(500) }
        guard library.itemsByID[itemID]?.kind == .audio else { return .empty(404) }
        let headers = ["Content-Type": "audio/wav", "Content-Disposition": "attachment; filename=\"\(itemID).wav\""]
        return Response(headers: headers, body: StubMedia.silentWAV)
    }

    /// AVPlayer は先頭 2 byte を試し読みしてから分割して取りに来るので、範囲指定に応える必要がある。
    /// 範囲を無視して 200 で全体を返すと、実物の再生器は「Operation Stopped」で曲を読めずに終わる。
    private func audioResponse(range: String?) -> Response {
        if shouldFailAudio { return .empty(500) }
        let audio = StubMedia.silentWAV
        var headers = ["Content-Type": "audio/wav", "Accept-Ranges": "bytes"]
        guard let range else { return Response(headers: headers, body: audio) }
        let size = audio.count
        guard let bytes = Self.byteRange(range, size: size) else {
            return Response(status: 416, headers: ["Content-Range": "bytes */\(size)"])
        }
        headers["Content-Range"] = "bytes \(bytes.lowerBound)-\(bytes.upperBound)/\(size)"
        return Response(status: 206, headers: headers, body: audio.subdata(in: Range(bytes)))
    }

    /// 単一の `a-`・`a-b`・`-n` だけを受け付ける。終端の超過は AVPlayer が使うので末尾へ丸める。
    private static func byteRange(_ header: String, size: Int) -> ClosedRange<Int>? {
        guard let match = header.wholeMatch(of: /bytes=([0-9]*)-([0-9]*)/) else { return nil }
        let (first, last) = (match.1, match.2)
        if first.isEmpty {
            guard let suffix = Int(last), suffix > 0 else { return nil }
            return max(size - suffix, 0)...(size - 1)
        }
        guard let start = Int(first), start < size else { return nil }
        if last.isEmpty { return start...(size - 1) }
        guard let end = Int(last), end >= start else { return nil }
        return start...min(end, size - 1)
    }
}
