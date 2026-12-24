import Foundation
import Testing
@testable import Subline
import SublineCore

/// Preferred caption languages (#4): the main track comes from the language list, a manual pick holds
/// only for the current video, and an auto-generated track in a better-ranked language is added as the
/// second line once the preferred main text is in.
@Suite(.serialized) @MainActor
struct PreferredLanguages {
    @Test func listPicksTheMainTrackManualBeforeAuto() {
        let h = Harness(prefs: ["preferredCaptionLanguages": ["ja", "en"]]); defer { h.tearDown() }
        h.play(["en", "ja:asr", "ja"])
        #expect(h.picks == ["1:ja"]) // first language, manual track rather than its auto-generated one
    }

    @Test func manualTrackInALaterLanguageBeatsAnAutoTrackInAnEarlierOne() {
        let h = Harness(prefs: ["preferredCaptionLanguages": ["ja", "en"]]); defer { h.tearDown() }
        h.play(["ja:asr", "en"])
        #expect(h.picks == ["1:en"])
    }

    @Test func listOverridesTheRememberedTrack() {
        let h = Harness(prefs: ["preferredCaptionLanguages": ["ja"], "captionTrack": "en"]); defer { h.tearDown() }
        h.play(["en", "ja"])
        #expect(h.picks == ["1:ja"])
    }

    @Test func manualPickHoldsForThisVideoOnly() {
        let h = Harness(prefs: ["preferredCaptionLanguages": ["ja"]]); defer { h.tearDown() }
        h.play(["ja", "en"]); h.cues("ja")
        h.model.selectCaptions("en")
        #expect(h.picks == ["1:ja", "1:en"])
        #expect(h.defaults.string(forKey: "captionTrack") == nil) // not remembered while a list is set
        h.cues("en")
        h.advance(30); h.clock()
        #expect(h.picks == ["1:ja", "1:en"]) // the list doesn't take the video back
        #expect(h.model.captionTrackID == "en")
        h.play(["ja", "en"], "v2")
        #expect(h.picks == ["1:ja", "1:en", "1:ja"]) // next video: the list again
    }

    @Test func changingTheListDropsTheManualPick() {
        let h = Harness(prefs: ["preferredCaptionLanguages": ["ja"]]); defer { h.tearDown() }
        h.play(["ja", "en", "ko"]); h.cues("ja")
        h.model.selectCaptions("en"); h.cues("en")
        h.model.setPreferredCaptionLanguages(["ko"])
        #expect(h.defaults.stringArray(forKey: "preferredCaptionLanguages") == ["ko"])
        #expect(h.picks == ["1:ja", "1:en", "1:ko"])
    }

    @Test func noTrackInAListedLanguageLeavesThePlayersChoice() {
        let h = Harness(prefs: ["preferredCaptionLanguages": ["ko"]]); defer { h.tearDown() }
        h.play(["de", "fr"]); h.cues("de") // the page shows de
        h.advance(30); h.clock()
        #expect(h.picks.isEmpty)
        #expect(h.model.captionTrackID == "de")
    }
}

@Suite(.serialized) @MainActor
struct AutomaticSecondLine {
    // "en" manual is the best manual track; "ja:asr" ranks better, so it becomes the second line.
    static let prefs: [String: Any] = ["preferredCaptionLanguages": ["ja", "en"]]

    @Test func requestedOnlyOnceThePreferredMainIsShowing() {
        let h = Harness(prefs: Self.prefs); defer { h.tearDown() }
        h.play(["en", "ja:asr"])
        #expect(h.picks == ["1:en"]) // main text not in yet
        h.cues("en")
        #expect(h.picks == ["1:en", "2:ja:asr"])
        h.cues("ja:asr", slot: 2)
        #expect(h.model.secondaryTrackID == "ja:asr")
        h.advance(30); h.clock()
        #expect(h.picks == ["1:en", "2:ja:asr"])
        #expect(h.defaults.string(forKey: "captionTrack2") == nil) // automatic, not remembered
    }

    @Test func notWhileAnotherMainIsShowing() {
        let h = Harness(prefs: Self.prefs); defer { h.tearDown() }
        h.play(["en", "ja:asr", "ko"]); h.cues("ko") // the page shows ko before the en pick lands
        #expect(h.picks == ["1:en"])
        h.advance(9.5); h.clock() // loading has given up; the en retry isn't due yet
        #expect(!h.model.captionsLoading)
        #expect(h.model.captionTrackID == "ko")
        #expect(h.picks == ["1:en"])
    }

