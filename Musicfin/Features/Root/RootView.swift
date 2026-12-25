import SwiftUI
import UIKit

/// アプリのルート。5 タブ（ホーム・新着・ラジオ・ライブラリ・検索）または iPad の sidebar と、
/// ミニプレイヤー・フルプレイヤーを組み合わせる（`docs/ui-spec.md` 1・3・4・6 章）。
struct RootView: View {
    enum RootTab: Hashable { case home, new, radio, library, search }
    /// iPad の外枠寸法。基準画像 `docs/app/iPad/home.webp`（2732 × 2048 px、2 倍）の実測を pt に直した値。
    /// 板の左端 20 px・上端 65 px・下端 2017 px、角の半径 48 px、幅 539 px がそれぞれここに対応する。
    enum PadShell {
        static let sidebarWidth: CGFloat = 269.5
        static let sidebarLeading: CGFloat = 10
        static let sidebarTop: CGFloat = 32
        static let sidebarBottom: CGFloat = 10
        static let sidebarCornerRadius: CGFloat = 24
        /// detail の左端は板の右端に接する。参照の黒い隙間 34.5 pt は detail 本文が持つ左右余白そのもの。
        static let detailOrigin: CGFloat = sidebarLeading + sidebarWidth
        /// sidebar の行の高さ。参照の選択背景 473 × 88 px（236.5 × 44 pt）に合わせる。
        /// `List` 既定のままだと 52 pt になり、行を下るほど参照との差が積み上がる。
        static let sidebarRowHeight: CGFloat = 44
        /// 行の左右余白。選択背景の幅 236.5 pt が (269.5 − 16.5 × 2) に一致する。
        static let sidebarRowInset: CGFloat = 16.5
        /// 作品画像を出す行の高さ。参照は記号だけの行より高く、行送りの実測から 51 pt になる。
        static let sidebarArtworkRowHeight: CGFloat = 51
        /// 一覧の上余白。参照の検索行の中心 234 px（117 pt）に合わせた実測値。
        static let sidebarListTopMargin: CGFloat = 21
        /// 板の中だけで使う accent。基準画像の記号の純色は実測 RGB(230, 67, 78) で、
        /// 他の画面が使う `Color.pink` より暗く赤寄り。板の外の tint はこれに合わせない。
        static let sidebarAccent = Color(red: 230 / 255, green: 67 / 255, blue: 78 / 255)
        /// 「お気に入りの曲」の枠の地。基準は記号ではなく作品画像と同じ大きさの淡い角丸タイルで、
        /// 地の実測は RGB(236, 239, 240)。暗い地に置くので明暗どちらでもこの色のままにする。
        static let sidebarTileFill = Color(red: 236 / 255, green: 239 / 255, blue: 240 / 255)
        /// account 行の高さ。44 pt のアバターと上下 12 pt から決まる。名前の長さでは動かさない。
        static let sidebarFooterHeight: CGFloat = 68
        /// account 行の中心を板の下端から測った位置。基準の中心 1931 px（965.5 pt）は板の下端
        /// 1013.5 pt の 48 pt 上にあたる。アバターや名前の中身が変わってもここは動かさない。
        static let sidebarFooterCenterInset: CGFloat = 48
        /// 行を持ち上げるぶんの余白。地はこれを含めて敷き、一覧の下端余白も合計に合わせる。
        static let sidebarFooterBottomPadding: CGFloat =
            sidebarFooterCenterInset - sidebarFooterHeight / 2
    }
    enum PadDestination: Hashable {
        case home, search, new, radio
        case recentlyAdded, albums, artists, songs, playlists, favorites
        case playlist(MediaItem)
        /// 「ピン」の入れ子に並ぶ行。同じ作品が他の区分にも出るので、識別子を別にして撮影で取り違えない。
        case pinned(MediaItem)
        /// 画面をまだ持たない項目。参照の sidebar は行を選べるので、選択状態だけ保って本文に未対応を出す。
        case unavailable(PadUnavailable)

        /// 撮影テストが引く識別子。連想値をそのまま文字列にすると型名まで混ざるので、行ごとに短い名前を与える。
        var identifier: String {
            switch self {
            case .home: "home"
            case .search: "search"
            case .new: "new"
            case .radio: "radio"
            case .recentlyAdded: "recentlyAdded"
            case .albums: "albums"
            case .artists: "artists"
            case .songs: "songs"
            case .playlists: "playlists"
            case .favorites: "favorites"
            case .playlist(let playlist): "playlist.\(playlist.id)"
            case .pinned(let item): "pin.\(item.id)"
            case .unavailable(let screen): screen.rawValue
            }
        }
    }

