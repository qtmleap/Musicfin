import SwiftUI
import UIKit

/// アプリのルート。5 タブ（ホーム・新着・ラジオ・ライブラリ・検索）または iPad の sidebar と、
/// ミニプレイヤー・フルプレイヤーを組み合わせる（`docs/ui-spec.md` 1・3・4・6 章）。
struct RootView: View {
    enum RootTab: Hashable { case home, new, radio, library, search }
    /// iPad の外枠寸法。基準画像 `docs/app/iPad/home.webp`（2732 × 2048 px、2 倍）の実測を pt に直した値。
    /// 板の角の半径 48 px、幅 539 px がそれぞれここに対応する。
    enum PadShell {
        static let sidebarWidth: CGFloat = 269.5
        static let sidebarCornerRadius: CGFloat = 24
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
        /// 基準はダークしかなく、明るい板では選択行の文字が 4.5:1 に届かないので、ライトだけ濃くする。
        nonisolated static let sidebarAccent = Color(
            UIColor { @Sendable traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(red: 230 / 255, green: 67 / 255, blue: 78 / 255, alpha: 1)
                    : UIColor(red: 194 / 255, green: 29 / 255, blue: 51 / 255, alpha: 1)
            })
        /// 参照の「編集」行が占めていた高さ。動かないボタンは置かないが、行の縦位置は基準のまま保つ。
        static let sidebarHeaderHeight: CGFloat = 43
        /// iPad のミニプレイヤー下端を窓の下端から測った位置（仕様 6 章）。
        static let miniPlayerBottom: CGFloat = 25
        static let miniPlayerHeight: CGFloat = 63.5
        /// 帯と、その上に来る本文の末尾との間。
        static let miniPlayerTopSpacing: CGFloat = 8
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
        case recentlyAdded, albums, artists, songs, genres, playlists, favorites, downloaded
        case playlist(MediaItem)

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
            case .genres: "genres"
            case .playlists: "playlists"
            case .favorites: "favorites"
            case .downloaded: "downloaded"
            case .playlist(let playlist): "playlist.\(playlist.id)"
            }
        }
    }

    @Environment(AuthStore.self) var auth
    @Environment(LibraryStore.self) var library
    @Environment(PlaybackEngine.self) var player
    @Environment(DownloadStore.self) private var downloads: DownloadStore?
    @Environment(\.colorScheme) var colorScheme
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
    @State var showsAccount = false
    @State var homePath = NavigationPath()
    @State var libraryPath = NavigationPath()
    @State var searchPath = NavigationPath()
    @State var newPath = NavigationPath()
    @State var radioPath = NavigationPath()
    /// どの画面の操作も同じ場所で知らせるので、器は入口で 1 つだけ持つ。
    @State private var toastCenter = AppToastCenter()
    @State private var playlistPicker = PlaylistPickerCoordinator()
    @State var searchQuery = ""
    @State var showsPlayer = RootView.opensPlayerAtLaunch
    /// フルプレイヤーを最初にどの面で開くか。iPad の帯は歌詞とキューへ直接入れる。
    @State var playerInitialMode: NowPlayingView.DisplayMode = .artwork
    /// 窓の下端の safe area。iPad の帯を下端から一定の位置に置くために測る。
    @State var padBottomSafeArea: CGFloat = 0
    /// iPad の detail の幅。帯に全操作を並べられるかを、端末名ではなく実際の幅で決めるために測る。
    @State var padDetailWidth: CGFloat = 0
    /// 旧 OS の iPhone で浮かせる帯の高さ。文字拡大で伸びるので、数で持たずに測る。
    @State var legacyBandHeight: CGFloat = 0
    /// シーク中だけ iPad の sheet の対話的な終了を止める（仕様 4.1 章）。状態は `NowPlayingView` が更新する。
    /// iPhone 側はこの値では止めない。カスタム提示の終了 pan がシーク認識器の失敗を待つ形に替えた
    /// ので、成立後に `isEnabled` を切り替える必要が無くなった（仕様 4.1.1 章）。
    @State private var isScrubbing = false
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
        // 失敗すると表示が黙って元へ戻るので、どの画面で切り替えても理由が見える場所で知らせる。
        // フルプレイヤーは全面を覆うので、開いている間の表示はそちらに任せる。
        // 再生の失敗も、一覧やミニプレイヤーから始めた再生が黙って止まらないようここで受ける。
        .modifier(AppToastModifier(isActive: !showsPlayer) { RootPlaybackErrorBanner(isActive: !showsPlayer) })
        .modifier(LibraryActionPresentation(isActive: !showsPlayer))
        // iPad は参照どおり sidebar を含む全窓を覆う。fitted sheet へ戻すと左右の構成が残ってしまう。
        // capture list で読まないと、開く直前に書いた面が cover の中へ古い値のまま届くことがある。
        .fullScreenCover(isPresented: padPlayerPresented) { [playerInitialMode] in
            playerContent(initialMode: playerInitialMode)
        }
        .playerPresentation(
            isPresented: customPlayerPresented,
            source: miniPlayerSource,
            style: playerStyle
        ) { customPlayerContent }
        // 提示の修飾子より外側で渡し、シェルもカバーも同じ器と移動先を見るようにする。
        .environment(toastCenter)
        .environment(playlistPicker)
        .environment(\.appNavigate, navigateAction)
        // 幅が変わって shell が入れ替わるとき、2 つの shell が共有している path を持ち越すと、
        // 別の root の上へ積まれたままの経路が復元されてしまう。入口へ戻してから渡す。
        .onChange(of: usesTabShell) { _, _ in
            homePath = NavigationPath()
            libraryPath = NavigationPath()
            searchPath = NavigationPath()
            newPath = NavigationPath()
            radioPath = NavigationPath()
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

    private var navigateAction: AppNavigateAction {
        AppNavigateAction { handleAppNavigation($0) }
    }

    /// プレイヤーやメニューからのアルバム・アーティストへの移動。今見えているスタックへ積む。
    private func handleAppNavigation(_ target: AppNavigationTarget) {
        guard showsPlayer else {
            appendToActivePath(target)
            return
        }
        showsPlayer = false
        Task {
            // 全面のプレイヤーが退く前に積むと、遷移が裏で終わってしまう。
            try? await Task.sleep(for: .milliseconds(350))
            appendToActivePath(target)
        }
    }

    /// iPad も幅が狭ければタブの経路を使うので、端末ではなくシェルで振り分ける。
    private func appendToActivePath(_ target: AppNavigationTarget) {
        if usesTabShell {
            switch selection {
            case .home: homePath.append(target)
            case .new: newPath.append(target)
            case .radio: radioPath.append(target)
            case .library: libraryPath.append(target)
            case .search: searchPath.append(target)
            }
        } else {
            // iPad の板はホームと検索以外の行き先がすべて `libraryPath` を共有する。
            switch padSelection ?? .home {
            case .home: homePath.append(target)
            case .search: searchPath.append(target)
            default: libraryPath.append(target)
            }
        }
    }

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
            .appNavigationDestinations()
        }
    }

    var libraryNavigation: some View {
        NavigationStack(path: $libraryPath) { LibraryView().appNavigationDestinations() }
    }

    @ViewBuilder
    var searchNavigation: some View {
        if usesTabShell {
            NavigationStack(path: $searchPath) {
                if #available(iOS 27, *) {
                    // iOS 27 の検索タブは automatic 配置だと検索欄が NavigationBar に出ない。
                    SearchView(query: $searchQuery)
                        .searchable(
                            text: $searchQuery,
                            placement: .navigationBarDrawer(displayMode: .always),
                            prompt: "曲、アルバム、アーティスト"
                        )
                        .appNavigationDestinations()
                } else {
                    // 検索を TabView 全体に付けると、他のタブにも drawer とその空間が残る。
                    SearchView(query: $searchQuery)
                        .searchable(text: $searchQuery, prompt: "曲、アルバム、アーティスト")
                        .appNavigationDestinations()
                }
            }
        } else {
            // iPad の automatic placement は split detail で検索欄を toolbar から完全に隠すため、
            // Search root だけ常時見える drawer に固定する。iPhone の search tab 配置は変えない。
            NavigationStack(path: $searchPath) {
                SearchView(query: $searchQuery)
                    .librarySearchable(
                        text: $searchQuery,
                        prompt: "曲、アルバム、アーティスト",
                        horizontalMargin: 34.5
                    )
                    .appNavigationDestinations()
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

    /// ミニプレイヤーを出しているか。空の待ち行列へ積んだだけでも出さないと、
    /// その曲を再生する入口が画面のどこにも無くなる。
    var showsMiniPlayer: Bool { player.currentItem != nil || !player.queue.isEmpty }

    /// 開く側が見せたい面を指定できるように、提示の入口を一つにまとめる。
    func openPlayer(_ mode: NowPlayingView.DisplayMode) {
        playerInitialMode = mode
        showsPlayer = true
    }

    /// 比較撮影だけはネットワーク再生の成否に依存させず、参照の「Not Playing」を直接開く。
    /// 配布版が外からの環境変数で画面を変えないように、開発ビルドに閉じる。
    private static var opensPlayerAtLaunch: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["MUSICFIN_CAPTURE_PLAYER"] == "1"
        #else
        false
        #endif
    }

    private var padPlayerPresented: Binding<Bool> {
        Binding(get: { showsPlayer && !isPhonePlayer }, set: { showsPlayer = $0 })
    }

    private var customPlayerPresented: Binding<Bool> {
        Binding(get: { showsPlayer && isPhonePlayer }, set: { showsPlayer = $0 })
    }

    private func playerContent(initialMode: NowPlayingView.DisplayMode) -> some View {
        NowPlayingView(isScrubbing: $isScrubbing, initialMode: initialMode) { showsPlayer = false }
            // プレイヤーは全面を覆うので、中のメニューからの依頼はこの中で受ける。
            .modifier(LibraryActionPresentation())
    }

    /// UIKit のカスタム提示は SwiftUI の環境を継がないので、本文が読む分を明示的に渡す。
    /// 本文が読むものが増えたらここへ足す。**漏らすと実行時に落ちるか、操作が黙って効かなくなる**。
    private var customPlayerContent: some View {
        playerContent(initialMode: playerInitialMode)
            .environment(auth)
            .environment(library)
            .environment(player)
            .environment(downloads)
            .environment(playlistPicker)
            .environment(toastCenter)
            .environment(\.appNavigate, navigateAction)
    }
}

