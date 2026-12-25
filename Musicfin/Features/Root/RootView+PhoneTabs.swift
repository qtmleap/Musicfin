import SwiftUI

extension RootView {
    @ViewBuilder
    var phoneTabs: some View {
        if #available(iOS 26, *) {
            phoneTabView
                .tabBarMinimizeBehavior(.onScrollDown)
                .tabViewBottomAccessory {
                    if showsMiniPlayer {
                        TabAccessoryMiniPlayerView(onFrameChange: { miniPlayerSource.rect = $0 }) {
                            showsPlayer = true
                        }
                        .background { PlayerZoomSource(source: miniPlayerSource) }
                    }
                }
        } else {
            phoneTabView
        }
    }

    private var phoneTabView: some View {
        TabView(selection: $selection) {
            Tab("ホーム", systemImage: "house", value: .home) {
                legacyMiniPlayerInset(for: .home) { homeNavigation }
            }
            Tab("新着", systemImage: "square.grid.2x2", value: .new) {
                legacyMiniPlayerInset(for: .new) {
                    NavigationStack {
                        AlbumGridView(
                            title: String(localized: "新着"), albums: library.recentlyAdded, isTabRoot: true)
                    }
                }
            }
            Tab("ラジオ", systemImage: "dot.radiowaves.left.and.right", value: .radio) {
                legacyMiniPlayerInset(for: .radio) {
                    NavigationStack { RadioView() }
                }
            }
            Tab("ライブラリ", systemImage: "square.stack", value: .library) {
                legacyMiniPlayerInset(for: .library) { libraryNavigation }
            }
            Tab("検索", systemImage: "magnifyingglass", value: .search, role: .search) {
                legacyMiniPlayerInset(for: .search) { searchNavigation }
            }
        }
    }

    /// `tabViewBottomAccessory` が無い旧 OS で、タブバーのすぐ上に帯を浮かせる。
    /// `TabView` へ重ねずにタブの中身へ差し込むのは、中身の safe area がタブバーの高さを既に含み、
    /// 高さを数で持たずに済むため。
    /// 既知の制限: この余白は `NavigationStack` の中の一覧まで届かず、末尾の行が帯の下に残る
    /// （iOS 18.6 の Simulator で確認）。
    @ViewBuilder
    private func legacyMiniPlayerInset(
        for tab: RootTab, @ViewBuilder content: () -> some View
    ) -> some View {
        if #available(iOS 26, *) {
            content()
        } else {
            content().safeAreaInset(edge: .bottom, spacing: 0) {
                // 一度開いたタブは裏でも生き続ける。帯を全部に置くと、見えていない帯が
                // `miniPlayerSource` を上書きして展開の出発点が狂うので、選択中のタブだけに置く。
                if showsMiniPlayer, selection == tab {
                    MiniPlayerView(onFrameChange: { miniPlayerSource.rect = $0 }) { showsPlayer = true }
                        .legacyGlass(.ultraThinMaterial, in: .capsule)
                        .background { PlayerZoomSource(source: miniPlayerSource) }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                }
            }
        }
    }
}
