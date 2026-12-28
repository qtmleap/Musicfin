import SwiftUI

/// ダウンロードが使っている容量の内訳。作品ごとに消すか、まとめて消す。
struct DownloadedStorageDetailView: View {
    @Environment(DownloadStore.self) private var downloads: DownloadStore?
    @Environment(\.dismiss) private var dismiss
    @State private var removal: DownloadRemoval?
    @State private var confirmsDeleteAll = false

    var body: some View {
        NavigationStack {
            Group {
                if let downloads, downloads.hasDownloadedTracks || !downloads.tasksByTrackID.isEmpty {
                    list(downloads)
                } else {
                    ContentUnavailableView("ダウンロードした音楽はありません", systemImage: "arrow.down.circle")
                }
            }
            .navigationTitle("ダウンロードした曲")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark").foregroundStyle(Color.primary)
                    }
                    // iPad のハードウェアキーボードでは Escape で閉じられるようにする。
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("閉じる")
                    .accessibilityIdentifier("storage.downloads.close")
                }
            }
            .confirmsDownloadRemoval($removal, downloads: downloads)
        }
    }

    private func list(_ downloads: DownloadStore) -> some View {
        // どの作品にも属さない曲は、曲の単位で出さないと消す手段が無くなる。
        let grouped = Set(downloads.containersByID.values.flatMap(\.trackIDs))
        let loose = downloads.downloadedTracks.filter { !grouped.contains($0.id) }

        return List {
            containerSection("アルバム", containers: downloads.downloadedAlbums, in: downloads)
            containerSection("プレイリスト", containers: downloads.downloadedPlaylists, in: downloads)
            if !loose.isEmpty {
                Section("曲") {
                    ForEach(loose) { track in
                        row(track.item, bytes: track.fileSizeBytes, target: .track(track.item))
                    }
                }
            }
            Section {
                Button("すべてのダウンロードを削除", role: .destructive) { confirmsDeleteAll = true }
                    .accessibilityIdentifier("storage.downloads.delete-all")
                    // 確認はボタンから出す。一覧全体に付けると iPad で離れた場所に出る。
                    .confirmationDialog(
                        "すべてのダウンロードを削除しますか？", isPresented: $confirmsDeleteAll, titleVisibility: .visible
                    ) {
                        Button("削除", role: .destructive) {
                            Task { await downloads.removeAllDownloads() }
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private func containerSection(
        _ title: LocalizedStringKey, containers: [DownloadedContainer], in downloads: DownloadStore
    ) -> some View {
        if !containers.isEmpty {
            Section(title) {
                ForEach(containers) { container in
                    row(
                        container.item, bytes: downloads.bytes(forContainerID: container.id),
                        target: .container(container.item))
                }
            }
        }
    }

    private func row(_ item: MediaItem, bytes: Int64, target: DownloadRemoval) -> some View {
        HStack(spacing: 12) {
            Text(item.displayName).lineLimit(1)
            Spacer()
            Text(StorageSettingsSection.size(bytes))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("storage.downloads.row.\(item.id)")
        // 全幅の払いで確認を飛ばさせない。`role` を付けると確認の前に行が消えたように動くので、赤の指定にする。
        .swipeActions(allowsFullSwipe: false) {
            Button("削除", systemImage: "trash") { removal = target }.tint(.red)
        }
    }
}
