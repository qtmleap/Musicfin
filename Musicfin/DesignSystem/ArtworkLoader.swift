import Foundation
import UIKit

/// 表示する画像だけを復号してメモリへ置き、画面外の先読みは圧縮データのままディスクへ残す。
actor ArtworkLoader {
    typealias Fetch = @Sendable (ArtworkRequest) async -> Result<Data, ArtworkFailure>
    typealias Decode = @Sendable (Data) -> CGImage?
    typealias ClearStore = @Sendable () async -> Void

    static let shared = ArtworkLoader()

    private let fetch: Fetch
    private let decode: Decode
    private let clearStore: ClearStore
    /// 共有中の取得に相乗りするたびに呼ばれる。全員が合流してから応答する検証を、時間待ちなしで行うために使う。
    private let onJoin: (@Sendable () -> Void)?

    private let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 300
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()
    private var inFlight: [String: Task<Result<UIImage, ArtworkFailure>, Never>] = [:]
    /// 全消去した回数。消す前に始まった取得が、後から前の利用者の画像をメモリへ書き戻すのを防ぐ。
    private var clearGeneration = 0

    init(
        fetch: @escaping Fetch = { await ArtworkDataStore.shared.data(for: $0) },
        decode: @escaping Decode = { ArtworkImageDecoder.decode($0) },
        clearStore: @escaping ClearStore = { await ArtworkLoader.clearSharedStore() },
        onJoin: (@Sendable () -> Void)? = nil
    ) {
        self.fetch = fetch
        self.decode = decode
        self.clearStore = clearStore
        self.onJoin = onJoin
    }

    private static func clearSharedStore() async { await ArtworkDataStore.shared.clearAll() }

    /// 既存の URL だけの呼び出しは匿名の範囲で保持し、表示側の認証を引き継がない。
    func image(for url: URL) async -> UIImage? {
        try? await image(for: ArtworkRequest(url: url)).get()
    }

    func image(for request: ArtworkRequest) async -> Result<UIImage, ArtworkFailure> {
        let key = request.storageKey
        if let image = cache.object(forKey: key as NSString) { return .success(image) }
        // 端末だけの要求が通信する要求と相乗りし合うと、「無し」が通信する側へ渡るので分ける。
        let flightKey = request.cacheOnly ? "cache-only:" + key : key
        if let existing = inFlight[flightKey] {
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
        inFlight[flightKey] = task
        let generation = clearGeneration
        let result = await task.value
        // 消去の後に同じ画像の取得が始まっていることがあるので、その分の相乗り先を外さない。
        guard generation == clearGeneration else { return result }
        inFlight[flightKey] = nil
        if case .success(let image) = result {
            let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 1
            cache.setObject(image, forKey: key as NSString, cost: cost)
        }
        return result
    }

    /// ログアウトした利用者の画像を、復号済みのものも保存したものも残さない。
    /// 進行中の取得は待ち手へ結果だけを返し、以後の要求には相乗りもキャッシュもさせない。
    func clearAll() async {
        clearGeneration += 1
        cache.removeAllObjects()
        inFlight = [:]
        await clearStore()
    }
}
