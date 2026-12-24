import Foundation
import Testing
@testable import Subline

/// Replay Line: the current line again, the line before within its first second, the last line in a gap.
@Suite(.serialized) @MainActor
struct ReplayLine {
    /// Lines at 0-4, 4-8 and 10-14 s (a gap at 8-10).
    private func harness(at t: Double, paused: Bool = false, synced: Bool = true, ad: Bool = false) -> Harness {
        let h = Harness()
        h.track(ad: ad)
        h.receive(#"{"v":1,"type":"cues","tabId":1,"videoId":"v1","source":"yt-captions","lang":"en","kind":"manual","synced":\#(synced),"trackId":"en","cues":[{"s":0,"e":4,"text":"a"},{"s":4,"e":8,"text":"b"},{"s":10,"e":14,"text":"c"}]}"#)
        clock(h, t, paused: paused)
        return h
    }
    private func clock(_ h: Harness, _ t: Double, paused: Bool = false) {
        h.receive(#"{"v":1,"type":"clock","tabId":1,"videoId":"v1","t":\#(t),"rate":1,"paused":\#(paused)}"#)
    }
    /// Player commands sent, seeks rounded to 0.1 s.
    private func commands(_ h: Harness) -> [String] {
        h.sent.compactMap {
            guard case let .cmd(_, action, t) = $0 else { return nil }
            return t.map { action + String(format: ":%.1f", $0) } ?? action
        }
    }

    @Test func currentLineFromItsStart() {
        let h = harness(at: 6); defer { h.tearDown() }
        h.model.replayLine()
        #expect(commands(h) == ["seek:4.0"])
    }

    @Test func pressingAgainStepsBack() {
        let h = harness(at: 12); defer { h.tearDown() }
        h.model.replayLine(); clock(h, 10.01); h.advance(0.5)
        h.model.replayLine(); clock(h, 4.01); h.advance(0.5)
        h.model.replayLine(); clock(h, 0.01); h.advance(0.5)
        h.model.replayLine() // nothing before the first line
        #expect(commands(h) == ["seek:10.0", "seek:4.0", "seek:0.0", "seek:0.0"])
    }

    @Test func gapReplaysTheLastLine() {
        let h = harness(at: 9); defer { h.tearDown() }
        h.model.replayLine()
        #expect(commands(h) == ["seek:4.0"])
    }

    @Test func followsTheSyncOffset() {
        let h = harness(at: 6); defer { h.tearDown() }
        h.model.captionOffset = 3 // text is 3 s late: line a is showing at 6
        h.model.replayLine()
        #expect(commands(h) == ["seek:3.0"])
    }

    @Test func pausedStartsPlaying() {
        let h = harness(at: 6, paused: true); defer { h.tearDown() }
        h.model.replayLine()
        #expect(commands(h) == ["seek:4.0", "play"])
    }

    @Test func nothingWithoutTimesOrDuringAnAd() {
        for h in [harness(at: 6, synced: false), harness(at: 6, ad: true)] {
            #expect(!h.model.canReplayLine)
            h.model.replayLine()
            #expect(commands(h).isEmpty)
            h.tearDown()
        }
    }
}