    /// 参照の sidebar には在るが Jellyfin に対応する概念が無い項目。行の見た目と選択だけ再現する。
    enum PadUnavailable: String, Hashable {
        case pins, downloaded, purchased, newPlaylist

        var title: LocalizedStringKey {
            switch self {
            case .pins: "ピン"
            case .downloaded: "ダウンロード済み"
            case .purchased: "購入した音楽"
            case .newPlaylist: "新規プレイリスト"
            }
        }

        var systemImage: String {
            switch self {
            case .pins: "pin"
            case .downloaded: "arrow.down.circle"
            case .purchased: "music.note.list"
            case .newPlaylist: "plus"
            }
        }
    }

    @Environment(AuthStore.self) var auth
    @Environment(LibraryStore.self) var library
    @Environment(PlaybackEngine.self) private var player
    /// shell をどちらにするかは端末名ではなく利用可能幅で決める（仕様 6 章）。板 + detail の 2 列は
    /// 窓が狭くなると成り立たないので、幅の級を見て 1 列へ落とす。
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var catalog = AlbumCatalog()
    @State var selection: RootTab = .home
    @State var padSelection: PadDestination? = .home
    /// 標準 split view の列の見え方。参照の板は閉じられないので `.all` から動かさない。
    @State var padColumnVisibility = NavigationSplitViewVisibility.all
    /// sidebar の区分は参照どおり開閉できる。初期は両方とも開いた状態を正とする。
    @State var showsLibrarySection = true
    @State var showsPlaylistSection = true
    /// 「ピン」も参照では入れ子が開いた状態で、中の作品が見えている。
    @State var showsPinsSection = true
    @State var showsAccount = false
    @State var homePath = NavigationPath()
    @State var libraryPath = NavigationPath()
    @State var searchPath = NavigationPath()
    @State var searchQuery = ""
    // 比較撮影だけはネットワーク再生の成否に依存させず、参照の「Not Playing」を直接開く。
    // UI test の子プロセスへ明示したときだけ真になるため、通常起動の提示経路には入らない。
    @State var showsPlayer = ProcessInfo.processInfo.environment["MUSICFIN_CAPTURE_PLAYER"] == "1"
    /// シーク中だけ iPad の sheet の対話的な終了を止める（仕様 4.1 章）。状態は `NowPlayingView` が更新する。
    /// iPhone 側はこの値では止めない。カスタム提示の終了 pan がシーク認識器の失敗を待つ形に替えた
    /// ので、成立後に `isEnabled` を切り替える必要が無くなった（仕様 4.1.1 章）。
    @State private var isScrubbing = false
    /// 一度でも再生が始まったか。`currentItem` は「キューに追加」「次に再生」で積んだだけでも
    /// 埋まるので、これを併せないとミニプレイヤーが再生前から出る（仕様 3 章）。
    /// 本来は再生側が持つべき状態だが、`Musicfin/Player/` は指示なしに変えない決まりなので、
    /// 表示側で覚える暫定である。
    @State private var hasStartedPlayback = false
    /// ミニプレイヤーの矩形（窓座標）を入れる箱。「ミニプレイヤーから展開」方式の出発・帰着に渡す（仕様 4.1.1 章）。
    /// **矩形を `@State` の値として持たない**のが要点で、持つと幾何の報告がこの画面全体の再評価を呼び、
    /// `tabViewBottomAccessory` の作り直し → 再計測、と輪になる。箱の作り直しを防ぐために `@State` で 1 度だけ作る。
    @State var miniPlayerSource = PlayerSourceBox()
    /// フルプレイヤーの開き方。**実機比較のための一時的な切り替え**で、設定画面と同じキーを読む。
    @AppStorage(PlayerPresentationStyle.storageKey) private var playerStyle = PlayerPresentationStyle.slideUp

    var body: some View {
        Group {
            if usesTabShell {
                phoneTabs
            } else {
                padSplitView
            }
        }
        // ログイン・設定と同じピンクを操作色にして、リンク・選択状態・再生中表示まで統一する。
        .tint(.pink)
        .environment(catalog)
        // iPad は参照どおり sidebar を含む全窓を覆う。fitted sheet へ戻すと左右の構成が残ってしまう。
        .fullScreenCover(isPresented: padPlayerPresented) { playerContent }
        .playerPresentation(
            isPresented: customPlayerPresented,
            source: miniPlayerSource,
            style: playerStyle
        ) { customPlayerContent }
        // `initial: true` が要る。この画面が作り直されたときに既に再生中だと、値が真のまま変化せず
        // 通知が来ないので、再生中なのにミニプレイヤーが出ないまま取り残される。
        .onChange(of: player.isPlaying, initial: true) { _, isPlaying in
            if isPlaying { hasStartedPlayback = true }
        }
        // 待ち行列が空になったら忘れる（仕様 3 章）。次に積んだだけの曲でまた出てしまわないように。
        .onChange(of: player.queue.isEmpty) { _, isEmpty in
            if isEmpty { hasStartedPlayback = false }
        }
        // 幅が変わって shell が入れ替わるとき、2 つの shell が共有している path を持ち越すと、
        // 別の root の上へ積まれたままの経路が復元されてしまう。入口へ戻してから渡す。
        .onChange(of: usesTabShell) { _, _ in
            homePath = NavigationPath()
            libraryPath = NavigationPath()
            searchPath = NavigationPath()
        }
        // 帯が消えたら矩形を捨てる。報告してくるのは `MiniPlayerView` 自身なので、
        // 消えたあとは古い矩形が残り、**居ない帯から広がって見える**（仕様 4.1.1 章）。
        .onChange(of: showsMiniPlayer) { _, shows in
            if !shows {
                miniPlayerSource.rect = nil
                miniPlayerSource.view = nil
            }
        }
        .onChange(of: player.currentItem?.id) { _, id in
            if id == nil { showsPlayer = false }
        }
    }

