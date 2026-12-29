import SwiftUI

extension EnvironmentValues {
    /// 配下のアートワークを端末にある画像だけで描くか。ダウンロード済みの画面が、行や背景までまとめて指定する。
    @Entry var artworkCacheOnly = false
}

/// Jellyfin のアートワークを表示する。読み込み中はプレースホルダーを出し、完了時にクロスフェードする。
struct ArtworkView: View {
    let item: MediaItem?
    var size: CGFloat
    var cornerRadius: CGFloat = 8
    /// 見た目の伸縮で画像を取り直さないよう、取得時の解像度を表示寸法から独立させる。
    var requestSize: CGFloat?

    @Environment(AuthStore.self) private var auth
    @Environment(\.artworkCacheOnly) private var cacheOnly
    @State private var state = ArtworkViewState<UIImage>()
    @Environment(\.scenePhase) private var scenePhase

    private var request: ArtworkRequest? {
        ArtworkRequest(item: item, client: auth.client, size: requestSize ?? size)?.restrictedToCache(cacheOnly)
    }

    private struct LoadKey: Equatable {
        let request: ArtworkRequest?
        let retry: Int
    }

    var body: some View {
        Group {
            if let image = state.image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: cornerRadius))
        .overlay {
            // 白いアートワークが背景に溶けないよう、ごく薄い境界線を重ねる。
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
        }
        .task(id: LoadKey(request: request, retry: state.retryGeneration)) { await load() }
        .onChange(of: scenePhase) { _, phase in
            // 通信失敗後にアプリへ戻ったときは、同じ曲のままでも取得をやり直せる。
            if phase == .active { state.retryIfNeeded() }
        }
    }

    private var placeholder: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            Image(systemName: iconName)
                .font(.system(size: size * 0.32, weight: .light))
                .foregroundStyle(.tertiary)
        }
    }

    private var iconName: String {
        switch item?.type {
        case .musicArtist: "music.microphone"
        case .playlist: "music.note.list"
        default: "music.note"
        }
    }

    private func load() async {
        let request = request
        state.begin(request)
        guard let request else { return }
        let result = await ArtworkLoader.shared.image(for: request)
        let current = self.request
        let isCancelled = Task.isCancelled
        // 画像の差し替えだけをクロスフェードし、失敗の記録は動かさない。
        switch result {
        case .success:
            withAnimation(.easeOut(duration: 0.2)) {
                state.receive(result, for: request, current: current, isCancelled: isCancelled)
            }
        case .failure:
            state.receive(result, for: request, current: current, isCancelled: isCancelled)
        }
    }
}
