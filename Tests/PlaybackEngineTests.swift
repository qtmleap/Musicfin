import Foundation

/// 再生器・通信・オーディオセッションを偽物に置き換え、エンジンの状態遷移と報告の順序を検証する。
@main
struct PlaybackEngineTests {
    static func main() async {
        await repeatsSingleTrack()
        await resumesAfterQueueEnd()
        await advancesRegardlessOfEventOrder()
        await fallsBackWithoutLookahead()
        await stopsOnActiveItemFailure()
        await ignoresLookaheadFailure()
        await keepsIntentAcrossPlayerStates()
        await handlesOperationsWhileLoading()
        await ignoresStaleTimeUpdates()
        await protectsLookaheadWhileEditing()
        await reportsStopBeforeStart()
        await handlesInterruptions()
        await restoresDuplicatedTracks()
        await releasesFinishedItems()
        await stopsWhenSignedOut()
        await continuesQueueFromRow()
        await recoversInterruptedRewind()
        await recoversInterruptedInitialSeek()
        await reconcilesInterruptedScrub()
        await recognizesLateFailures()
        await forgetsDepartedItems()
        await losesOutputWhileLoading()
        await keepsPlayingForSameAccount()
        await stopsForDifferentAccount()
        await selectsQualityByNetworkPath()
        await forwardsRemoteCommands()
        await updatesNowPlayingSinkAccurately()
        await leavesSteadyProgressToTheSystem()
        await correctsElapsedAfterDiscontinuities()
        await wrapsPreviousTrackWhenRepeatAll()
        await editsQueue()
        await activatesSessionBeforePlaying()
        print("PlaybackEngine: transitions, failures, loading, seeking, queue edits, interruptions and reports passed")
        print("PlaybackEngine: stream quality, remote commands and now playing updates passed")
        print("PlaybackEngine: queue removal, reordering, shuffled order and duplicated entries passed")
    }

    static func tracks(_ ids: [String]) -> [MediaItem] {
        ids.map { MediaItem(id: $0, runTimeTicks: TimeInterval(100).ticks) }
    }

    static func expect(
        _ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line
    ) {
        guard condition() else {
            FileHandle.standardError.write(Data("PlaybackEngine failed (line \(line)): \(message)\n".utf8))
            exit(1)
        }
    }
}
