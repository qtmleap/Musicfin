import SwiftUI

/// 再生中の曲の情報。プレイヤーでは 1 行に省略される曲名の全文と、アルバム・アーティストへの入口を出す。
struct NowPlayingTrackInfoSheet: View {
    let track: MediaItem
    /// 遷移は呼び出し側に任せる。このシートが閉じる前に下のプレイヤーを閉じると、提示が食い違うため。
    let onNavigate: (AppNavigationTarget) -> Void

    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 16) {
                        ArtworkView(item: track, size: 88, cornerRadius: 8)
                        Text(track.displayName)
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .accessibilityElement(children: .combine)
                }
                if track.album != nil || track.displayArtist != nil {
                    Section {
                        if let album = track.album {
                            linkRow(
                                album, hint: "アルバムを表示", systemImage: "square.stack", target: track.parentAlbumTarget)
                        }
                        if let artist = track.displayArtist {
                            linkRow(
                                artist, hint: "アーティストを表示", systemImage: "music.microphone",
                                target: library.artistTarget(for: track))
                        }
                    }
                }
                Section {
                    if let duration = track.duration {
                        LabeledContent("再生時間", value: duration.timeLabel)
                    }
                    if let trackNumber {
                        LabeledContent("トラック番号", value: trackNumber)
                    }
                    if let year = track.productionYear {
                        // 整数のまま補間すると桁区切りが付くので、文字列にしてから渡す。
                        LabeledContent("リリース年", value: String(localized: "\(String(year))年"))
                    }
                }
                .monospacedDigit()
            }
            .navigationTitle("曲の情報")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // 配置の指定だけに頼らず、iPad のキーボードの Escape を確実に結び付ける。
                    Button("閉じる") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .presentationDetents([.medium])
        // 常に暗いプレイヤーの上に重なるので、外観の設定にかかわらず地と文字をまとめて暗い側へ揃える。
        .preferredColorScheme(.dark)
        .tint(.pink)
    }

    /// 複数枚組の 2 枚目以降だけ、番号の前に何枚目かを付ける。1 枚組で「1-5」と出しても区別に役立たない。
    private var trackNumber: String? {
        guard let number = track.indexNumber else { return nil }
        guard let disc = track.parentIndexNumber, disc > 1 else { return String(number) }
        return "\(disc)-\(number)"
    }

    /// 行き先が分からない曲では、同じ行を押せない文字として残す。
    @ViewBuilder
    private func linkRow(
        _ name: String, hint: LocalizedStringKey, systemImage: String, target: AppNavigationTarget?
    ) -> some View {
        if let target {
            Button {
                onNavigate(target)
            } label: {
                HStack {
                    Label(name, systemImage: systemImage)
                        .foregroundStyle(Color.primary)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .accessibilityHint(hint)
        } else {
            Label(name, systemImage: systemImage)
        }
    }
}

#Preview {
    NowPlayingTrackInfoSheet(track: MediaItem(id: "preview-track", name: "夜の散歩", type: .audio)) { _ in }
        .environment(AuthStore())
        .environment(LibraryStore())
}
