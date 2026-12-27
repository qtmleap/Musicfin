import SwiftUI

// 設定画面の選択行。`SettingsView.swift` を行数の上限内に保つために分けている。

/// 音質の 1 行。
struct QualityPicker: View {
    let title: LocalizedStringResource
    let systemImage: String
    @Binding var selection: StreamQuality

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(StreamQuality.allCases) { quality in
                    Text(quality.title).tag(quality)
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: systemImage).foregroundStyle(.tint).frame(width: 24)
                Text(title)
                Spacer()
                Text(selection.title).foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(selection.title)
    }
}

#if DEBUG
/// 行送りの動き方の 4 択。行の形は `PlayerStylePicker` に合わせる（同じ画面に並ぶので形を変えない）。
struct LyricsAnimationPicker: View {
    @Binding var selection: LyricsScrollAnimation

    var body: some View {
        Menu {
            Picker("歌詞の行送り", selection: $selection) {
                ForEach(LyricsScrollAnimation.allCases) { animation in
                    Text(animation.title).tag(animation)
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "quote.bubble").foregroundStyle(.tint).frame(width: 24)
                Text("歌詞の行送り")
                Spacer()
                Text(selection.title).foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(selection.title)
    }
}

/// 開き方の 2 択。行の形は `QualityPicker` に合わせる（同じ画面に並ぶので形を変えない）。
struct PlayerStylePicker: View {
    @Binding var selection: PlayerPresentationStyle

    var body: some View {
        Menu {
            Picker("開き方", selection: $selection) {
                ForEach(PlayerPresentationStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "rectangle.expand.vertical").foregroundStyle(.tint).frame(width: 24)
                Text("開き方")
                Spacer()
                Text(selection.title).foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(selection.title)
    }
}

#endif
