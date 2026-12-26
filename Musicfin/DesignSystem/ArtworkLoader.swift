import Foundation
import UIKit

/// 表示する画像だけを復号してメモリへ置き、画面外の先読みは圧縮データのままディスクへ残す。
actor ArtworkLoader {
    typealias Fetch = @Sendable (ArtworkRequest) async -> Result<Data, ArtworkFailure>
    typealias Decode = @Sendable (Data) -> CGImage?

    static let shared = ArtworkLoader()

    private let fetch: Fetch
    private let decode: Decode
    /// 共有中の取得に相乗りするたびに呼ばれる。全員が合流してから応答する検証を、時間待ちなしで行うために使う。
    private let onJoin: (@Sendable () -> Void)?

    private let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 300
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()
    private var inFlight: [String: Task<Result<UIImage, ArtworkFailure>, Never>] = [:]

    init(
        fetch: @escaping Fetch = { await ArtworkDataStore.shared.data(for: $0) },
        decode: @escaping Decode = { ArtworkImageDecoder.decode($0) },
        onJoin: (@Sendable () -> Void)? = nil
    ) {
        self.fetch = fetch
        self.decode = decode
        self.onJoin = onJoin
    }

    /// 既存の URL だけの呼び出しは匿名の範囲で保持し、表示側の認証を引き継がない。
    func image(for url: URL) async -> UIImage? {
        try? await image(for: ArtworkRequest(url: url)).get()
    }

    func image(for request: ArtworkRequest) async -> Result<UIImage, ArtworkFailure> {
        let key = request.storageKey
        if let image = cache.object(forKey: key as NSString) { return .success(image) }
        if let existing = inFlight[key] {
            onJoin?()
            return await existing.value
        }
        let task = Task<Result<UIImage, ArtworkFailure>, Never> {
            switch await self.fetch(request) {
            case .failure(let failure):
                return .failure(failure)
            case .success(let bytes):
                guard let decoded = self.decode(bytes) else { return .failure(.invalidImage) }
                // 表示時の遅延復号を避け、メインスレッドには描ける画像を渡す。
                return .success(UIImage(cgImage: decoded))
            }
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        if case .success(let image) = result {
            let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 1
            cache.setObject(image, forKey: key as NSString, cost: cost)
        }
        return result
    }
}
