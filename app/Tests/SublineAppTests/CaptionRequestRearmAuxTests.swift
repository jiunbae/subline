import Foundation
import Testing
@testable import Subline
import SublineCore

// subline-revisit-1220/rearm-run auxiliary reproductions (synthetic page messages only; no extension).
// Same file in the red (4fb9b846 PlayerModel) and proposed (rearm) copies.

private extension Harness {
    /// Page messages carrying a sequence number (the store drops a seq not above the tab's last one).
    func trackSeq(_ vid: String, seq: Int) {
        receive(#"{"v":1,"seq":\#(seq),"type":"track","tabId":1,"site":"yt","videoId":"\#(vid)","title":"","artist":"","artwork":[],"isAd":false}"#)
    }
    func clockSeq(_ vid: String, seq: Int) {
        receive(#"{"v":1,"seq":\#(seq),"type":"clock","tabId":1,"videoId":"\#(vid)","t":5,"rate":1,"paused":false}"#)
    }
    func tracksSeq(_ vid: String, seq: Int) {
        receive(#"{"v":1,"seq":\#(seq),"type":"captionTracks","tabId":1,"videoId":"\#(vid)","tracks":[{"id":"en","lang":"en","name":"en"}]}"#)
    }
    func cuesSeq(_ vid: String, seq: Int) {
        receive(#"{"v":1,"seq":\#(seq),"type":"cues","tabId":1,"videoId":"\#(vid)","source":"yt-captions","lang":"en","kind":"manual","synced":true,"trackId":"en","cues":[{"s":0,"e":10,"text":"line en"}]}"#)
    }
}

@Suite(.serialized) @MainActor
struct RearmAux {
    /// The page's caption cache is gone (a visit more than 300 s later): v1, v2, v1, v2, v1 in one tab,
    /// 301 s apart, the page answering each request. v1's three visits each ask once and show text.
    @Test func sameTabReturnAfterThreeHundredSecondsThreeTimes() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        var v1Asks = 0
        for (i, vid) in ["v1", "v2", "v1", "v2", "v1"].enumerated() {
            if i > 0 { h.advance(301) }
            let before = h.picks.count
            h.play(["en"], vid)
            let asked = h.picks.count - before
            if vid == "v1" { v1Asks += asked }
            #expect(asked == 1, "visit \(i + 1) (\(vid)) asks once")
            if asked > 0 { h.cues("en", vid) }
            #expect(h.model.captionTrackID == "en", "visit \(i + 1) (\(vid)) shows its text")
        }
        #expect(v1Asks == 3)
    }

    /// A track message that arrives out of order (seq below the tab's last) is dropped by the store and
    /// resets nothing: no request, the tab stays on v2 with its own pending request.
    @Test func outOfOrderTrackMessageResetsNothing() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.trackSeq("v1", seq: 1); h.clockSeq("v1", seq: 2); h.tracksSeq("v1", seq: 3); h.cuesSeq("v1", seq: 4)
        #expect(h.picks == ["1:en"])
        h.advance(2)
        h.trackSeq("v2", seq: 10); h.clockSeq("v2", seq: 11); h.tracksSeq("v2", seq: 12)
        #expect(h.picks == ["1:en", "1:en"])
        h.advance(1)
        h.trackSeq("v1", seq: 5) // stale: sent before the switch to v2
        h.clockSeq("v1", seq: 6); h.tracksSeq("v1", seq: 7) // stale as well
        #expect(h.picks == ["1:en", "1:en"])
        #expect(h.model.store.active?.track?.videoId == "v2")
        #expect(h.model.captionsLoading) // still v2's own request
    }

    /// The page still has the text cached: on return it sends v1's cues before the track list. Nothing
    /// is asked for a track that is already showing.
    @Test func cachedTextOnReturnNeedsNoRequest() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.play(["en"]); h.cues("en")
        h.advance(12); h.play(["en"], "v2"); h.cues("en", "v2")
        h.advance(12)
        h.track("v1"); h.cues("en", "v1"); h.clock("v1"); h.tracks(["en"], "v1")
        #expect(h.model.captionTrackID == "en")
        #expect(!h.model.captionsLoading)
        #expect(h.picks == ["1:en", "1:en"]) // v1 and v2 on their first visits only
        h.advance(30); h.clock("v1")
        #expect(h.picks == ["1:en", "1:en"])
    }
}
