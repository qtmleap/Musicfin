import SwiftUI

extension RootView {
    /// 参照の板は常に見えていて閉じられない。`.balanced` の split view は detail へ重ねずに
    /// 並べてくれるが、列幅と閉じる導線は SwiftUI 側から決められないので、
    /// `PadSplitViewConfigurator` が裏の `UISplitViewController` を直に設定する（仕様 6 章）。
    var padSplitView: some View {
        NavigationSplitView(columnVisibility: $padColumnVisibility) {
            padSidebar
                // 列そのものが地を持つので、板の material を見せるには一覧側と同じく外す。
                .scrollContentBackground(.hidden)
                .toolbar(removing: .sidebarToggle)
                .toolbarBackground(.hidden, for: .navigationBar)
                .toolbarVisibility(.hidden, for: .navigationBar)
                .background {
                    let shape = RoundedRectangle(
                        cornerRadius: PadShell.sidebarCornerRadius, style: .continuous)
                    PadSidebarSurface(shape: shape)
                    // `.navigationSplitViewColumnWidth` は `.balanced` では無視され、列幅が
                    // 320 pt に固定される。板を参照の 269.5 pt にできる唯一の経路がこれ。
                    PadSplitViewConfigurator(primaryColumnWidth: PadShell.sidebarWidth)
                }
        } detail: {
            padDetailColumn
                .toolbar(removing: .sidebarToggle)
        }
        .navigationSplitViewStyle(.balanced)
        // 端の払いや toolbar から閉じられても、参照どおり常に開いた状態へ戻す。
        // 狭い窓はこの shell へ来ない（`usesTabShell`）ので、ここで固定して詰むことはない。
        .onChange(of: padColumnVisibility) { _, visibility in
            if visibility != .all { padColumnVisibility = .all }
        }
        // 選択が変わったら detail に残った深い path を捨て、常に選択先の root から見せる。
        // 行が `Button` だったときは押した側でやっていた片付けで、選択へ移したぶんをここへ寄せる。
        .onChange(of: padSelection) { previous, destination in
            // 同じプレイリストの値が新しくなっただけなら、開いている経路は残す。
            guard previous?.identifier != destination?.identifier else { return }
            homePath = NavigationPath()
            libraryPath = NavigationPath()
            searchPath = NavigationPath()
            newPath = NavigationPath()
            radioPath = NavigationPath()
            if destination == .search { searchQuery = "" }
        }
        .sheet(isPresented: $showsAccount) { AccountView() }
    }

    /// 帯は重ねずに safe area へ差し込む。重ねると再試行ボタンや一覧の末尾が帯の下に隠れる。
    private var padDetailColumn: some View {
        padDetail
            // `NavigationStack` の外の差し込みは中の一覧まで届かない（iOS 18.6 と 26.5 の iPhone で確認）。
            // 環境を伝う余白も足さないと、末尾の行が帯の下に残る。
            .contentMargins(.bottom, showsMiniPlayer ? padMiniPlayerClearance : nil, for: .scrollContent)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showsMiniPlayer { padMiniPlayer }
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.safeAreaInsets.bottom
            } action: {
                padBottomSafeArea = $0
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                padDetailWidth = $0
            }
    }

    /// 下端は窓の下端から測る（仕様 6 章）。差し込みは safe area の上に載るので、そのぶんを引く。
    private var padMiniPlayerBottomPadding: CGFloat { max(PadShell.miniPlayerBottom - padBottomSafeArea, 0) }

    private var padMiniPlayerClearance: CGFloat {
        PadShell.miniPlayerTopSpacing + PadShell.miniPlayerHeight + padMiniPlayerBottomPadding
    }

    private var padMiniPlayer: some View {
        MiniPlayerView(
            onFrameChange: { miniPlayerSource.rect = $0 },
            forceExpanded: true,
            isCompactPad: PadMiniPlayerLayout.isCompact(detailWidth: padDetailWidth),
            onOpenPlayer: openPlayer
        )
        .frame(maxWidth: PadMiniPlayerLayout.maxBarWidth)
        .frame(height: PadShell.miniPlayerHeight)
        .compatibleGlass(in: .rect(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, PadMiniPlayerLayout.outerHorizontalPadding)
        .background { PlayerZoomSource(source: miniPlayerSource) }
        .frame(maxWidth: .infinity)
        .padding(.top, PadShell.miniPlayerTopSpacing)
        .padding(.bottom, padMiniPlayerBottomPadding)
    }

    /// `List(selection:)` は選択解除のために optional を要求するが、参照の板は必ずどこかが
    /// 選ばれている。空になった場合はホームとして扱い、detail を空白にしない。
    private var padDestination: PadDestination { padSelection ?? .home }

    @ViewBuilder
    private var padDetail: some View {
        switch padDestination {
        case .home:
            homeNavigation
        case .search:
            searchNavigation
        case .new:
            NavigationStack(path: $libraryPath) { NewView().appNavigationDestinations() }
        case .radio:
            NavigationStack(path: $libraryPath) { RadioView().appNavigationDestinations() }
        case .favorites:
            NavigationStack(path: $libraryPath) { FavoriteTracksView().appNavigationDestinations() }
        case .downloaded:
            NavigationStack(path: $libraryPath) { DownloadedLibraryView().appNavigationDestinations() }
        case .recentlyAdded:
            NavigationStack(path: $libraryPath) {
                AlbumGridView(title: String(localized: "最近追加した項目"), feed: .recentlyAdded)
                    .appNavigationDestinations()
            }
        case .albums:
            NavigationStack(path: $libraryPath) {
                AlbumGridView(title: String(localized: "アルバム"))
                    .appNavigationDestinations()
            }
        case .artists:
            NavigationStack(path: $libraryPath) { LibraryCollectionView(kind: .artists).appNavigationDestinations() }
        case .songs:
            NavigationStack(path: $libraryPath) { SongsView().appNavigationDestinations() }
        case .genres:
            NavigationStack(path: $libraryPath) { GenreListView().appNavigationDestinations() }
        case .playlists:
            NavigationStack(path: $libraryPath) { LibraryCollectionView(kind: .playlists).appNavigationDestinations() }
        case .playlist(let playlist):
            // 別のプレイリストを選んだときに前の画面の状態を引き継がせない。
            NavigationStack(path: $libraryPath) {
                AlbumDetailView(album: playlist).id(playlist.id).appNavigationDestinations()
            }
        }
    }
}

/// sidebar の板の面。基準はダークだけなので黒を重ねるのもダークに限り、ライトは文字が読める標準の面にする。
struct PadSidebarSurface<S: Shape>: View {
    let shape: S
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if colorScheme == .dark {
            shape.fill(.ultraThinMaterial)
            // 素の material は黒地の上で白 12 % まで明るくなる。参照の板は実測 6 % なので、
            // 透け方は残したまま黒を重ねて明るさだけ合わせる。
            shape.fill(Color.black.opacity(0.5))
        } else {
            shape.fill(.regularMaterial)
        }
    }
}
