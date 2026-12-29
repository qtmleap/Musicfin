import SwiftUI

/// 曲や入れ物のダウンロードの状態。画面ごとに `DownloadStore` の値を読み分けないよう 1 つに畳む。
enum DownloadButtonState: Equatable {
    case notDownloaded
    case waiting
    case downloading(Double)
    case paused(Double)
    case downloaded
    case failed

    var actionLabel: LocalizedStringKey {
        switch self {
        case .notDownloaded: "ダウンロード"
        case .waiting, .downloading: "ダウンロードを一時停止"
        case .paused: "ダウンロードを再開"
        case .downloaded: "ダウンロードを削除"
        case .failed: "ダウンロードを再試行"
        }
    }

    var valueText: String {
        switch self {
        case .notDownloaded: String(localized: "未ダウンロード")
        case .waiting: String(localized: "待機中")
        case .downloading(let progress):
            String(localized: "ダウンロード中 \(progress.formatted(.percent.precision(.fractionLength(0))))")
        case .paused: String(localized: "一時停止中")
        case .downloaded: String(localized: "ダウンロード済み")
        case .failed: String(localized: "ダウンロードに失敗")
        }
    }
}

extension DownloadStore {
    func buttonState(forTrackID trackID: String) -> DownloadButtonState {
        if isDownloaded(trackID: trackID) { return .downloaded }
        switch taskState(for: trackID) {
        case nil: return .notDownloaded
        case .queued: return .waiting
        case .downloading(let progress, _, _): return .downloading(progress)
        case .paused(let progress): return .paused(progress)
        case .failed: return .failed
        }
    }

    func buttonState(forContainerID containerID: String, trackIDs: [String]) -> DownloadButtonState {
        switch containerStatus(containerID: containerID, trackIDs: trackIDs) {
        // 一部だけ入っているときに押すと、残りを取りに行く。
        case .notDownloaded, .partiallyDownloaded: .notDownloaded
        case .inProgress(_, _, let fraction, let isPaused): isPaused ? .paused(fraction) : .downloading(fraction)
        case .downloaded: .downloaded
        case .failed: .failed
        }
    }
}

/// 確認を挟んでから消すダウンロード。メニュー・一覧・保存容量の画面で同じ確認を出す。
enum DownloadRemoval: Identifiable {
    case track(MediaItem)
    /// 曲を渡さなければ、保存したときの控えに載っている曲を消す。
    case container(MediaItem, trackIDs: [String] = [])

    var item: MediaItem {
        switch self {
        case .track(let item), .container(let item, _): item
        }
    }

    var id: String { item.id }

    func perform(on downloads: DownloadStore) async {
        switch self {
        case .track(let item): await downloads.removeDownload(trackID: item.id)
        case .container(let item, let trackIDs): await downloads.removeContainer(item.id, trackIDs: trackIDs)
        }
    }
}

extension View {
    func confirmsDownloadRemoval(_ removal: Binding<DownloadRemoval?>, downloads: DownloadStore?) -> some View {
        confirmationDialog(
            "ダウンロードを削除しますか？",
            isPresented: Binding(get: { removal.wrappedValue != nil }, set: { if !$0 { removal.wrappedValue = nil } }),
            titleVisibility: .visible,
            presenting: removal.wrappedValue
        ) { target in
            Button("ダウンロードを削除", role: .destructive) {
                guard let downloads else { return }
                Task { await target.perform(on: downloads) }
            }
        } message: { target in
            Text(target.item.displayName)
        }
    }
}

/// ダウンロードの状態を 1 つの丸いボタンで示し、押すと状態に応じた次の操作をする。
struct DownloadStatusButton: View {
    enum Target {
        case track(MediaItem)
        case container(MediaItem, tracks: [MediaItem])
    }

    let target: Target
    var diameter: CGFloat = 48
    var symbolSize: CGFloat = 17
    var foreground: Color = .primary
    var fill: Color = .clear

    @Environment(DownloadStore.self) private var downloads: DownloadStore?
    @State private var removal: DownloadRemoval?

