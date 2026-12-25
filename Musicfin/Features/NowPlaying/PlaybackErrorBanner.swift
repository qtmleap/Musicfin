import SwiftUI

/// 再生の失敗を、フルプレイヤーを開いたまま伝える帯。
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
                    .foregroundStyle(.secondary)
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
