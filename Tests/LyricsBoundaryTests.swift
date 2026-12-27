import CoreGraphics
import Foundation

private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("LyricsBoundaryTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

/// 秒で書けるようにする。`nil` は時刻を持たない行。
private nonisolated func lines(_ starts: [TimeInterval?]) -> [LyricLine] {
    starts.map { LyricLine(start: $0?.ticks, text: "line") }
}

private nonisolated func probe(_ offset: CGFloat, content: CGFloat = 1000, container: CGFloat = 400)
    -> LyricsScrollProbe
{
    LyricsScrollProbe(
        offset: offset, containerSize: CGSize(width: 300, height: container), contentHeight: content,
        verticalInsets: 20)
}

@main
struct LyricsBoundaryTests {
    static func main() {
        findsActiveLine()
        clampsOffset()
        detectsBoundaryMovement()
        print("LyricsBoundary: active line, clamped offset and boundary movement passed")
    }

    private static func findsActiveLine() {
        expect(LyricsActiveLine.index(in: [], at: 10) == nil)
        let ordered = lines([1, 5, 9])
        expect(LyricsActiveLine.index(in: ordered, at: 0.999) == nil)
        expect(LyricsActiveLine.index(in: ordered, at: 1) == 0)
        expect(LyricsActiveLine.index(in: ordered, at: 4.999) == 0)
        expect(LyricsActiveLine.index(in: ordered, at: 5) == 1)
        expect(LyricsActiveLine.index(in: ordered, at: 100) == 2)

        // 並びが時刻順でなくても、再生位置以下で最も遅い開始時刻を採る。
        let shuffled = lines([9, 1, 5])
        expect(LyricsActiveLine.index(in: shuffled, at: 6) == 2)
        expect(LyricsActiveLine.index(in: shuffled, at: 10) == 0)

        expect(LyricsActiveLine.index(in: lines([1, 3, 3]), at: 3) == 2)
        expect(LyricsActiveLine.index(in: lines([nil, 2, nil]), at: 4) == 1)
        expect(LyricsActiveLine.index(in: lines([nil, nil]), at: 4) == nil)
    }

    private static func clampsOffset() {
        expect(probe(0).maximumOffset == 620)
        expect(probe(0, content: 100).maximumOffset == 0)
        expect(probe(-30).judgedOffset == 0)
        expect(probe(300).judgedOffset == 300)
        expect(probe(700).judgedOffset == 620)
        expect(probe(50, content: 100).judgedOffset == 0)
        expect(!probe(619).isAtBottomBoundary)
        expect(probe(620).isAtBottomBoundary && probe(650).isAtBottomBoundary)
    }

    private static func detectsBoundaryMovement() {
        // 末尾に張り付いたまま境界が動く。
        expect(LyricsScrollProbe.boundaryMoved(from: probe(650), to: probe(650, content: 990)))
        // 変化の前後どちらか一方だけが末尾にある場合も拾う。
        expect(LyricsScrollProbe.boundaryMoved(from: probe(620), to: probe(620, content: 1100)))
        expect(LyricsScrollProbe.boundaryMoved(from: probe(550), to: probe(550, content: 900)))
        // 内側を読んでいる間の高さの変化は、送りを捨てる理由にしない。
        expect(!LyricsScrollProbe.boundaryMoved(from: probe(300), to: probe(310, content: 1100)))
        // 境界が変わらなければ、末尾で弾んでいても数え直さない。
        expect(!LyricsScrollProbe.boundaryMoved(from: probe(700), to: probe(640)))
        expect(!LyricsScrollProbe.boundaryMoved(from: probe(100), to: probe(200)))
    }
}
