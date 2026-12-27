import SwiftUI

/// ダウンロードの品質と通信の制限。音質の節と同じカードの形にする。
struct DownloadSettingsSection: View {
    @Environment(PlaybackSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings

        VStack(alignment: .leading, spacing: 12) {
            Text("ダウンロード").font(.title3.bold())
            VStack(spacing: 0) {
                qualityPicker(selection: $settings.downloadQuality)
                    .padding(16)
                Divider().padding(.horizontal, 16)
                Toggle(isOn: $settings.wifiOnlyDownloads) {
                    HStack(spacing: 12) {
                        Image(systemName: "wifi").foregroundStyle(.tint).frame(width: 24)
                        Text("Wi-Fi接続時のみダウンロード")
                    }
                }
                .padding(16)
                .accessibilityIdentifier("account.download.wifi-only")
            }
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
        }
        .sensoryFeedback(.selection, trigger: settings.downloadQuality)
    }

    private func qualityPicker(selection: Binding<DownloadQuality>) -> some View {
        Menu {
            Picker("ダウンロード品質", selection: selection) {
                ForEach(DownloadQuality.allCases) { quality in
                    Text(quality.title).tag(quality)
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle").foregroundStyle(.tint).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text("ダウンロード品質")
                    Text(selection.wrappedValue.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(selection.wrappedValue.title).foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("account.download.quality")
        .accessibilityValue(selection.wrappedValue.title)
    }
}
