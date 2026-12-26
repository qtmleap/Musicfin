import SwiftUI
import UIKit

/// Apple Music と同じく通常時はつまみを隠し、ドラッグ中だけ小さく示すシークバー。
struct PlayerSeekBar: View {
    let value: TimeInterval
    let duration: TimeInterval
    let isScrubbing: Bool
    let onChanged: (TimeInterval) -> Void
    let onEnded: (TimeInterval) -> Void
    /// 成立後の取り消し。確定させずにプレビューだけ畳む（仕様 4.2 章）。
    let onCancelled: () -> Void
    let adjust: (TimeInterval) -> Void

    var body: some View {
        GeometryReader { geometry in
            let progress = duration > 0 ? min(max(value / duration, 0), 1) : 0
            ZStack(alignment: .leading) {
                // 線の輪郭を実測すると Apple 実機は 21px ＝ 7 pt。音量のバーとは同じ太さで揃える。
                Capsule().fill(.secondary.opacity(0.28)).frame(height: 7)
                Capsule().fill(.primary.opacity(0.55)).frame(width: geometry.size.width * progress, height: 7)
                if isScrubbing {
                    Circle()
                        .fill(.primary)
                        .frame(width: 10, height: 10)
                        .offset(x: geometry.size.width * progress - 5)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(
                SeekGesture(
                    onChanged: { point in
                        if let time = time(at: point.x, width: geometry.size.width) { onChanged(time) }
                    },
                    onEnded: { point in
                        if let time = time(at: point.x, width: geometry.size.width) { onEnded(time) }
                    },
                    onCancelled: onCancelled
                )
            )
        }
        .frame(height: 44)
        // VoiceOver の調整には方向も距離も課さない（仕様 4.2 章）。認識器は本文の側にしか付いていない。
        .accessibilityElement()
        .accessibilityLabel("再生位置")
        .accessibilityValue(value.timeLabel)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(10)
            case .decrement: adjust(-10)
            @unknown default: break
            }
        }
    }

    /// 再生時間が無効なら `nil`。`disabled` では UIKit の認識器まで止まるとは限らないので、
    /// 「受け付けない」（仕様 4.2 章）は換算のここで断つ。0 を返すと先頭へシークしてしまう。
    private func time(at x: CGFloat, width: CGFloat) -> TimeInterval? {
        guard duration > 0, width > 0 else { return nil }
        return duration * min(max(x / width, 0), 1)
    }
}

/// シークバーの当たり判定にだけ付ける認識器。方向の選別は `SeekGestureRecognizer` が持ち、
/// ここは成立した状態遷移を呼び出し側の 3 つの処理へ振り分けるだけにする。
/// `.failed` では UIKit が動作を送らないので、認識前の取り消しは自然に「何もしない」になる。
private struct SeekGesture: UIGestureRecognizerRepresentable {
    let onChanged: (CGPoint) -> Void
    let onEnded: (CGPoint) -> Void
    let onCancelled: () -> Void

    func makeUIGestureRecognizer(context: Context) -> SeekGestureRecognizer {
        SeekGestureRecognizer()
    }

    func handleUIGestureRecognizerAction(_ recognizer: SeekGestureRecognizer, context: Context) {
        let location = context.converter.localLocation
        switch recognizer.state {
        case .began, .changed: onChanged(location)
        case .ended: onEnded(location)
        case .cancelled: onCancelled()
        default: break
        }
    }
}

/// 横ドラッグだけをシークとして成立させ、縦ドラッグは認識を**失敗**させてスクロールへ渡す（仕様 4.2 章）。
/// SwiftUI の `DragGesture` を使わないのは、`onChanged` で更新を止めても成立済みの認識は残り、
/// 本文の縦スクロールを奪ったままになるため。失敗へ落とせるのは UIKit 側の認識器だけ。
/// `private` にしないのは、終了 pan がこの型の失敗を待つ依存を作るため（仕様 4.1.1 章）。
final class SeekGestureRecognizer: UIGestureRecognizer {
    private var origin: CGPoint?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        // 2 本目以降は確定させない。成立前なら失敗、成立後なら取り消しで、どちらもシークしない。
        guard numberOfTouches == 1, let touch = touches.first else {
            state = releaseState(isInterrupted: true)
            return
        }
        origin = touch.location(in: view)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let origin, let touch = touches.first else { return }
        let isTracking: Bool
        switch state {
        case .possible: isTracking = false
        case .began, .changed: isTracking = true
        default: return
        }
        let location = touch.location(in: view)
        let movement = CGPoint(x: location.x - origin.x, y: location.y - origin.y)
        switch PlayerGestureMath.seekMove(isTracking: isTracking, movement: movement) {
        case .undecided: break
        case .yield: state = .failed
        case .begin: state = .began
        case .change: state = .changed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        state = releaseState(isInterrupted: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        state = releaseState(isInterrupted: true)
    }

    private func releaseState(isInterrupted: Bool) -> UIGestureRecognizer.State {
        switch PlayerGestureMath.seekRelease(isTracking: state != .possible, isInterrupted: isInterrupted) {
        case .failed: .failed
        case .ended: .ended
        case .cancelled: .cancelled
        }
    }

    override func reset() {
        super.reset()
        origin = nil
    }

    /// 外側の `ScrollView` にシークの失敗を待たせる。横シークが成立したあと指が縦へ流れても
    /// 本文へ渡らないようにするためで、依存を作るのはこの 1 方向だけ（仕様 4.2 章）。
    /// この認識器はシークバーの当たり判定にしか付いていないので、領域の限定は掛け直さない。
    override func shouldBeRequiredToFail(by other: UIGestureRecognizer) -> Bool {
        guard let scrollView = other.view as? UIScrollView else { return false }
        return other === scrollView.panGestureRecognizer
    }
}