    @Test func notWhenNoAutoTrackRanksAboveTheMain() {
        let h = Harness(prefs: Self.prefs); defer { h.tearDown() }
        h.play(["ja", "en:asr"]); h.cues("ja")
        h.advance(30); h.clock()
        #expect(h.picks == ["1:ja"])
    }

    @Test func clearedWhenTheMainIsNoLongerThePreferredOne() {
        let h = Harness(prefs: Self.prefs); defer { h.tearDown() }
        h.play(["en", "ja:asr", "ko"]); h.cues("en"); h.cues("ja:asr", slot: 2)
        h.model.selectCaptions("ko")
        #expect(h.picks == ["1:en", "2:ja:asr", "1:ko"]) // nothing changes while ko loads
        h.cues("ko")
        #expect(h.picks == ["1:en", "2:ja:asr", "1:ko", "2:"])
        h.emptySecondary()
        h.advance(30); h.clock()
        #expect(h.picks == ["1:en", "2:ja:asr", "1:ko", "2:"]) // cleared once
        #expect(h.model.secondaryTrackID == nil)
    }

    @Test func changingTheListAllowsANewRequestAfterTheRetriesRanOut() {
        let h = Harness(prefs: Self.prefs); defer { h.tearDown() }
        h.play(["en", "ja:asr"]); h.cues("en")
        h.advance(10); h.clock() // nothing arrived: one retry
        h.advance(30); h.clock()
        #expect(h.picks == ["1:en", "2:ja:asr", "2:ja:asr"])
        h.model.setPreferredCaptionLanguages(["ja", "en", "fr"])
        #expect(h.picks == ["1:en", "2:ja:asr", "2:ja:asr", "2:ja:asr"])
    }

    @Test func turnedOffStaysOffOnLaterVideos() {
        let h = Harness(prefs: Self.prefs); defer { h.tearDown() }
        h.play(["en", "ja:asr"]); h.cues("en"); h.cues("ja:asr", slot: 2)
        h.model.selectSecondary(nil)
        #expect(h.picks == ["1:en", "2:ja:asr", "2:"])
        #expect(h.defaults.string(forKey: "captionTrack2") == PlayerModel.secondaryOffID)
        #expect(!h.model.automaticSecondary)
        h.emptySecondary()
        h.advance(30); h.clock()
        #expect(h.picks == ["1:en", "2:ja:asr", "2:"])
        h.play(["en", "ja:asr"], "v2"); h.cues("en", "v2")
        h.advance(30); h.clock("v2")
        #expect(h.picks == ["1:en", "2:ja:asr", "2:", "1:en"]) // no automatic second line on v2 either
        #expect(h.model.secondaryTrackID == nil)
    }

    @Test func automaticComesBackFromTheMenu() {
        let h = Harness(prefs: Self.prefs.merging(["captionTrack2": PlayerModel.secondaryOffID]) { $1 })
        defer { h.tearDown() }
        h.play(["en", "ja:asr"]); h.cues("en")
        h.advance(30); h.clock()
        #expect(h.picks == ["1:en"])
        h.model.selectAutomaticSecondary()
        #expect(h.picks == ["1:en", "2:ja:asr"])
        #expect(h.model.automaticSecondary)
        #expect(h.defaults.string(forKey: "captionTrack2") == nil)
    }

    @Test func automaticReplacesARememberedTrack() {
        let h = Harness(prefs: Self.prefs.merging(["captionTrack2": "ko"]) { $1 }); defer { h.tearDown() }
        h.play(["en", "ja:asr", "ko"]); h.cues("en")
        #expect(h.picks == ["1:en", "2:ko"])
        h.cues("ko", slot: 2)
        h.model.selectAutomaticSecondary()
        #expect(h.picks == ["1:en", "2:ko", "2:ja:asr"])
    }

    @Test func automaticClearsARememberedTrackWhenNothingRanksAbove() {
        let h = Harness(prefs: Self.prefs.merging(["captionTrack2": "ko"]) { $1 }); defer { h.tearDown() }
        h.play(["en", "ko"]); h.cues("en"); h.cues("ko", slot: 2)
        #expect(h.picks == ["1:en", "2:ko"])
        h.model.selectAutomaticSecondary()
        #expect(h.picks == ["1:en", "2:ko", "2:"]) // no auto track ranks above en: the line goes
    }

