import SwiftUI

/// アプリのルート。3 タブとミニプレイヤー、フルプレイヤーの提示を束ねる。
struct RootView: View {
    @Environment(PlaybackEngine.self) private var player
    @State private var isShowingNowPlaying = false

    var body: some View {
        // 各タブが NavigationStack を持ち、タブごとに独立した遷移履歴を保つ。
        TabView {
            Tab("ホーム", systemImage: "house.fill") {
                NavigationStack { HomeView() }
            }
            Tab("ライブラリ", systemImage: "square.stack.fill") {
                NavigationStack { LibraryView() }
            }
            Tab(role: .search) {
                NavigationStack { SearchView() }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            // 現在曲が無ければアクセサリごと出さない。一時停止中は表示を保つ。
            if player.currentItem != nil {
                MiniPlayerView { isShowingNowPlaying = true }
            }
        }
        .sheet(isPresented: $isShowingNowPlaying) {
            NowPlayingView()
        }
    }
}
