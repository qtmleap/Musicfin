import CoreGraphics

/// 4 章の帯の高さ。**アートワークの一辺を先に確保し**、比率はその残りの配り方として使う。
/// 以前は比率で帯を配ってからアートワークを `min(幅, 高さ)` で切っていたが、それだと高い端末ほど
/// 高さ側が先に効いて一辺が幅に届かない。Apple 実機は端末が低くても `画面幅 − 48` ちょうどなので、
/// 幅を基準に取り直す。曲名以下の縦位置を保つ旧規則は、Apple と合わないので意図的に破っている。
nonisolated struct PlayerLayout: Equatable, Sendable {
    let media: CGFloat
    let title: CGFloat
    let seek: CGFloat
    let transport: CGFloat
    let volume: CGFloat
    let bottom: CGFloat

    /// 下部の帯は高さを固定する。中身を上寄せにして、選択円の下に残る余白でこの値が効く（仕様 4 章）。
    static let bottomHeight: CGFloat = 55

    /// シーク以降の 4 帯の合計（仕様 5.1 章 第 4 版）。歌詞で操作帯を画面外へ逃がす距離に使う。
    /// この型は帯の**配分**を決めるものなので、退避の距離を `init` で確定させず、必要な側で足す。
    var controlsHeight: CGFloat { seek + transport + volume + bottom }

    init(height: CGFloat, artworkMedia: CGFloat, titleMinimum: CGFloat, seekMinimum: CGFloat) {
        let reclaimedTop = max(44, height * 0.07)
        var title = max(titleMinimum, height * 0.113)
        // `seek` と `bottom` は比率で伸ばさない（仕様 4 章の差し替え）。音量記号から下部の円までの距離は
        // 2 帯の合計で決まるので、比率で膨らむ帯を残しておくと目標の合計に届かない。
        // 拡大後の実寸のほうが大きいときだけそちらを採るので、文字が欠けることはない。
        let seekFloor = max(seekMinimum, 80)
        var seek = seekFloor
        // 低い画面でも再生ボタンの高さを下回らず、縦方向に欠けないようにする。
        var transport = max(64, height * 0.118)
        var volume = max(44, height * 0.08)
        var bottom = Self.bottomHeight
        // 旧上部領域をそのままメディアへ移す。帯を削ったぶんはここへ戻る。
        let mediaHeight = { (bands: CGFloat) in reclaimedTop + max(96, height - reclaimedTop - bands) }

        // 幅から決まる一辺に足りない分だけを、最小値を上回っている帯から借りる。
        // 借りる順番は余裕の大きい下から上へ。文字と操作の帯を最小値より削ってまで画像を広げはしない。
        var shortfall = artworkMedia - mediaHeight(title + seek + transport + volume + bottom)
        // 各帯は `max(最小値, 比率)` で作ってあるので、持ち出せるのはその差だけ。
        // `title` と `seek` の最小値は文字拡大後の実寸が渡ってくるので、拡大時も文字が欠けない。
        func borrow(from band: inout CGFloat, minimum: CGFloat) {
            let taken = min(max(0, band - minimum), max(0, shortfall))
            band -= taken
            shortfall -= taken
        }
        // 順番は変えない。ただし `bottom` と `seek` は下限が高さそのものなので、実際に貸せるのは
        // `volume` / `title` / `transport` の 3 つだけになる。下部と音量の距離を固定した帰結である。
        borrow(from: &bottom, minimum: Self.bottomHeight)
        borrow(from: &volume, minimum: 44)
        borrow(from: &title, minimum: titleMinimum)
        borrow(from: &transport, minimum: 64)
        borrow(from: &seek, minimum: seekFloor)

        self.title = title
        self.seek = seek
        self.transport = transport
        self.volume = volume
        self.bottom = bottom
        // 借りても届かないときは、従来どおり最後にアートワークのほうが縮む。
        media = mediaHeight(title + seek + transport + volume + bottom)
    }
}
