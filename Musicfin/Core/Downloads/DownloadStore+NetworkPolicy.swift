import Foundation
import Observation

// MARK: - 回線の制限

extension DownloadStore {
    var isWiFiOnly: Bool { settings?.wifiOnlyDownloads ?? true }
    var isWaitingForWiFi: Bool { isWiFiOnly && (cellularState ?? isOnCellularProvider()) }

    func setCellularState(_ isOnCellular: Bool) {
        cellularState = isOnCellular
        applyNetworkPolicy()
    }

    func noteWaitingForWiFi() {
        if isWaitingForWiFi, !queue.isEmpty { errorMessage = DownloadError.wifiRequired.localizedDescription }
    }

    /// 設定を変えた瞬間に、待っている曲を始めたり、モバイル回線の受信を止めたりする。
    func observeNetworkPolicy() {
        withObservationTracking {
            _ = settings?.wifiOnlyDownloads
        } onChange: { [weak self] in
            // 知らせは値が変わる直前に届くので、変わった後に読み直す。
            Task { @MainActor in
                self?.applyNetworkPolicy()
                self?.observeNetworkPolicy()
            }
        }
    }
}
