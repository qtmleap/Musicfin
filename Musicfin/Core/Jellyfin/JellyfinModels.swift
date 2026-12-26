import Foundation

/// 1 秒 = 10,000,000 tick。Jellyfin の時間表現はすべてこの単位。
nonisolated let ticksPerSecond: Int64 = 10_000_000

nonisolated extension Int64 {
    var secondsFromTicks: TimeInterval { TimeInterval(self) / TimeInterval(ticksPerSecond) }
}

nonisolated extension TimeInterval {
    var ticks: Int64 { Int64(self * TimeInterval(ticksPerSecond)) }
}

// MARK: - 共通レスポンス

nonisolated struct QueryResult<Element: Decodable & Sendable>: Decodable, Sendable {
    var items: [Element]
    var totalRecordCount: Int
    var startIndex: Int

    private enum CodingKeys: String, CodingKey {
        case items, totalRecordCount, startIndex
    }

    init(items: [Element], totalRecordCount: Int, startIndex: Int) {
        self.items = items
        self.totalRecordCount = totalRecordCount
        self.startIndex = startIndex
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decodeIfPresent([Element].self, forKey: .items) ?? []
        totalRecordCount = try container.decodeIfPresent(Int.self, forKey: .totalRecordCount) ?? items.count
        startIndex = try container.decodeIfPresent(Int.self, forKey: .startIndex) ?? 0
    }
}

// MARK: - 種別を横断した検索

/// 種別を横断した検索の続きの位置。
///
/// 要求より少なく返すサーバーでは種別ごとに進み方が違うので、位置を共有すると受け取っていない項目を飛ばしてしまう。
nonisolated struct SearchCursor: Sendable, Equatable {
    struct Position: Sendable, Equatable {
        private(set) var nextStartIndex: Int
        /// サーバーが申告した合計。まだ問い合わせていなければ nil。
        private(set) var totalRecordCount: Int?
        private(set) var hasMore = true

        init(nextStartIndex: Int = 0) { self.nextStartIndex = nextStartIndex }

        /// - Parameter received: 重複を除く前の受信件数。
        mutating func advance(received: Int, total: Int) {
            nextStartIndex += received
            totalRecordCount = total
            // 合計の申告が壊れていても終わるよう、1 件も届かなければ打ち切る。
            hasMore = received > 0 && nextStartIndex < total
        }
    }

    static let initial = Self()

    var artists: Position
    var albums: Position
    var playlists: Position
    var tracks: Position

    /// どの種別も同じ位置から始める。
    init(startIndex: Int = 0) {
        let position = Position(nextStartIndex: startIndex)
        (artists, albums, playlists, tracks) = (position, position, position, position)
    }

    private var positions: [Position] { [artists, albums, playlists, tracks] }
    var hasMore: Bool { positions.contains(where: \.hasMore) }
    var totalRecordCount: Int { positions.reduce(0) { $0 + ($1.totalRecordCount ?? 0) } }
    /// 続きがある限り 1 ページごとに必ず増えるので、読み進めたかどうかの目印にも使える。
    var receivedCount: Int { positions.reduce(0) { $0 + $1.nextStartIndex } }
}

/// 種別を横断した検索の 1 ページ分と、その次に読む位置。
nonisolated struct CrossTypeSearchPage: Sendable {
    var items: [MediaItem]
    var cursor: SearchCursor
    var hasMore: Bool { cursor.hasMore }
}

nonisolated extension CrossTypeSearchPage {
    /// 読み終えていて問い合わせなかった種別は nil で渡し、位置を動かさない。
    init(
        after cursor: SearchCursor, artists: QueryResult<MediaItem>?, albums: QueryResult<MediaItem>?,
        playlists: QueryResult<MediaItem>?, tracks: QueryResult<MediaItem>?
    ) {
        var next = cursor
        if let artists { next.artists.advance(received: artists.items.count, total: artists.totalRecordCount) }
        if let albums { next.albums.advance(received: albums.items.count, total: albums.totalRecordCount) }
        if let playlists { next.playlists.advance(received: playlists.items.count, total: playlists.totalRecordCount) }
        if let tracks { next.tracks.advance(received: tracks.items.count, total: tracks.totalRecordCount) }
        // 画面は種別で分けない 1 つの一覧なので、どの種別も先頭付近に出るよう 1 件ずつ交互に並べる。
        let lists = [artists, albums, playlists, tracks].compactMap { $0?.items }
        let interleaved = (0..<(lists.map(\.count).max() ?? 0)).flatMap { index in
            lists.compactMap { $0.indices.contains(index) ? $0[index] : nil }
        }
        self.init(items: interleaved, cursor: next)
    }
}

// MARK: - サーバー情報

