import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 代役サーバーが返す 1 件。応答の辞書は `Sendable` ではないので、型付きで持って返すときに組み立てる。
nonisolated struct StubItem: Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case audio = "Audio"
        case album = "MusicAlbum"
        case artist = "MusicArtist"
        case playlist = "Playlist"
    }

    var id: String
    var name: String
    var kind: Kind
    var artist = ""
    var artistID = ""
    var albumID = ""
    var albumName = ""
    var number = 1
    var year = 2024
    var genre = ""
    var childCount = 0
    var imageTag = ""
    /// プレイリストの中の行の ID。収録曲として返すときだけ入れる。
    var playlistItemID = ""

    /// お気に入りはテスト中に変わるので、固定データには持たせず呼び出し側から受け取る。
    func json(isFavorite: Bool) -> [String: Any] {
        var object: [String: Any] = [
            "Id": id, "Name": name, "Type": kind.rawValue, "UserData": ["IsFavorite": isFavorite],
        ]
        switch kind {
        case .audio:
            object.merge([
                "Album": albumName, "AlbumId": albumID, "AlbumArtist": artist, "Artists": [artist],
                "IndexNumber": number, "ParentIndexNumber": 1,
                "RunTimeTicks": Int64(StubMedia.trackSeconds) * 10_000_000, "AlbumPrimaryImageTag": imageTag,
            ]) { $1 }
        case .album:
            object.merge([
                "AlbumArtist": artist, "ProductionYear": year, "Genres": [genre], "ChildCount": childCount,
                "ImageTags": ["Primary": imageTag],
            ]) { $1 }
        case .playlist:
            object["ChildCount"] = childCount
        case .artist:
            break
        }
        if !playlistItemID.isEmpty { object["PlaylistItemId"] = playlistItemID }
        // アプリはこの ID でアーティスト詳細へ移る。名前だけの応答では、その導線が画面に出ない。
        if !artistID.isEmpty {
            let pair = [["Id": artistID, "Name": artist]]
            object["AlbumArtists"] = pair
            object["ArtistItems"] = pair
        }
        return object
    }
}

/// テスト中に作り替えられるプレイリスト。蔵書は不変なので、曲の ID と並びだけを別に持つ。
nonisolated struct StubPlaylist: Sendable {
    struct Entry: Sendable {
        var entryID: String
        var trackID: String
    }

    var id: String
    var name: String
    var entries: [Entry]

    init(id: String, name: String, trackIDs: [String]) {
        self.id = id
        self.name = name
        entries = trackIDs.map { Entry(entryID: UUID().uuidString, trackID: $0) }
    }

    var item: StubItem { StubItem(id: id, name: name, kind: .playlist, childCount: entries.count) }

    /// 行の ID を振り直す。並べ替えの後に古い ID を使い回すアプリを見逃さないため。
    mutating func renumber() {
        entries = entries.map { Entry(entryID: UUID().uuidString, trackID: $0.trackID) }
    }
}

/// ジャンルは作品ではないので、`StubItem` の種類には加えず別に持つ。
nonisolated struct StubGenre: Sendable {
    var id: String
    var name: String

    var json: [String: Any] { ["Id": id, "Name": name, "Type": "MusicGenre"] }
}

