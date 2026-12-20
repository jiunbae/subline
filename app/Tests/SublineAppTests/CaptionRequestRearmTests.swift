import Foundation
import Testing
@testable import Subline
import SublineCore

// subline-revisit-1220/rearm. Main-text caption requests when a video re-enters the same tab.
// RearmFixed: expected red on the unmodified 4fb9b846 PlayerModel, green with rearm.patch.
// RearmKept:  behaviour that must not change (green on both); with CaptionRequestTests and PlaylistSwitch.

private extension Harness {
    /// A video playing in tab `tab` (same connection) with these manual tracks.
    func playInTab(_ ids: [String], _ vid: String, tab: Int) {
        receive(#"{"v":1,"type":"track","tabId":\#(tab),"site":"yt","videoId":"\#(vid)","title":"","artist":"","artwork":[],"isAd":false}"#)
        receive(#"{"v":1,"type":"clock","tabId":\#(tab),"videoId":"\#(vid)","t":5,"rate":1,"paused":false}"#)
        let list = ids.map { #"{"id":"\#($0)","lang":"\#($0)","name":"\#($0)"}"# }.joined(separator: ",")
        receive(#"{"v":1,"type":"captionTracks","tabId":\#(tab),"videoId":"\#(vid)","tracks":[\#(list)]}"#)
    }

    /// The tab closed or reloaded.
    func gone(tab: Int = 1) {
        receive(#"{"v":1,"type":"gone","tabId":\#(tab)}"#)
    }
}

@Suite(.serialized) @MainActor
struct RearmFixed {
    /// v1, v2, v1, v2, v1 in one tab, 12 s apart; the page answers every request. Each visit starts with
    /// no text in the store, so each visit asks once and shows its text (r4b: the 5th visit asked nothing).
    @Test func everyVisitOfAVideoAsksOnce() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        for (i, vid) in ["v1", "v2", "v1", "v2", "v1"].enumerated() {
            if i > 0 { h.advance(12) }
            let before = h.picks.count
            h.play(["en"], vid)
            #expect(h.picks.count == before + 1, "visit \(i + 1) (\(vid)) asks once")
            if h.picks.count > before { h.cues("en", vid) }
            #expect(h.model.captionTrackID == "en", "visit \(i + 1) (\(vid)) shows its text")
        }
        #expect(h.picks == Array(repeating: "1:en", count: 5))
    }

    /// Back to v1 at +4 s, before v1's first request is 10 s old: the tab dropped v1's state, so v1 asks
    /// at once; within this visit the 10 s pacing and the two-try limit still hold.
    @Test func returningWithinTenSecondsAsksAgainThenPacesAsBefore() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.play(["en"])
        h.advance(2); h.play(["en"], "v2")
        h.advance(2); h.play(["en"])
        #expect(h.picks == ["1:en", "1:en", "1:en"])
        #expect(h.model.captionsLoading)
        h.advance(9); h.clock()
        #expect(h.picks.count == 3) // +13: this visit's request is 9 s old
        h.advance(1); h.clock()
        #expect(h.picks.count == 4) // +14: one retry, 10 s after this visit's request
        h.advance(30); h.clock()
        #expect(h.picks.count == 4) // two tries per visit
    }

    /// The tab closes (nothing active) and the same tab shows the same video again 1 s later.
    @Test func sameTabReloadedWithTheSameVideoAsksAgain() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.play(["en"]); h.cues("en")
        h.advance(3); h.gone()
        #expect(!h.model.hasTrack)
        h.advance(1); h.play(["en"])
        #expect(h.picks == ["1:en", "1:en"])
    }

    /// Fast switching: one request per arrival of a video in the tab, nothing more while each is pending.
    @Test func fastSwitchingAsksOncePerArrival() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        for (i, vid) in ["v1", "v2", "v1", "v2", "v1"].enumerated() {
            if i > 0 { h.advance(0.5) }
            h.play(["en"], vid)
        }
        #expect(h.picks.count == 5)
        for _ in 0..<8 { h.advance(1); h.clock() } // up to 10 s after the first arrival, 8 s after the last
        #expect(h.picks.count == 5)
    }
}

@Suite(.serialized) @MainActor
struct RearmKept {
    /// Pause and play again in the same visit: no new request before 10 s.
    @Test func pauseAndResumeKeepTheRequest() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.play(["en"])
        h.advance(2); h.clock(paused: true)
        h.advance(1); h.clock()
        h.advance(6); h.clock() // +9
        #expect(h.picks == ["1:en"])
    }

    /// The page repeats the track message for the video it is already on (metadata, ad end): same visit.
    @Test func repeatedTrackMessageForTheSameVideoKeepsTheRequest() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.play(["en"])
        h.advance(3); h.track(); h.clock(); h.tracks(["en"])
        h.advance(5); h.clock() // +8
        #expect(h.picks == ["1:en"])
    }

    /// Another tab starts the same video while tab 1's request is pending: unchanged (no request to tab 2
    /// before 10 s). Sharing state across tabs with the same video is a separate issue, not changed here.
    @Test func anotherTabWithTheSameVideoStillWaits() throws {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.play(["en"])
        h.advance(1); h.playInTab(["en"], "v1", tab: 2)
        try #require(h.model.store.activeKey == TabKey(conn: h.conn, tab: 2))
        h.advance(5); h.playInTab(["en"], "v1", tab: 2) // repeated: still the same visit of tab 2
        #expect(h.picks == ["1:en"])
    }

    /// The user's own pick in a visit is not re-sent or overridden by later refreshes.
    @Test func userPickInAVisitIsNotResent() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.play(["en", "ko"]); h.cues("en")
        h.model.selectCaptions("ko"); h.cues("ko")
        h.advance(15); h.clock()
        #expect(h.picks == ["1:en", "1:ko"])
        #expect(h.model.captionTrackID == "ko")
    }
}