extension View {
    /// 値で積む行き先のすべて。View を直に渡すリンクで開いた画面は経路に載らず、その上へ値を積むと
    /// 戻るときに飛ばされるので、行き先はここへ集めてすべてのスタックの入口に付ける。
    func appNavigationDestinations() -> some View {
        navigationDestination(for: AppNavigationTarget.self) { target in
            // 同じ深さに別の作品が積まれても、前の画面の状態を引き継がせない。
            AppNavigationDestinationView(target: target).id(target)
        }
        // `AppNavigationTarget` は種別を持たない。プレイリストは曲の取り方も見出しも違うので実体のまま積む。
        .navigationDestination(for: MediaItem.self) { AlbumDetailView(album: $0).id($0.id) }
        .navigationDestination(for: LibraryRoute.self) { LibraryRouteView(route: $0) }
    }
}

/// 値が運ぶのは ID と名前だけ。そのまま開くと画像のタグが無く、一覧で読んだ絵を取り直して見出しがちらつくので、
/// 取得済みの一覧に同じ項目があればそちらを使う。
private struct AppNavigationDestinationView: View {
    let target: AppNavigationTarget

    @Environment(LibraryStore.self) private var library
    @Environment(AlbumCatalog.self) private var catalog
    /// 開いた後に一覧が更新されても絵や見出しを差し替えないよう、最初に決めた項目を持ち続ける。
    @State private var opened: MediaItem?

    var body: some View {
        let item = opened ?? resolved
        Group {
            switch target {
            case .album: AlbumDetailView(album: item)
            case .artist: ArtistDetailView(artist: item)
            }
        }
        .onAppear { if opened == nil { opened = item } }
    }

    private var resolved: MediaItem {
        switch target {
        case .album(let id, let name, let artist):
            let loaded = [
                catalog.items, library.recentlyAdded, library.recentlyPlayedAlbums, library.frequentlyPlayed,
            ].lazy.compactMap { $0.first { $0.id == id } }.first
            return loaded ?? MediaItem(id: id, name: name, type: .musicAlbum, albumArtist: artist)
        case .artist(let id, let name):
            return library.artists.first { $0.id == id } ?? MediaItem(id: id, name: name, type: .musicArtist)
        }
    }
}

#Preview {
    RootView()
        .environment(AuthStore())
        .environment(LibraryStore())
        .environment(PlaybackEngine())
        .environment(PlaybackSettings())
}