    var body: some View {
        if let downloads {
            let state = state(in: downloads)
            Button {
                perform(state, on: downloads)
            } label: {
                glyph(state)
                    .foregroundStyle(foreground)
                    .frame(width: diameter, height: diameter)
                    .background(fill, in: .circle)
                    // 行の中で小さく描くときも、当たり判定は 44 pt を下回らせない。
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(state.actionLabel))
            .accessibilityValue(state.valueText)
            .contextMenu {
                if isActive(state) {
                    Button("ダウンロードをキャンセル", systemImage: "xmark", role: .destructive) { cancel(on: downloads) }
                }
            }
            .confirmsDownloadRemoval($removal, downloads: downloads)
        }
    }

    @ViewBuilder
    private func glyph(_ state: DownloadButtonState) -> some View {
        switch state {
        case .notDownloaded: symbol("arrow.down")
        case .waiting: ProgressView().controlSize(.small)
        case .downloading(let progress): ring(progress, systemImage: "pause.fill")
        case .paused(let progress): ring(progress, systemImage: "play.fill")
        case .downloaded: symbol("checkmark")
        case .failed: symbol("arrow.clockwise")
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: symbolSize, weight: .semibold))
    }

    private func ring(_ progress: Double, systemImage: String) -> some View {
        ZStack {
            Circle().stroke(foreground.opacity(0.25), lineWidth: 2.5)
            Circle()
                // 0 % でも輪の始点が見えないと、押せたのかどうかが分からない。
                .trim(from: 0, to: max(min(progress, 1), 0.03))
                .stroke(foreground, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: systemImage).font(.system(size: symbolSize * 0.55))
        }
        .frame(width: symbolSize * 1.6, height: symbolSize * 1.6)
    }

    private func isActive(_ state: DownloadButtonState) -> Bool {
        switch state {
        case .waiting, .downloading, .paused, .failed: true
        case .notDownloaded, .downloaded: false
        }
    }

    private func state(in downloads: DownloadStore) -> DownloadButtonState {
        switch target {
        case .track(let track): downloads.buttonState(forTrackID: track.id)
        case .container(let container, let tracks):
            downloads.buttonState(forContainerID: container.id, trackIDs: tracks.map(\.id))
        }
    }

    private func perform(_ state: DownloadButtonState, on downloads: DownloadStore) {
        switch (state, target) {
        case (.notDownloaded, .track(let track)): downloads.download(track: track)
        case (.notDownloaded, .container(let container, let tracks)):
            downloads.download(container: container, tracks: tracks)
        case (.waiting, .track(let track)), (.downloading, .track(let track)):
            downloads.pauseDownload(trackID: track.id)
        case (.waiting, .container(let container, let tracks)), (.downloading, .container(let container, let tracks)):
            downloads.pauseContainer(
                containerID: container.id, trackIDs: targetIDs(of: container, tracks, in: downloads))
        case (.paused, .track(let track)): downloads.resumeDownload(trackID: track.id)
        case (.paused, .container(let container, let tracks)):
            downloads.resumeContainer(
                containerID: container.id, trackIDs: targetIDs(of: container, tracks, in: downloads))
        case (.failed, .track(let track)): downloads.retryDownload(trackID: track.id)
        case (.failed, .container(let container, let tracks)):
            downloads.retryContainer(
                containerID: container.id, trackIDs: targetIDs(of: container, tracks, in: downloads))
        case (.downloaded, .track(let track)): removal = .track(track)
        case (.downloaded, .container(let container, let tracks)):
            removal = .container(container, trackIDs: targetIDs(of: container, tracks, in: downloads))
        }
    }

    private func cancel(on downloads: DownloadStore) {
        switch target {
        case .track(let track): downloads.cancelDownload(trackID: track.id)
        case .container(let container, let tracks):
            downloads.cancelContainer(
                containerID: container.id, trackIDs: targetIDs(of: container, tracks, in: downloads))
        }
    }

    /// 出ている状態を数えたのと同じ曲。控えだけから探すと、表示と違う曲を操作してしまう。
    private func targetIDs(of container: MediaItem, _ tracks: [MediaItem], in downloads: DownloadStore) -> [String] {
        downloads.resolvedContainerDownload(containerID: container.id, trackIDs: tracks.map(\.id)).trackIDs
    }
}
