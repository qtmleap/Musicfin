import SwiftUI

extension RootView {
    @ViewBuilder
    var phoneTabs: some View {
        // OS の版だけで分け、再生の有無では分けない。`TabView` の外で分けると作り直しになり、
        // 再生を始めた瞬間に各タブの経路とスクロール位置が消える。
        if #available(iOS 26.1, *) {
            phoneTabView
                .tabBarMinimizeBehavior(.onScrollDown)
                // 中身を空にするだけではガラスの帯が残るので、帯そのものを出さない。
                .tabViewBottomAccessory(isEnabled: showsMiniPlayer) { accessoryMiniPlayer }
        } else if #available(iOS 26, *) {
            phoneTabView
                .tabBarMinimizeBehavior(.onScrollDown)
                .tabViewBottomAccessory {
                    // 26.0 には帯を消す手段が無い。空のガラスは壊れて見えるので、停止中と分かる中身を置く。
                    if showsMiniPlayer { accessoryMiniPlayer } else { idleAccessory }
                }
        } else {
            phoneTabView
        }
    }

    @available(iOS 26, *)
    private var accessoryMiniPlayer: some View {
        TabAccessoryMiniPlayerView(
            onFrameChange: { miniPlayerSource.rect = $0 },
            // accessory の中はガラスが明暗を切り替えることがあるので、外の値を渡す。
            appColorScheme: colorScheme,
            onOpenPlayer: openPlayer
        )
        .background { PlayerZoomSource(source: miniPlayerSource) }
    }

    /// 開く先の曲が無いので、押せる見た目にしない。
    private var idleAccessory: some View {
        Label("再生していません", systemImage: "music.note")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("miniplayer.idle")
    }

    private var phoneTabView: some View {
        TabView(selection: $selection) {
            Tab("ホーム", systemImage: "house", value: .home) {
                legacyMiniPlayerInset(for: .home) { homeNavigation }
            }
            Tab("新着", systemImage: "square.grid.2x2", value: .new) {
                legacyMiniPlayerInset(for: .new) {
                    NavigationStack(path: $newPath) { NewView().appNavigationDestinations() }
                }
            }
            Tab("ラジオ", systemImage: "dot.radiowaves.left.and.right", value: .radio) {
                legacyMiniPlayerInset(for: .radio) {
                    NavigationStack(path: $radioPath) { RadioView().appNavigationDestinations() }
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
    /// その高さを数で持たずに済むため。
    @ViewBuilder
    private func legacyMiniPlayerInset(
        for tab: RootTab, @ViewBuilder content: () -> some View
    ) -> some View {
        if #available(iOS 26, *) {
            content()
        } else {
            content()
                // safe area の差し込みは `NavigationStack` の中の一覧まで届かない（iOS 18.6 で確認）。
                // 環境を伝う余白も足して、末尾の行が帯の下に残らないようにする。
                .contentMargins(.bottom, showsMiniPlayer ? legacyBandHeight : nil, for: .scrollContent)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    // 一度開いたタブは裏でも生き続ける。帯を全部に置くと、見えていない帯が
                    // `miniPlayerSource` を上書きして展開の出発点が狂うので、選択中のタブだけに置く。
                    if showsMiniPlayer, selection == tab {
                        MiniPlayerView(onFrameChange: { miniPlayerSource.rect = $0 }, onOpenPlayer: openPlayer)
                            .legacyGlass(.regularMaterial, in: .capsule)
                            .background { PlayerZoomSource(source: miniPlayerSource) }
                            .padding(.horizontal, 12)
                            .padding(.bottom, 8)
                            .onGeometryChange(for: CGFloat.self) {
                                $0.size.height
                            } action: {
                                legacyBandHeight = $0
                            }
                    }
                }
        }
    }
}