/// 代役サーバーの蔵書。検索や絞り込みのたびに並べ替えないよう、並びと索引を生成時に確定させる。
nonisolated struct StubLibrary: Sendable {
    /// 追加した順。`DateCreated` の並びはこの逆順になる。
    let albums: [StubItem]
    let albumsByName: [StubItem]
    let tracksByName: [StubItem]
    let artists: [StubItem]
    let playlists: [StubItem]
    let musicGenres: [StubGenre]
    let tracksByContainer: [String: [StubItem]]
    let itemsByID: [String: StubItem]
    let initialFavorites: Set<String>
    let artworkByAlbum: [String: Data]
    let lyricLineCount: Int

    private init(
        albums: [StubItem], tracks: [StubItem], artists: [StubItem], playlists: [StubItem] = [],
        playlistTracks: [String: [StubItem]] = [:], favorites: Set<String> = [], artwork: [String: Data] = [:],
        lyricLineCount: Int
    ) {
        func sorted(_ items: [StubItem]) -> [StubItem] {
            items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        self.albums = albums
        albumsByName = sorted(albums)
        tracksByName = sorted(tracks)
        self.artists = sorted(artists)
        self.playlists = sorted(playlists)
        // 名前には記号や日本語が混ざるので、問い合わせに載る ID は連番にする。
        musicGenres = Set(albums.map(\.genre).filter { !$0.isEmpty })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .enumerated().map { StubGenre(id: "genre-\($0 + 1)", name: $1) }
        tracksByContainer = Dictionary(grouping: tracks, by: \.albumID).merging(playlistTracks) { $1 }
        itemsByID = Dictionary(uniqueKeysWithValues: (albums + tracks + artists + playlists).map { ($0.id, $0) })
        initialFavorites = favorites
        artworkByAlbum = artwork
        self.lyricLineCount = lyricLineCount
    }

    // MARK: - 小さな蔵書

    /// スモークテスト用。ホームの内容を固定するため、1 枚 2 曲だけを持ちお気に入りは空にする。
    static let compact: StubLibrary = {
        let artist = StubItem(id: "artist-1", name: "Stub Artist", kind: .artist)
        let album = StubItem(
            id: StubJellyfinServer.albumID, name: StubJellyfinServer.albumName, kind: .album, artist: artist.name,
            artistID: artist.id, genre: "Stub Genre", childCount: 2, imageTag: "stub-tag")
        let names = [
            (StubJellyfinServer.firstTrackID, StubJellyfinServer.firstTrackName),
            (StubJellyfinServer.secondTrackID, StubJellyfinServer.secondTrackName),
        ]
        let tracks = names.enumerated().map { index, track in
            StubItem(id: track.0, name: track.1, kind: .audio, number: index + 1).on(album)
        }
        return StubLibrary(albums: [album], tracks: tracks, artists: [artist], lyricLineCount: 24)
    }()

    // MARK: - 大きな蔵書

    /// 負荷計測用。画像の生成が計測に混ざらないよう、最初に参照したときに一度だけ作って使い回す。
    static let largeScale: StubLibrary = {
        let artists = (1...80).map { index in
            StubItem(
                id: "artist-\(index)", name: "\(pick(artistNames, index)) \(padded(index))", kind: .artist)
        }
        let albums = (1...250).map { index in
            let artist = artists[(index - 1) % artists.count]
            return StubItem(
                id: "album-\(index)", name: "\(pick(albumTitles, index)) \(padded(index))", kind: .album,
                artist: artist.name, artistID: artist.id, year: 1975 + index % 50, genre: pick(genres, index),
                childCount: 10, imageTag: "tag-\(index)")
        }
        let tracks = albums.enumerated().flatMap { index, album in
            (1...10).map { number in
                // 曲名の並びがアルバムごとに揃わないよう、互いに素な歩幅でずらす。
                let title = pick(trackTitles, index * 7 + number)
                return StubItem(
                    id: "track-\(index + 1)-\(number)", name: "\(title) \(padded(index + 1))-\(number)",
                    kind: .audio, number: number
                ).on(album)
            }
        }
        let playlists = (1...20).map { index in
            StubItem(
                id: "playlist-\(index)", name: "\(pick(playlistNames, index)) \(padded(index))", kind: .playlist,
                childCount: 50)
        }
        let playlistTracks = playlists.enumerated().map { index, playlist in
            // 続き番号だと同じ画像ばかりになるので、作品をまたいで重複なく拾う。
            (playlist.id, (0..<50).map { tracks[(index * 3 + $0 * 49) % tracks.count] })
        }
        return StubLibrary(
            albums: albums, tracks: tracks, artists: artists, playlists: playlists,
            playlistTracks: Dictionary(uniqueKeysWithValues: playlistTracks),
            favorites: Set(albums.indices.map { "track-\($0 + 1)-1" }),
            artwork: Dictionary(
                uniqueKeysWithValues: albums.enumerated().map { ($1.id, StubMedia.artwork(index: $0)) }),
            lyricLineCount: 200)
    }()

    private static func pick(_ values: [String], _ index: Int) -> String { values[index % values.count] }

    private static func padded(_ index: Int) -> String {
        String(repeating: "0", count: max(0, 3 - String(index).count)) + String(index)
    }

    private static let artistNames = [
        "The Paper Lanterns", "夜明けの観測所", "Marlowe & Finch", "青磁色オーケストラ", "Kite Season",
        "The Extraordinarily Long-Winded Travelling Chamber Ensemble of Northern Harbour", "ミナトカルテット",
        "遠い国から届いた手紙を読み上げるための合唱団",
    ]
    private static let albumTitles = [
        "Glass Harbour", "真夜中の温室", "Parallel Lines of Rain", "雨粒の地図", "Signals", "海沿いの停留所",
        "Everything We Meant to Say Before the Last Train Left the Station (Expanded Anniversary Edition)",
        "ひかりのかたち", "冬の終わりに誰もいない遊園地で聴くための静かな組曲と、そのための長い長い前書き", "Northbound",
    ]
    private static let trackTitles = [
        "Opening", "朝の支度", "Paper Boats", "坂道", "Slow Weather", "ガラスの階段", "Lighthouse Keeper",
        "いつか忘れてしまう約束のことを、今日だけは覚えておくために書いた歌", "Return Ticket", "星図",
        "A Song Whose Title Keeps Going Well Past the Edge of Any Reasonable Phone Screen", "Undertow", "帰り道",
    ]
    private static let playlistNames = ["Morning Commute", "作業用", "Late Night Drive", "雨の日に聴く長めのプレイリスト"]
    private static let genres = [
        "Ambient", "Blues", "Classical", "Country", "Dance", "Electronic", "Folk", "Funk", "Hip-Hop", "House",
        "Indie", "Jazz", "Latin", "Metal", "Pop", "Punk", "R&B", "Reggae", "Rock", "Soul", "アニメ", "歌謡曲",
        "演歌", "邦楽ロック",
    ]
}

nonisolated extension StubItem {
    /// 曲に収録先の情報を写す。片方だけ直して食い違わせないよう、必ずアルバムから引く。
    fileprivate func on(_ album: StubItem) -> StubItem {
        var copy = self
        copy.albumID = album.id
        copy.albumName = album.name
        copy.artist = album.artist
        copy.artistID = album.artistID
        copy.imageTag = album.imageTag
        return copy
    }
}

/// 同梱ファイルを増やさずに済むよう、画像・音声・歌詞をメモリ上で組み立てる。
nonisolated enum StubMedia {
    /// 画面操作が遅い端末でも、検証の途中で曲が終わって状態が変わらない長さにする。
    static let trackSeconds = 120

    static let pixel =
        Data(
            base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jWZkAAAAASUVORK5CYII="
        ) ?? Data()

    /// 作品ごとに違う絵。実サーバーが返す最大寸法（200 pt の 3 倍）に合わせ、復号の負荷を実際に近づける。
    static func artwork(index: Int) -> Data {
        let side = 600
        let space = CGColorSpaceCreateDeviceRGB()
        guard
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return pixel }
        // 番号を各成分へ割り振り、どの 2 枚も同じ配色にならないようにする。
        let red = CGFloat(index % 7) / 6
        let green = CGFloat(index / 7 % 7) / 6
        let blue = CGFloat(index / 49 % 7) / 6
        let colors = [
            CGColor(red: red, green: green, blue: blue, alpha: 1),
            CGColor(red: 1 - green, green: blue, blue: 1 - red, alpha: 1),
        ]
        if let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil) {
            context.drawLinearGradient(
                gradient, start: .zero, end: CGPoint(x: side, y: side), options: [])
        }
        context.setFillColor(CGColor(red: blue, green: 1 - red, blue: green, alpha: 1))
        let diameter = 120 + index % 10 * 30
        context.fillEllipse(
            in: CGRect(
                x: index * 37 % (side - diameter), y: index * 53 % (side - diameter), width: diameter, height: diameter)
        )

        let data = NSMutableData()
        guard let image = context.makeImage(),
            let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return pixel }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : pixel
    }

    /// 曲の長さへ均等に割り付ける。同期なしは `Start` を省いて表す。
    static func lyrics(lineCount: Int, isSynced: Bool) -> [String: Any] {
        let interval = Int64(trackSeconds) * 10_000_000 / Int64(lineCount)
        let lines = (0..<lineCount).map { index -> [String: Any] in
            let text = index.isMultiple(of: 2) ? "Stub lyric line \(index + 1)" : "代役の歌詞 \(index + 1) 行目"
            return isSynced ? ["Text": text, "Start": Int64(index) * interval] : ["Text": text]
        }
        return ["Metadata": [String: Any](), "Lyrics": lines]
    }

    /// 無音の 16 bit モノラル PCM。
    static let silentWAV: Data = {
        let sampleRate = 8_000
        let bytesPerSample = 2
        let payload = sampleRate * bytesPerSample * trackSeconds
        var data = Data()
        func append(_ text: String) { data.append(contentsOf: text.utf8) }
        func append<Value: FixedWidthInteger>(_ value: Value) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        append("RIFF")
        append(UInt32(36 + payload))
        append("WAVE")
        append("fmt ")
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * bytesPerSample))
        append(UInt16(bytesPerSample))
        append(UInt16(bytesPerSample * 8))
        append("data")
        append(UInt32(payload))
        data.append(Data(count: payload))
        return data
    }()
}
