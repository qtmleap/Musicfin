/// `ArtworkView` が持つ表示状態。応答を受け入れる条件と画像を残す条件を、画面を組み立てずに検証できるようにする。
nonisolated struct ArtworkViewState<Image: Equatable>: Equatable {
    private(set) var image: Image?
    private(set) var imageSource: String?
    /// 時間を置けば直る失敗のときだけ立てる。
    private(set) var didFail = false
    private(set) var retryGeneration = 0

    /// 取得を始める前に呼ぶ。解像度だけが変わったときは、差し替えが届くまで今の絵を残す。
    mutating func begin(_ request: ArtworkRequest?) {
        if imageSource != request?.sourceKey {
            image = nil
            imageSource = request?.sourceKey
        }
        didFail = false
    }

    /// 取り消された取得や、待つ間に要求が変わった応答は捨てる。
    mutating func receive(
        _ result: Result<Image, ArtworkFailure>,
        for requested: ArtworkRequest,
        current: ArtworkRequest?,
        isCancelled: Bool
    ) {
        guard !isCancelled, current == requested else { return }
        switch result {
        case .success(let loaded): image = loaded
        case .failure(let failure): didFail = failure.isRetryable
        }
    }

    /// 前面へ戻ったときに呼ぶ。失敗していた場合だけ取得の鍵を進める。
    mutating func retryIfNeeded() {
        if didFail { retryGeneration += 1 }
    }
}
