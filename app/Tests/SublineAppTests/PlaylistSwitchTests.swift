import Foundation
import Testing
@testable import Subline
import SublineCore

/// A playlist moves on to the next video in the same tab while work for the previous one is still
/// outstanding: its loading timeout, its pending auto-caption attempt, its caption responses.
/// None of it may land on the new video's state.
@Suite(.serialized) @MainActor
struct PlaylistSwitch {
    /// v1 asked for "en" and nothing came; v2 is loaded paused and asks for nothing.
    /// v2 must not inherit v1's "loading" (it has tracks and nothing requested: `.available`).
    @Test func previousVideosLoadingDoesNotCarryOver() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.play(["en"])
        #expect(h.picks == ["1:en"])
        #expect(h.model.captionsLoading)
        h.advance(1)
        h.track("v2"); h.clock("v2", paused: true); h.tracks(["en"], "v2")
        #expect(h.picks == ["1:en"]) // paused: nothing asked for v2
        #expect(!h.model.captionsLoading)
        #expect(h.model.textStatus == .available)
    }

    /// v1's caption response and second line arrive after the switch: not shown on v2, and v2's
    /// own request still goes out and still waits for its own text.
    @Test func lateCaptionsForThePreviousVideoAreIgnored() {
        let h = Harness(prefs: ["captionTrack": "en", "captionTrack2": "ja"]); defer { h.tearDown() }
        h.play(["en", "ja"])
        h.advance(1)
        h.play(["en", "ja"], "v2")
        #expect(h.picks == ["1:en", "1:en"])
        h.cues("en", "v1"); h.cues("ja", slot: 2, "v1")
        #expect(h.model.cues.isEmpty)
        #expect(h.model.captionTrackID == nil)
        #expect(h.model.secondaryCues.isEmpty)
        #expect(h.model.captionsLoading) // still waiting for v2's own "en"
        #expect(h.picks == ["1:en", "1:en"]) // no second line asked on the strength of v1's text
        h.cues("en", "v2")
        #expect(h.model.captionTrackID == "en")
        #expect(!h.model.captionsLoading)
        #expect(h.picks == ["1:en", "1:en", "2:ja"])
    }

    /// v1's first auto-caption attempt is still pending at the switch: it must not connect for v2,
    /// and v2 gets its own attempt 2 s after it starts playing.
    @Test func pendingAutoAttemptForThePreviousVideoNeitherFiresNorBlocks() {
        let h = Harness(); defer { h.tearDown() }
        h.track(); h.clock()        // v1: attempt due at +2 s
        h.advance(1)
        h.track("v2"); h.clock("v2") // v2 starts at +1 s: its attempt is due at +3 s
        h.advance(1)
        #expect(h.connects == 0)
        h.advance(1)
        #expect(h.connects == 1)
    }
}
