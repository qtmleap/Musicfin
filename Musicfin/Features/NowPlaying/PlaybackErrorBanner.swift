import SwiftUI

/// 再生の失敗を、画面を開いたまま伝える帯。
/// alert にしないのは、操作を塞がず、別の曲へ移る操作もそのまま使えるようにするため。
/// 再生側の型は受け取らず、文言と操作だけを受ける。
struct PlaybackErrorBanner: View {
    let message: String
    let onRetry: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
                .padding(.top, 2)
                // 意味は見出しが伝えるので、読み上げを重ねない。
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text("再生できませんでした")
                    .font(.subheadline.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Button(action: onRetry) {
                    Text("再試行")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .accessibilityIdentifier("playback.error.retry")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    // ボタンの中の階層スタイルは tint の濃淡になり地に沈むので、ラベル色を直に指す。
                    .foregroundStyle(Color.primary)
                    // 記号は小さいので、押せる範囲は 44 pt を確保する。
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel("エラーを閉じる")
            .accessibilityIdentifier("playback.error.dismiss")
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .compatibleGlass(in: .rect(cornerRadius: 16))
        // 帯の識別子が子のボタンの識別子を上書きしないよう、入れ物として扱う。
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.error.banner")
    }
}

/// フルプレイヤーの外で出す帯。再生側の状態をここで読み、`RootView` 全体を描き直させない。
struct RootPlaybackErrorBanner: View {
    /// フルプレイヤーが開いている間は、そちらの帯と二重に出さない。
    let isActive: Bool

    @Environment(PlaybackEngine.self) private var player

    var body: some View {
        if isActive, let error = player.playbackError {
            PlaybackErrorBanner(
                message: error.message,
                onRetry: { player.retryCurrentTrack() },
                onDismiss: { player.clearPlaybackError() }
            )
            // 浮き表示の置き場は `RootView` の tint の外にあるので、揃え直す。
            .tint(.pink)
            .frame(maxWidth: 520)
            .padding(.horizontal, 16)
            // 戻る操作やツールバーを塞がないよう、ナビゲーションバー（44 pt）の下へ置く。
            .padding(.top, 52)
            // 画面の上端に現れるだけでは VoiceOver が気付けないので、自分で読み上げる。
            .task(id: error.message) {
                AccessibilityNotification.Announcement(String(localized: "再生できませんでした")).post()
            }
        }
    }
}
