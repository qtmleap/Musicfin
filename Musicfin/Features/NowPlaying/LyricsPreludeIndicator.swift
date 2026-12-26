import SwiftUI

struct LyricsPreludeIndicator: View {
    let position: TimeInterval
    let lyricStart: TimeInterval
    let isAdvancing: Bool
    let lyricSize: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var sample: LyricsPreludeClock

    init(position: TimeInterval, lyricStart: TimeInterval, isAdvancing: Bool, lyricSize: Double) {
        self.position = position
        self.lyricStart = lyricStart
        self.isAdvancing = isAdvancing
        self.lyricSize = lyricSize
        _sample = State(initialValue: LyricsPreludeClock(position: position, sampledAt: .now))
    }

    var body: some View {
        let scale = lyricSize / 32
        let advancing = isAdvancing && scenePhase == .active
        let reduced = reduceMotion || AppMotion.isReduced
        return TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !advancing || reduced)) { context in
            let time = advancing ? sample.presentationPosition(at: context.date, advancing: true) : position
            let motion = LyricsPreludeMotion.at(position: time, lyricStart: lyricStart, reduceMotion: reduced)
            HStack(spacing: 8.3 * scale) {
                ForEach(0..<3) { index in
                    Circle().frame(width: 15 * scale, height: 15 * scale)
                        .opacity(motion.dotOpacities[index])
                }
            }
            .foregroundStyle(.primary)
            .scaleEffect(CGFloat(motion.scale), anchor: .leading)
            .opacity(motion.opacity)
            // 拡縮が行高や後続の歌詞を動かさないよう、前奏の器は参照と同じ高さに保つ。
            .frame(height: 70 * scale)
            .offset(x: -4 * scale)
        }
        .onChange(of: position, initial: true) { _, value in
            sample = LyricsPreludeClock(position: value, sampledAt: .now)
        }
        .onChange(of: isAdvancing) { _, _ in
            sample = LyricsPreludeClock(position: position, sampledAt: .now)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("前奏")
        .accessibilityIdentifier("lyrics.intro-placeholder")
        .accessibilityAddTraits(.isSelected)
        .allowsHitTesting(false)
    }
}
