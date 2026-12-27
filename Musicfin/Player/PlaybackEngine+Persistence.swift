import Foundation

/// キューと再生位置の保存・復元と、ダウンロード済みファイルの削除への備え。
extension PlaybackEngine {
    /// 保存と復元の進み具合。
    struct PersistenceState {
        /// 同じ操作の中で続けて頼まれた保存を、最後の 1 回にまとめるための世代番号。
        var generation: UInt64 = 0
        var lastPersistedAt: ContinuousClock.Instant?
        /// 直前の書き込み。後の保存や消去が追い越さないよう、必ずこれを待ってから始める。
        var writeTask: Task<Void, Never>?
        var restoreTask: Task<Void, Never>?
    }

    /// 再生中に位置を保存する間隔。
    private static let persistInterval: Duration = .seconds(5)
    /// この曲数までは `persistInterval` のままとする。
    private static let persistIntervalTrackCount = 500

    // MARK: - 保存

    /// 今の状態を保存する。空のキューでは何もしない。接続先の変更でも空になるので、控えを消すかは呼び出し元が決める。
    func persistStateNow() {
        guard let queuePersistence, let snapshot = makeSnapshot() else { return }
        persistence.generation &+= 1
        persistence.lastPersistedAt = now()
        let generation = persistence.generation
        enqueueWrite { [weak self] in
            // 後から同じアカウントの保存が頼まれていれば、古い状態は書かない。
            if let self, persistence.generation != generation, account == snapshot.account { return }
            await queuePersistence.save(snapshot)
        }
    }

    /// 時刻の通知は秒に何度も届くので、間隔を空けて保存する。
    func noteTimeProgressForPersistence() {
        guard queuePersistence != nil else { return }
        // 保存はキュー全体の書き直しなので、曲数が多いほど間隔を延ばして書き込み量を抑える。
        // 一時停止や曲送りでは必ず保存するため、延ばして失うのは強制終了の直前の位置だけで済む。
        let scale = max(1, queueEntries.count / Self.persistIntervalTrackCount)
        if let last = persistence.lastPersistedAt, last.duration(to: now()) < Self.persistInterval * scale { return }
        persistStateNow()
    }

    /// 控えを消す。`account` を省くと、今のアカウントのものを消す。
    func clearPersistedState(for account: PlaybackAccount?) {
        guard let queuePersistence, let account = account ?? self.account else { return }
        // まだ始まっていない保存を無効にする。
        persistence.generation &+= 1
        enqueueWrite { await queuePersistence.clear(for: account) }
    }

    private func enqueueWrite(_ write: @escaping @MainActor () async -> Void) {
        persistence.writeTask = Task { [previous = persistence.writeTask] in
            await previous?.value
            await write()
        }
    }

    private func makeSnapshot() -> PlaybackQueueSnapshot? {
        guard let account, !queueEntries.isEmpty else { return nil }
        // 最後まで聴き終えた曲を終わりの位置で復元すると、再生を押しても鳴らずに終わる。
        let position = actualState == .ended || !currentTime.isFinite ? 0 : currentTime
        return PlaybackQueueSnapshot(
            schemaVersion: PlaybackQueueSnapshot.currentSchemaVersion, account: account, entries: queueEntries,
            unshuffledEntries: unshuffledEntries, currentIndex: currentIndex, currentTime: position,
            isShuffled: isShuffled, repeatMode: repeatMode, savedAt: Date())
    }

    // MARK: - 復元

    /// 前回のキューを一時停止の状態で戻す。読み込む間に別の再生が始まったら、そちらを優先する。
    func restorePersistedState() {
        guard let queuePersistence, let account, queueEntries.isEmpty else { return }
        let generation = queueGeneration
        persistence.restoreTask = Task { [weak self, write = persistence.writeTask] in
            // 失効からの再ログインでは、直前の保存がまだ終わっていないことがある。
            await write?.value
            guard let snapshot = await queuePersistence.load(for: account) else { return }
            guard let self, self.account == account, queueGeneration == generation, queueEntries.isEmpty
            else { return }
            apply(snapshot)
        }
    }

    /// 起動しただけで音や通信を始めないよう、曲は装填しない。再生を押したときに `pendingStartPosition` から読み込む。
    private func apply(_ snapshot: PlaybackQueueSnapshot) {
        guard snapshot.entries.indices.contains(snapshot.currentIndex) else { return }
        queueEntries = snapshot.entries
        unshuffledEntries = snapshot.unshuffledEntries
        // 位置より先にキューを公開すると、途中の状態が保存や画面に出てしまう。
        setCurrentTime(snapshot.currentTime)
        pendingStartPosition = snapshot.currentTime > 0 ? snapshot.currentTime : nil
        setRepeatMode(snapshot.repeatMode)
        syncQueueProjection(currentIndex: snapshot.currentIndex, isShuffled: snapshot.isShuffled)
        wantsToPlay = false
        actualState = .paused
        syncPublishedState()
        updateNowPlaying()
    }

    // MARK: - ダウンロードの削除

    /// 再生器がファイルを開いたまま消されないよう、削除の直前に呼んで手放す。
    ///
    /// 呼ぶ時点で曲は台帳から外れているので、読み込み直すとサーバーのストリームになる。
    func prepareForLocalFileDeletion(trackIDs: Set<String>) {
        // 再生器が先へ進んでいると、今の曲と先読みを取り違える。
        settleAdvancedLookahead()
        // 保存し直した曲は別のファイルなので、もう一度端末から鳴らしてみる。
        unplayableLocalTrackIDs.subtract(trackIDs)

        if actualState == .loading, let currentItem, trackIDs.contains(currentItem.id) {
            // 解決中の結果は、これから消えるファイルを指しているかもしれない。
            loadCurrentTrack(shouldPlay: wantsToPlay, initialPosition: pendingStartPosition ?? 0)
        } else if activeIsLocalFile, let activeTrackID, trackIDs.contains(activeTrackID) {
            releaseActiveLocalFile()
        } else if usesLookaheadFile(in: trackIDs) {
            rebuildLookahead()
        }
    }

    private func releaseActiveLocalFile() {
        let resumePosition = currentTime
        let wasPlaying = wantsToPlay
        finishCurrentTrackSession(at: resumePosition)
        wantsToPlay = false
        unloadPaused(at: resumePosition)
        // 圏外で読み込み直しても失敗の表示になるだけなので、一時停止で止めておく。
        guard wasPlaying, networkRecovery.isConnected else { return }
        loadCurrentTrack(shouldPlay: true, initialPosition: resumePosition)
    }

    private func usesLookaheadFile(in trackIDs: Set<String>) -> Bool {
        if let lookahead { return lookahead.isLocalFile && trackIDs.contains(lookahead.trackID) }
        // まだ積まれていない先読みも、消えるファイルの場所を受け取っている途中かもしれない。
        guard lookaheadTask != nil, let next = nextQueueIndex(after: currentIndex) else { return false }
        return trackIDs.contains(queueEntries[next].item.id)
    }
}
