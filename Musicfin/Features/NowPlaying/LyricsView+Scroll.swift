import SwiftUI

extension LyricsView {
    func setControlsHidden(_ hidden: Bool) {
        guard controlsHidden != hidden else { return }
        controlsHidden = hidden
        onControlsVisibilityChange(hidden)
    }

    /// 時間だけで画面外の現在行へ戻さず、読む場所に現在行が入った事実から追従を取り直す。
    func reacquireFollowIfVisible(proxy: ScrollViewProxy) {
        let active = LyricsActiveLine.index(in: lines, at: player.currentTime)
        guard hasAligned, !isFollowing,
            LyricsFollowPolicy.canReacquire(
                activeIndex: active, visibleIndices: visibleLineIndices, introID: Self.introID, isSynced: isSynced,
                isUserScrolling: scrollPhase != .idle || controlsScroll.isDragging)
        else { return }
        isFollowing = true
        scroll(to: active ?? Self.introID, proxy: proxy)
    }

    /// 位置合わせは**すべてここを通す**（仕様 5.1 章 第 4 版）。初回の位置合わせ・現在行の追従・
    /// 可視行での追従復帰・行タップ後の合わせは、どれも利用者が送ったのではない移動なので、
    /// 「プログラムが動かしている間は判定しない」を各呼び出し元ではなくこの 1 か所で立てる。
    func scroll(to index: Int, proxy: ScrollViewProxy, roll: Bool = false) {
        if roll {
            let now = Date.now.timeIntervalSinceReferenceDate
            if scrollLag != nil {
                scrollLag?.advance(to: index, at: now)
            } else {
                scrollLag = LyricsRollMotion(anchorIndex: index, offset: Double(currentScrollOffset), time: now)
            }
            // phase が変わらない短い送りでも待ちを残さない。通常は idle の後、最後の行が追いついたら解く。
            finishRoll(after: .seconds(1))
        } else {
            cancelRoll()
        }
        programmaticScroll?.cancel()
        programmaticScroll = Task {
            try? await Task.sleep(for: Self.programmaticScrollGrace)
            guard !Task.isCancelled else { return }
            programmaticScroll = nil
        }
        // 動き方は比較設定から採る（仕様 5.2 章）。**「視差効果を減らす」設定が優先**で、
        // そのときは設定の値にかかわらず補間しない。操作帯の出し入れと本文の伸縮は
        // 状態切り替えと揃える別の動きなので、この設定の対象にしない。
        withAnimation(reduceMotion ? nil : scrollAnimation.animation) {
            if index == Self.introID {
                // 前奏行の手前にある上余白も含めて元の位置へ戻すため、行IDではなく端へ合わせる。
                introPosition.scrollTo(edge: .top)
            } else {
                introPosition.isPositionedByUser = true
                proxy.scrollTo(index, anchor: Self.activeLineAnchor)
            }
        }
    }

    func finishRoll(after delay: Duration) {
        guard scrollLag != nil else { return }
        rollCompletion?.cancel()
        rollCompletion = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            scrollLag = nil
            rollCompletion = nil
        }
    }

    func cancelRoll() {
        rollCompletion?.cancel()
        rollCompletion = nil
        scrollLag = nil
    }
}
