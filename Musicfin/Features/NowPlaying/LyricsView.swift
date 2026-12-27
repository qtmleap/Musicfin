import SwiftUI

/// 読む位置を安定させるため、強調は文字の濃淡に留め、行の大きさを変えない。
struct LyricsView: View {
    let track: MediaItem
    /// 上部の切り替えが終わっているか（仕様 5.1 章）。false の間は初回の位置合わせを保留する。
    var isSettled = true
    /// バーの操作中とシークの着地待ちは、再生による自然な行送りと区別する。
    var isSeeking = false
    /// 操作帯の退避後に本文が下へ伸びた量。初期位置の上余白は伸びる前の高さから決め、
    /// 本文が場所を受け取っても上部と読む位置を動かさない。
    var bottomExtension: CGFloat = 0
    /// 操作帯を隠すかどうかの変化だけを外へ知らせる（仕様 5.1 章 第 4 版）。
    /// 帯を実際に動かすのは `NowPlayingView` 側で、ここは「読み進めたか / 戻ったか」の判定だけを持つ。
    var onControlsVisibilityChange: (Bool) -> Void = { _ in }

    @Environment(AuthStore.self) private var auth
    @Environment(DownloadStore.self) private var downloads: DownloadStore?
    @Environment(PlaybackEngine.self) var player
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    /// ぼかしは読みやすさを落とす飾りなので、「透明度を下げる」設定では外す（仕様 5.2 章）。
    /// この設定を見るのはアプリ内でここだけだが、ぼかしを入れたのもここだけなので方針は揃っている。
    @Environment(\.accessibilityReduceTransparency) var reduceTransparency
    /// 行送りの動き方の比較設定（仕様 5.2 章）。決まったら 1 つだけ残して畳む。
    @AppStorage(LyricsScrollAnimation.storageKey) var scrollAnimation = LyricsScrollAnimation.easeInOut
    /// 比較用の暫定値（仕様 5.2 章）。**Apple 実機の実測値ではない。**
    /// 固定値や `.custom` にせず `@ScaledMetric` に持たせるのは、Dynamic Type へ追従させるため。
    @ScaledMetric(relativeTo: .title) var lyricSize = 32.0
    @ScaledMetric(relativeTo: .title) var lyricSpacing = 12.0
    /// 現在行以外に掛けるぼかし（仕様 5.2 章）。**`docs/org/movie.mov` から測った値**で、
    /// 文字と一緒に伸びるよう `lyricSize` と同じ尺に載せる。測り方は仕様 5.2 章に書いた。
    @ScaledMetric(relativeTo: .title) var lyricBlur = 1.7
    @State var lines: [LyricLine] = []
    @State private var isLoading = true
    @State var isFollowing = true
    /// 初回の位置合わせを済ませたか。曲を読み直すまで一度だけ行う。
    @State var hasAligned = false
    @State private var errorMessage: String?
    /// プログラムが動かしているスクロールの猶予。走っている間は操作帯の判定を丸ごと止める。
    @State var programmaticScroll: Task<Void, Never>?
    @State var scrollLag: LyricsRollMotion?
    @State var rollCompletion: Task<Void, Never>?
    @State var currentScrollOffset: CGFloat = 0
    @State var directAlignmentUntil: TimeInterval = 0
    @State var introPosition = ScrollPosition()
    @State var controlsScroll = LyricsControlsScroll()
    @GestureState private var isDraggingGesture = false
    @State var scrollPhase = ScrollPhase.idle
    @State var visibleLineIndices: Set<Int> = []
    /// いま操作帯を隠しているか。外へ渡すのはこの値が変わったときだけにする。
    @State var controlsHidden = false
    /// 指の送りと、それに続く惰性を判定しているか。通常の長い歌詞では惰性も送りとして数える。
    @State private var isJudgingScroll = false
    /// 指が画面上で実際に送っている間だけの印。通常の geometry は惰性も届くため分けて持つ。
    @State private var isInteractingScroll = false
    @State private var hasScrollableRange = true

    /// プログラムのスクロールを判定から外しておく時間（仕様 5.1 章 第 4 版）。
    /// 位置合わせのアニメーション 0.3 秒に余裕を足しただけの値で、**Apple 実機の実測値ではない**。
    /// `.animating` が `.idle` へ落ちた時点で解く手もあるが、「視差効果を減らす」設定では
    /// `withAnimation(nil)` になって `.animating` を経由しないので、段階ではなく時間で区切る。
    static let programmaticScrollGrace = Duration.milliseconds(450)