nonisolated struct PublicSystemInfo: Decodable, Sendable {
    var serverName: String?
    var version: String?
    var id: String?
    var startupWizardCompleted: Bool?
}

// MARK: - 認証

nonisolated struct AuthenticationResult: Decodable, Sendable {
    var user: UserDto?
    var accessToken: String?
    var serverId: String?
}

nonisolated struct UserDto: Decodable, Sendable, Identifiable {
    var id: String
    var name: String?
    var primaryImageTag: String?
}

nonisolated struct QuickConnectResult: Decodable, Sendable {
    var authenticated: Bool?
    var secret: String?
    var code: String?
}

// MARK: - アイテム

nonisolated struct NameIdPair: Decodable, Sendable, Hashable, Identifiable {
    var id: String
    var name: String?
}

nonisolated struct ImageTags: Decodable, Sendable, Hashable {
    var primary: String?
    var backdrop: String?
    var logo: String?
    var banner: String?
}

nonisolated struct UserItemData: Decodable, Sendable, Hashable {
    var isFavorite: Bool?
    var played: Bool?
    var playCount: Int?
    var playbackPositionTicks: Int64?
}

/// Jellyfin の BaseItemDto のうち、音楽再生に必要なフィールドだけを持つ縮小版。
nonisolated struct MediaItem: Decodable, Sendable, Identifiable, Hashable {
    var id: String
    var name: String?
    var type: ItemKind?
    var serverId: String?

    var album: String?
    var albumId: String?
    var albumArtist: String?
    var albumArtists: [NameIdPair]?
    var artistItems: [NameIdPair]?
    var artists: [String]?

    var indexNumber: Int?
    var parentIndexNumber: Int?
    var productionYear: Int?
    var runTimeTicks: Int64?
    var childCount: Int?
    var genres: [String]?
    var overview: String?

    var imageTags: ImageTags?
    var albumPrimaryImageTag: String?
    var backdropImageTags: [String]?
    var parentBackdropImageTags: [String]?
    var userData: UserItemData?

    // MARK: 表示用の派生プロパティ

    var displayName: String { name ?? String(localized: "不明なタイトル") }

    /// トラックなら演奏者、アルバムならアルバムアーティストを優先して返す。
    var displayArtist: String? {
        if let artistItems, !artistItems.isEmpty {
            return artistItems.compactMap(\.name).joined(separator: "、")
        }
        if let artists, !artists.isEmpty { return artists.joined(separator: "、") }
        return albumArtist
    }

    var duration: TimeInterval? { runTimeTicks.map(\.secondsFromTicks) }
    var isFavorite: Bool { userData?.isFavorite ?? false }

    /// アートワーク取得に使う (itemId, tag) の組。トラックは自身のタグが無ければアルバムのものを使う。
    var artworkSource: (itemID: String, tag: String?)? {
        if let tag = imageTags?.primary { return (id, tag) }
        if let albumId, let tag = albumPrimaryImageTag { return (albumId, tag) }
        if let albumId { return (albumId, nil) }
        return (id, nil)
    }
}

nonisolated enum ItemKind: String, Decodable, Sendable, Hashable {
    case audio = "Audio"
    case musicAlbum = "MusicAlbum"
    case musicArtist = "MusicArtist"
    case playlist = "Playlist"
    case musicGenre = "MusicGenre"
    case collectionFolder = "CollectionFolder"
    case userView = "UserView"
    case folder = "Folder"
    case unknown

    init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ItemKind(rawValue: raw) ?? .unknown
    }
}

// MARK: - 再生状況の報告

// テストで送信内容を丸ごと照合できるように Equatable にする。
nonisolated struct PlaybackProgressBody: Encodable, Sendable, Equatable {
    var itemId: String
    var playSessionId: String
    var positionTicks: Int64
    var isPaused: Bool
    var isMuted: Bool = false
    var canSeek: Bool = true
    var playMethod: String = "DirectStream"
    var repeatMode: String = "RepeatNone"
}

/// 停止の報告にはサーバー側に再生方式やリピートの項目がないので、進捗と違って持たせない。
nonisolated struct PlaybackStoppedBody: Encodable, Sendable, Equatable {
    var itemId: String
    var playSessionId: String
    var positionTicks: Int64
}

// MARK: - 歌詞

nonisolated struct LyricResponse: Decodable, Sendable {
    var lyrics: [LyricLine]?
}

nonisolated struct LyricLine: Decodable, Sendable, Hashable, Identifiable {
    var start: Int64?
    var text: String

    var id: String { "\(start ?? -1)-\(text)" }
    /// 同期歌詞なら開始秒。プレーンテキスト歌詞なら nil。
    var startSeconds: TimeInterval? { start.map(\.secondsFromTicks) }
}
