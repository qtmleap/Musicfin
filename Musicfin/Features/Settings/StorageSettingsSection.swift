import SwiftUI

/// 失敗を知らせる浮き表示は根の画面が出すので、設定の sheet に隠れて見えないまま消える。
/// `downloads.errorMessage` は根が先に受け取って空にするため、浮き表示の中身から拾い、閉じるまで残る形で出し直す。
struct CoveredToastErrorAlert: ViewModifier {
    var isActive = true

    @Environment(AppToastCenter.self) private var toastCenter: AppToastCenter?
    @State private var message: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: toastCenter?.current) { _, toast in
                guard isActive, let toast, toast.style == .error else { return }
                message = toast.message
                // 残すと、sheet を閉じた後に同じ失敗をもう一度見せてしまう。
                toastCenter?.dismiss()
            }
            .alert(
                Text(message ?? ""), isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })
            ) {
                Button("閉じる", role: .cancel) {}
            }
    }
}

/// 端末の保存容量の内訳と、作り直せるキャッシュの消去。
struct StorageSettingsSection: View {
    private enum CacheKind {
        case artwork, network
    }

    /// 曲の量が変わらなくても、一覧の読み直しや管理外のファイルで内訳は変わる。
    private nonisolated struct RefreshKey: Equatable {
        let downloadedBytes: Int64
        let orphanedBytes: Int64
        let ledgerState: DownloadLedgerState
    }

    @Environment(DownloadStore.self) private var downloads: DownloadStore?
    @Environment(PlaybackSettings.self) private var settings
    @Environment(StorageUsageManager.self) private var usage: StorageUsageManager?
    @State private var showsDownloads = false
    @State private var pendingClear: CacheKind?

    var body: some View {
        if let downloads {
            content(downloads)
                // ダウンロードの増減や一覧の状態で内訳が変わるので、それらを鍵にして数え直す。
                .task(
                    id: RefreshKey(
                        downloadedBytes: downloads.totalDownloadedBytes, orphanedBytes: downloads.orphanedBytes,
                        ledgerState: downloads.ledgerState)
                ) { await usage?.refresh() }
                .sheet(isPresented: $showsDownloads) { DownloadedStorageDetailView() }
                // 内訳を開いている間は、手前のそちらに任せる。
                .modifier(CoveredToastErrorAlert(isActive: !showsDownloads))
        }
    }

    private func content(_ downloads: DownloadStore) -> some View {
        let breakdown = usage?.breakdown
        // 一覧を読めなかった曲もディスクを占めるので、一覧が空でも 0 とは限らない。
        let downloadedBytes =
            breakdown?.downloadedAudioBytes ?? (downloads.totalDownloadedBytes + downloads.orphanedBytes)

        return VStack(alignment: .leading, spacing: 12) {
            Text("ストレージ")
                .font(.title3.bold())
                .accessibilityIdentifier("account.storage.section")
            VStack(spacing: 0) {
                downloadsRow(bytes: downloadedBytes)
                divider
                valueRow("アートワークキャッシュ", systemImage: "photo", bytes: breakdown?.artworkCacheBytes)
                divider
                limitPicker
                divider
                clearButton("アートワークキャッシュを消去", kind: .artwork)
                    .accessibilityIdentifier("account.storage.artwork.clear")
                divider
                valueRow(
                    "通信キャッシュ", systemImage: "network",
                    bytes: breakdown.map { $0.urlCacheBytes + $0.temporaryFilesBytes })
                divider
                clearButton("通信キャッシュを消去", kind: .network)
                    .accessibilityIdentifier("account.storage.network.clear")
                divider
                valueRow(
                    "合計", systemImage: "internaldrive",
                    bytes: breakdown.map {
                        downloadedBytes + $0.artworkCacheBytes + $0.urlCacheBytes + $0.temporaryFilesBytes
                    })
            }
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
        }
        .confirmationDialog(
            "キャッシュを消去しますか？",
            isPresented: Binding(get: { pendingClear != nil }, set: { if !$0 { pendingClear = nil } }),
            titleVisibility: .visible, presenting: pendingClear
        ) { kind in
            Button("消去", role: .destructive) { clear(kind) }
        } message: { _ in
            Text("ダウンロードした曲は残ります。")
        }
    }

    private var divider: some View {
        Divider().padding(.horizontal, 16)
    }

    private func downloadsRow(bytes: Int64) -> some View {
        Button {
            showsDownloads = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle").foregroundStyle(.tint).frame(width: 24)
                Text("ダウンロードした曲")
                Spacer()
                Text(Self.size(bytes)).monospacedDigit().foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(16)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("account.storage.downloads")
        .accessibilityValue(Self.size(bytes))
    }

    private func valueRow(_ title: LocalizedStringKey, systemImage: String, bytes: Int64?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage).foregroundStyle(.tint).frame(width: 24)
            Text(title)
            Spacer()
            if let bytes {
                Text(Self.size(bytes)).monospacedDigit().foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .padding(16)
        .accessibilityElement(children: .combine)
    }

    private var limitPicker: some View {
        let selection = Binding(
            get: { settings.artworkCacheLimit },
            set: { limit in
                settings.artworkCacheLimit = limit
                Task { await usage?.applyArtworkCacheLimit(limit) }
            })

        return Menu {
            Picker("キャッシュの上限", selection: selection) {
                ForEach(ArtworkCacheLimit.allCases) { limit in
                    Text(limit.title).tag(limit)
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "gauge.with.dots.needle.67percent").foregroundStyle(.tint).frame(width: 24)
                Text("キャッシュの上限")
                Spacer()
                Text(settings.artworkCacheLimit.title).foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("account.storage.artwork.limit")
        .accessibilityValue(settings.artworkCacheLimit.title)
    }

    private func clearButton(_ title: LocalizedStringKey, kind: CacheKind) -> some View {
        Button(role: .destructive) {
            pendingClear = kind
        } label: {
            Text(title)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                // 上の行の文字と左端を揃える（記号の幅 24 pt ＋ 間隔 12 pt）。
                .padding(.leading, 36)
                .padding(16)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(usage?.isClearing ?? true)
    }

    private func clear(_ kind: CacheKind) {
        Task {
            switch kind {
            case .artwork: await usage?.clearArtworkCache()
            case .network: await usage?.clearNetworkAndTempCache()
            }
        }
    }

    static func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }
}
