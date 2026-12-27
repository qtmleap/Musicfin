import Observation
import SwiftUI

/// 曲やアルバムのメニューから開く遷移先。経路を持つのは root だけなので、各画面は値で依頼する。
nonisolated enum AppNavigationTarget: Hashable, Sendable {
    case album(id: String, name: String?, artist: String?)
    case artist(id: String, name: String?)
}

nonisolated struct AppNavigateAction: Sendable {
    let handler: @MainActor (AppNavigationTarget) -> Void

    @MainActor func callAsFunction(_ target: AppNavigationTarget) { handler(target) }
}

extension EnvironmentValues {
    /// 注入の無い画面（プレビューなど）では何もしない。
    @Entry var appNavigate: AppNavigateAction = AppNavigateAction { _ in }
}

/// 操作の結果を知らせる浮き表示の中身。表示と消去は `AppToastModifier` が受け持つ。
@MainActor
@Observable
final class AppToastCenter {
    nonisolated enum Style: Equatable, Sendable { case success, error }

    nonisolated struct Toast: Equatable, Identifiable, Sendable {
        // 同じ文言を続けて出しても、表示時間を数え直せるように毎回別の値にする。
        let id = UUID()
        let message: String
        let systemImage: String
        let style: Style
    }

    private(set) var current: Toast?

    func showSuccess(_ message: String, systemImage: String = "checkmark.circle.fill") {
        current = Toast(message: message, systemImage: systemImage, style: .success)
    }

    /// 画面の配置を変えずに知らせられる、取り返しのつく失敗に使う。
    func showError(_ message: String, systemImage: String = "exclamationmark.circle.fill") {
        current = Toast(message: message, systemImage: systemImage, style: .error)
    }

    func dismiss() {
        current = nil
    }
}

/// お気に入りの失敗と操作の完了を知らせる浮き表示。重ねて出すので、下の画面の配置は動かない。
struct AppToastModifier<Banner: View>: ViewModifier {
    /// 同時に 2 か所が受け持つと読み上げと消去が重なるので、手前の 1 か所だけを有効にする。
    var isActive = true
    var topPadding: CGFloat = 0
    /// 同じ上端に出る帯は、この表示と重ならないように上へ並べる。
    @ViewBuilder var banner: Banner

    @Environment(LibraryStore.self) private var library
    // プレビューのように置き場が無い環境でも落ちないよう、任意にする。
    @Environment(AppToastCenter.self) private var toastCenter: AppToastCenter?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Presentation: Equatable {
        /// お気に入りの失敗は置き場が別なので、`nil` で見分ける。
        let toastID: UUID?
        let message: String
        let systemImage: String
        let style: AppToastCenter.Style
        let identifier: String
    }

    private var favoriteError: String? { isActive ? library.favoriteErrorMessage : nil }

    /// 失敗の方が取りこぼせないので、完了の知らせより先に出す。
    private var presentation: Presentation? {
        guard isActive else { return nil }
        if let favoriteError {
            return Presentation(
                toastID: nil, message: favoriteError, systemImage: "exclamationmark.circle.fill",
                style: .error, identifier: "favorite.error-toast")
        }
        guard let toast = toastCenter?.current else { return nil }
        return Presentation(
            toastID: toast.id, message: toast.message, systemImage: toast.systemImage, style: toast.style,
            identifier: toast.style == .success ? "app.toast.success" : "app.toast.error")
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                VStack(spacing: 0) {
                    banner
                    ZStack {
                        if let presentation {
                            Label(presentation.message, systemImage: presentation.systemImage)
                                .font(.footnote)
                                .lineLimit(2)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(.ultraThinMaterial, in: .capsule)
                                .padding(.horizontal, 24)
                                .padding(.top, 8)
                                .transition(.opacity)
                                .accessibilityIdentifier(presentation.identifier)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: presentation)
                    // 出ている間も下の navigation bar は操作できるようにする。
                    .allowsHitTesting(false)
                }
                .padding(.top, topPadding)
            }
            .sensoryFeedback(trigger: presentation) { _, shown in
                shown.map { $0.style == .success ? SensoryFeedback.success : .error }
            }
            // 失敗の後に古い完了の知らせが出直すと、成功したように読めるので捨てる。
            .onChange(of: favoriteError) { _, error in
                if error != nil { toastCenter?.dismiss() }
            }
            .task(id: presentation) { await expire() }
    }

    private func expire() async {
        guard let shown = presentation else { return }
        // 数秒で消える表示は VoiceOver の焦点が届かないので、読み上げは自分で送る。
        AccessibilityNotification.Announcement(shown.message).post()
        try? await Task.sleep(for: .seconds(shown.style == .success ? 2.2 : 3))
        // 取り消されたのは次の文言が来たときなので、新しい文言まで消さない。
        guard !Task.isCancelled else { return }
        if shown.toastID == nil {
            library.favoriteErrorMessage = nil
        } else if toastCenter?.current?.id == shown.toastID {
            toastCenter?.dismiss()
        }
    }
}