    /// 1 列のタブ shell を使うか。iPhone は従来どおり常にこちら。iPad も Split View や Slide Over で
    /// 窓が狭くなると板 + detail の 2 列は成り立たないので、幅で 1 列へ落とす（仕様 6 章の末尾）。
    /// `NavigationSplitView` の折り畳みには頼らない。折り畳んだ detail は各行が自分の
    /// `NavigationStack` を持つため、折り畳み時の板へ戻る導線を detail の経路と混在させない。
    private var usesTabShell: Bool { isPhonePlayer || horizontalSizeClass == .compact }

    var homeNavigation: some View {
        NavigationStack(path: $homePath) {
            HomeView {
                if usesTabShell {
                    libraryPath = NavigationPath([LibraryRoute.albums])
                    selection = .library
                } else {
                    libraryPath = NavigationPath()
                    padSelection = .albums
                }
            }
        }
    }

    var libraryNavigation: some View {
        NavigationStack(path: $libraryPath) { LibraryView() }
    }

    @ViewBuilder
    var searchNavigation: some View {
        if usesTabShell {
            NavigationStack(path: $searchPath) {
                SearchView(query: $searchQuery)
                    // 検索を TabView 全体に付けると、他のタブにも drawer とその空間が残る。
                    .searchable(text: $searchQuery, prompt: "アーティスト、曲、歌詞など")
            }
        } else {
            // iPad の automatic placement は split detail で検索欄を toolbar から完全に隠すため、
            // Search root だけ常時見える drawer に固定する。iPhone の search tab 配置は変えない。
            NavigationStack(path: $searchPath) {
                SearchView(query: $searchQuery)
                    .librarySearchable(
                        text: $searchQuery,
                        prompt: "アーティスト、曲、歌詞など",
                        horizontalMargin: 34.5
                    )
            }
        }
    }

    /// iPhone は UIKit のカスタム提示へ振る。`.large` detent が上端に 62 pt 空けるのを
    /// 修飾子では塞げないと結論が出ているため（仕様 4.1.1 章）。
    /// **幅の級では分けない。**Split View で狭くなった iPad が compact になるので、
    /// 幅で分けると仕様 4.1.1 章が「現状維持」と書いた iPad の中央 sheet までこちらへ来てしまう。
    /// 表示中に幅が変わっても経路が替わらないことにも意味があり、替わると一方の終了と他方の提示が
    /// 同時に走って、二つの Binding が `showsPlayer` へ false を書き戻し合う。
    private var isPhonePlayer: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    /// ミニプレイヤーを出しているか。積んだだけでは出さない条件は仕様 3 章のまま。
    var showsMiniPlayer: Bool { player.currentItem != nil && hasStartedPlayback }

    private var padPlayerPresented: Binding<Bool> {
        Binding(get: { showsPlayer && !isPhonePlayer }, set: { showsPlayer = $0 })
    }

    private var customPlayerPresented: Binding<Bool> {
        Binding(get: { showsPlayer && isPhonePlayer }, set: { showsPlayer = $0 })
    }

    private var playerContent: some View {
        NowPlayingView(isScrubbing: $isScrubbing) { showsPlayer = false }
    }

    /// UIKit のカスタム提示は SwiftUI の環境を継がないので、本文が読む分を明示的に渡す。
    /// 今読んでいるのはこの 3 つだけで、増えたらここへ足す。**漏らすと実行時に落ちる**。
    private var customPlayerContent: some View {
        playerContent
            .environment(auth)
            .environment(library)
            .environment(player)
    }
}

#Preview {
    RootView()
        .environment(AuthStore())
        .environment(LibraryStore())
        .environment(PlaybackEngine())
        .environment(PlaybackSettings())
}
