import AVFoundation
import Foundation

/// 再生の失敗を、利用者が次に何をすればよいか分かる文言にする。
///
/// AVFoundation の説明は「Operation Stopped」のように原因も対処も伝わらないので、画面には出さない。
nonisolated enum PlaybackFailureMessage {
    private static let unsupportedCodes: Set<AVError.Code> = [
        .fileFormatNotRecognized, .fileFailedToParse, .decoderNotFound, .decodeFailed, .undecodableMediaData,
        .contentIsNotAuthorized, .contentIsProtected,
    ]
    private static let unavailableCodes: Set<URLError.Code> = [
        .badServerResponse, .fileDoesNotExist, .resourceUnavailable, .userAuthenticationRequired,
        .noPermissionsToReadFile,
    ]

    static func text(for error: (any Error)?) -> String {
        if TransientNetworkError.matches(error) {
            return String(localized: "通信が途切れたため再生できませんでした。接続を確認して、もう一度お試しください。")
        }
        // 包まれた通信の失敗の方が具体的なので、AVFoundation の分類より先に見る。
        if contains(error, where: isUnavailable) {
            return String(localized: "サーバーから曲を読み込めませんでした。曲が削除されていないか、サーバーの状態を確認してください。")
        }
        if contains(error, where: isUnsupported) {
            return String(localized: "この曲の形式を再生できませんでした。設定で音質を変えて、もう一度お試しください。")
        }
        return String(localized: "再生を続けられませんでした。もう一度お試しください。")
    }

    private static func contains(_ error: (any Error)?, where predicate: (NSError) -> Bool) -> Bool {
        guard let error = error as NSError? else { return false }
        return predicate(error) || error.underlyingErrors.contains { contains($0, where: predicate) }
    }

    private static func isUnavailable(_ error: NSError) -> Bool {
        error.domain == NSURLErrorDomain && unavailableCodes.contains(URLError.Code(rawValue: error.code))
    }

    private static func isUnsupported(_ error: NSError) -> Bool {
        error.domain == AVFoundationErrorDomain
            && AVError.Code(rawValue: error.code).map(unsupportedCodes.contains) == true
    }
}