    /// 先頭と見なす幅。ぴったり 0 を要求すると、弾みで 1 pt 残っただけで戻らなくなる。
    private static let topSlack: CGFloat = 1

    /// 現在行を本文の上端寄りに置く（仕様 5.2 章）。`.top` ちょうどだと現在行が縁に貼り付いて窮屈で、
    /// 直前に歌った行も見えなくなる。1 行ぶんだけ上を覗かせる位置として 0.15 を採る。
    static let activeLineTopRatio: CGFloat = 0.15
    static let activeLineAnchor = UnitPoint(x: 0, y: activeLineTopRatio)
    static let introID = -1

    var isSynced: Bool { lines.contains { $0.startSeconds != nil } }

    /// 再生位置と現在行は **`body` の評価時にここで一度だけ読む**（仕様 5.2 章）。
    /// 各行のクロージャの中で `player.currentTime` を読むと、行の再評価が `body` の観測から外れて
    /// 更新の届き方が構成に左右される。強調・選択状態・追従へは、必ずこの同じ値を配る。
    var body: some View {
        let position = player.currentTime
        let active = LyricsActiveLine.index(in: lines, at: position)
        return Group {
            // 初回の全行配置を上部の縮小と重ねず、配置済みの本文は操作中もそのまま保つ。
            if isLoading || (!isSettled && !hasAligned && !lines.isEmpty) {
                ProgressView("歌詞を読み込み中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                ScrollView {
                    LoadErrorView(message: errorMessage) { await load() }
                }
            } else if lines.isEmpty {
                ScrollView {
                    VStack(spacing: 8) {
                        Text("歌詞がありません").font(.headline)
                        Text("この曲には歌詞が登録されていません。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
            } else {
                lyricsList(activeIndex: active, position: position)
            }
        }
        .task(id: track.id) { await load() }
    }

    private func lyricsList(activeIndex active: Int?, position: TimeInterval) -> some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    TimelineView(
                        .animation(
                            minimumInterval: 1.0 / 60, paused: scrollLag == nil || reduceMotion || AppMotion.isReduced)
                    ) {
                        context in
                        lyricsContent(
                            active: active, viewportHeight: viewport.size.height,
                            at: context.date.timeIntervalSinceReferenceDate)
                    }
                }
                .scrollPosition($introPosition)
                .scrollIndicators(.hidden)
                // 器の伸縮による補正は、その更新とは別の geometry 通知でも届く。指の間は
                // 長さに関係なく translation だけを数え、ScrollView 自身の位置補正から独立させる。
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isDraggingGesture) { _, dragging, _ in dragging = true }
                        .onChanged { value in
                            if !controlsScroll.isDragging {
                                cancelRoll()
                                introPosition.isPositionedByUser = true
                                programmaticScroll?.cancel()
                                programmaticScroll = nil
                            }
                            isFollowing = false
                            if let hidden = controlsScroll.drag(
                                to: Double(value.translation.height),
                                isAtTop: hasScrollableRange && currentScrollOffset <= Self.topSlack)
                            {
                                setControlsHidden(hidden)
                            }
                        }
                        .onEnded { _ in
                            controlsScroll.endDragging()
                            if scrollPhase == .idle {
                                controlsScroll.stop()
                                reacquireFollowIfVisible(proxy: proxy)
                            }
                        }
                )
                .onChange(of: isDraggingGesture) { _, dragging in
                    // システムによる取消では onEnded が来ない。成功時は既に所有を放しているので、
                    // 取消だけを片付ければ通常の指離しから続く慣性の積算は残せる。
                    guard !dragging, controlsScroll.isDragging else { return }
                    controlsScroll.stop()
                    reacquireFollowIfVisible(proxy: proxy)
                }
                .onScrollPhaseChange { _, phase in
                    scrollPhase = phase
                    // 自動追従のアニメーションでは止めず、ユーザーが触れた時点で読む位置を尊重する。
                    if phase == .tracking || phase == .interacting {
                        cancelRoll()
                        introPosition.isPositionedByUser = true
                        isFollowing = false
                        // 指が触れた以上、プログラムが動かしていたスクロールはそこで終わり。猶予を残したままだと
                        // 利用者が送っているぶんまで判定から外れる（仕様 5.1 章 第 4 版）。
                        programmaticScroll?.cancel()
                        programmaticScroll = nil
                    }
                    // 操作帯の判定は「指が送っている `.interacting`」と、**それに続く惰性**だけで行う。
                    // 指が乗っただけの `.tracking`、プログラムの `.animating`、静止した `.idle` は数えない。
                    // 惰性を直前の送りの続きとしてだけ認めるので、`isJudgingScroll` を条件に噛ませる。
                    isInteractingScroll = phase == .interacting
                    let judging = isInteractingScroll || (phase == .decelerating && isJudgingScroll)
                    if judging != isJudgingScroll {
                        isJudgingScroll = judging
                    }
                    // 慣性が止まるまで読む位置を奪わず、現在行が実際に見えているときだけ追従を取り直す。
                    if phase == .idle {
                        if !controlsScroll.isDragging { controlsScroll.stop() }
                        finishRoll(after: .milliseconds(170))
                        reacquireFollowIfVisible(proxy: proxy)
                    }
                }
                // 位置は段階ではなくここで読む。`.interacting` の間は phase が変わらないので、
                // 段階の変化だけを見ていると送った量が分からない（仕様 5.1 章 第 4 版）。
                // **位置と器の大きさは 1 つの観測にまとめる。**別々の `onScrollGeometryChange` に
                // 分けていたときは、同じ更新で両方が変わってもどちらの処理が先に走るか決まらず、
                // 器が伸びたせいの位置の変化を先に「送った量」として数えてしまう隙があった。
                .onScrollGeometryChange(for: LyricsScrollProbe.self) { geometry in
                    // `contentInsets.top` を足して**内容の先頭を 0** に揃える。そうしないと先頭でも 0 にならず、
                    // 「先頭まで戻したら操作帯を出す」が成立しない。
                    LyricsScrollProbe(
                        offset: geometry.contentOffset.y + geometry.contentInsets.top,
                        containerSize: geometry.containerSize,
                        contentHeight: geometry.contentSize.height,
                        verticalInsets: geometry.contentInsets.top + geometry.contentInsets.bottom
                    )
                } action: { old, new in
                    currentScrollOffset = new.offset
                    scrollLag?.record(offset: Double(new.offset), time: Date.now.timeIntervalSinceReferenceDate)
                    if old.containerSize != new.containerSize {
                        cancelRoll()
                    }
                    // 器の大きさが変わった回は数えない。文字の拡大や画面の向きに加え、
                    // **操作帯の退避でこの本文自身が伸び縮みする**ときもここへ来る。
                    // その回の差分は送った量ではないので、基準だけ置き直す。器は補間中に毎フレーム
                    // 変わるため、時間の猶予を立て直すと反対向きの指操作まで捨て続けてしまう。
                    // **末尾で境界そのものが動いた回も同じ**（仕様 5.1 章 第 5 版）。文字サイズなどの更新で、
                    // 器はそのままでも境界だけが下がることがあり、
                    // 末尾で引き伸ばされている最中なら指が止まっていても挟んだ位置が一緒に下がる。
                    // それを「上へ送った」と読むと操作帯が勝手に戻るので、ここで基準を置き直す。
                    let boundaryMoved = LyricsScrollProbe.boundaryMoved(from: old, to: new)
                    let containerChanged = old.containerSize != new.containerSize
                    hasScrollableRange = new.maximumOffset > 0
                    let canJudgeInertia = isJudgingScroll && !isInteractingScroll && programmaticScroll == nil
                    if let hidden = controlsScroll.observeOffset(
                        Double(new.judgedOffset), isDecelerating: canJudgeInertia,
                        layoutChanged: boundaryMoved || containerChanged,
                        allowTopShortcut: hasScrollableRange && new.judgedOffset <= Self.topSlack)
                    {
                        setControlsHidden(hidden)
                    }
                }
                // 1% は部分的に見えた行も復帰候補にする Musicfin の暫定値で、Apple の実測値ではない。
                .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.01) { visible in
                    visibleLineIndices = Set(visible)
                    reacquireFollowIfVisible(proxy: proxy)
                }
                // **`isFollowing` が止めるのはスクロールだけ**（仕様 5.2 章）。過去の歌詞を手で読んでいる間も
                // 現在行の算出と強調は続くので、ここの `guard` は `scroll` の手前にしか置かない。
                .onChange(of: position) { previous, current in
                    let previousIndex = LyricsActiveLine.index(in: lines, at: previous)
                    guard hasAligned, isSynced else { return }
                    guard isFollowing else {
                        reacquireFollowIfVisible(proxy: proxy)
                        return
                    }
                    guard previousIndex != active else { return }
                    let roll =
                        !isSeeking && Date.now.timeIntervalSinceReferenceDate >= directAlignmentUntil
                        && LyricsRollMotion.shouldRoll(
                            from: previousIndex, to: active, previousPosition: previous, position: current,
                            isPlaying: player.isPlaying, reduceMotion: reduceMotion || AppMotion.isReduced)
                    scroll(to: active ?? Self.introID, proxy: proxy, roll: roll)
                }
                .onChange(of: isSeeking) { _, seeking in
                    if seeking { cancelRoll() }
                }
                .onChange(of: reduceMotion) { _, reduced in
                    if reduced { cancelRoll() }
                }
                .onChange(of: lyricSize) { _, _ in cancelRoll() }
                // 初回だけは上部の切り替えが終わってから合わせる（仕様 5.1 章）。
                // 遷移中に動かすと、対応付けた画像と本文が別の速さで流れて二重に見える。
                .onChange(of: isSettled, initial: true) { _, settled in
                    guard settled, !hasAligned else { return }
                    hasAligned = true
                    // 遷移中に触れていた場合、先に届いた idle / 可視通知は初回合わせ待ちで保留される。
                    // 曲が停止中でも、この待ちが開いた時点で可視行から追従を取り直せるようにする。
                    guard isFollowing else {
                        reacquireFollowIfVisible(proxy: proxy)
                        return
                    }
                    guard let active else { return }
                    scroll(to: active, proxy: proxy)
                }
                // 画面外へ出た本文の待ちは残さない。曲を跨いだ移動は `load()` 側で断つ。
                .onDisappear {
                    cancelRoll()
                    programmaticScroll?.cancel()
                    programmaticScroll = nil
                }
                .mask { edgeFade(viewportHeight: viewport.size.height) }
                // 歌詞の外側へ重ね、押した指を本文の送りとして数えさせない。
                .overlay(alignment: .bottomTrailing) { returnToCurrentButton(active: active, proxy: proxy) }
            }
        }
    }

    /// 空行だけの応答は「歌詞なし」として扱う。
    private static func meaningful(_ lines: [LyricLine]) -> [LyricLine] {
        lines.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ? lines : []
    }

    private func load() async {
        cancelRoll()
        directAlignmentUntil = 0
        isLoading = true
        isFollowing = true
        hasAligned = false
        // 前の曲の移動を残すと、新しい歌詞を読み込んだ直後に飛ばされる。
        programmaticScroll?.cancel()
        programmaticScroll = nil
        isJudgingScroll = false
        isInteractingScroll = false
        controlsScroll = LyricsControlsScroll()
        scrollPhase = .idle
        visibleLineIndices = []
        hasScrollableRange = true
        // 曲が替わったら操作帯は出した状態から始める。`.id(track.id)` で作り直される側は
        // 自分が隠したことを覚えていないので、`setControlsHidden` を通さず毎回伝える。
        controlsHidden = false
        onControlsVisibilityChange(false)
        errorMessage = nil
        lines = []
        defer { if !Task.isCancelled { isLoading = false } }
        // 保存済みの曲は通信せずに出す。空の配列は「歌詞が無いと確認済み」、nil は未取得。
        if let downloads, downloads.isDownloaded(trackID: track.id),
            let stored = await downloads.localLyrics(forTrackID: track.id)
        {
            guard !Task.isCancelled else { return }
            lines = Self.meaningful(stored)
            return
        }
        guard let client = auth.client else {
            errorMessage = String(localized: "サーバーに接続してから、もう一度お試しください。")
            return
        }
        do {
            let fetched = try await client.fetchLyrics(itemID: track.id) ?? []
            try Task.checkCancellation()
            lines = Self.meaningful(fetched)
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }
}

#Preview {
    LyricsView(track: MediaItem(id: "preview-track", name: "夜の散歩", type: .audio))
        .environment(AuthStore())
        .environment(PlaybackEngine())
        .frame(height: 320)
        .padding()
}