    @Test func promotingTheAutomaticTrackToMainDoesNotTurnAutomaticOff() {
        let h = Harness(prefs: Self.prefs); defer { h.tearDown() }
        h.play(["en", "ja:asr"]); h.cues("en"); h.cues("ja:asr", slot: 2)
        h.model.selectCaptions("ja:asr")
        #expect(h.defaults.string(forKey: "captionTrack2") == nil)
        h.emptySecondary(); h.cues("ja:asr")
        h.play(["en", "ja:asr"], "v2"); h.cues("en", "v2")
        #expect(h.picks == ["1:en", "2:ja:asr", "2:", "1:ja:asr", "1:en", "2:ja:asr"])
    }

    @Test func withoutPreferredLanguagesNoneIsJustNil() {
        let h = Harness(); defer { h.tearDown() }
        h.play(["en", "ko"]); h.cues("en")
        h.model.selectSecondary("ko"); h.model.selectSecondary(nil)
        #expect(h.defaults.string(forKey: "captionTrack2") == nil)
        #expect(!h.model.automaticSecondary)
    }
}

/// Second lines made on this Mac (#1) are one row per main row and follow the main text by position.
@Suite(.serialized) @MainActor
struct DerivedSecondLine {
    /// Main lines and their romanization ("" = nothing to add), as the derived set carries them.
    static let main = ["あ", "い", "", "う", "え"]
    static let derived = ["a", "i", "", "u", ""]

    static func cuesJSON(_ texts: [String], timed: Bool) -> String {
        texts.enumerated().map { i, t in
            #"{"s":\#(timed ? Double(i) * 10 : Double(i)),"text":"\#(t)"}"#
        }.joined(separator: ",")
    }

    /// A video with text from the page (`synced` false = untimed lyrics, times are row numbers), a
    /// derived second line for it, the clock paused at `t`, and the panel showing.
    static func setUp(_ h: Harness, synced: Bool, at t: Double) {
        h.receive(#"{"v":1,"type":"track","tabId":1,"site":"yt","videoId":"v1","title":"","artist":"","duration":200,"artwork":[],"isAd":false}"#)
        h.receive(#"{"v":1,"type":"clock","tabId":1,"videoId":"v1","t":\#(t),"rate":1,"paused":true}"#)
        h.receive(#"{"v":1,"type":"cues","tabId":1,"videoId":"v1","source":"page-lyrics","kind":"manual","synced":\#(synced),"cues":[\#(cuesJSON(main, timed: synced))]}"#)
        h.receive(#"{"v":1,"type":"cues","tabId":1,"videoId":"v1","source":"romanized","kind":"manual","synced":true,"trackId":"@romaji","slot":2,"cues":[\#(cuesJSON(derived, timed: synced))]}"#)
        h.model.setVisible(true)
    }

    @Test func untimedLyricsRowsAndTheEstimatedStanza() throws {
        let h = Harness(prefs: ["autoCaptions": false]); defer { h.tearDown() }
        let estimate = try #require(LyricsEstimate(lines: Self.main, duration: 200))
        Self.setUp(h, synced: false, at: estimate.starts[1] + 1)
        #expect(!h.model.synced)
        #expect(h.model.secondaryTrackID == "@romaji")
        #expect(h.model.secondaryByRow == ["a", "i", nil, "u", nil]) // by index, not by time
        #expect(h.model.estimatedStanza == 3..<5)
        #expect(h.model.secondaryActiveIndex == 3) // under the stanza's first line
        #expect(h.model.secondaryLine == "u")
    }

    @Test func timedLineWithNothingToAddShowsNoSecondLine() {
        let h = Harness(prefs: ["autoCaptions": false]); defer { h.tearDown() }
        Self.setUp(h, synced: true, at: 45) // row 4 ("え"), whose romanization is empty
        #expect(h.model.activeIndex == 4)
        #expect(h.model.secondaryActiveIndex == 4)
        #expect(h.model.secondaryLine == nil) // not the previous row's "u"
        h.receive(#"{"v":1,"type":"clock","tabId":1,"videoId":"v1","t":35,"rate":1,"paused":true}"#)
        #expect(h.model.secondaryLine == "u")
    }
}
