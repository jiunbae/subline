import Foundation
import Testing
@testable import Subline
import SublineCore

/// Second-line requests when a video re-enters the same tab. The tab starts over with no text, so each
/// visit asks for its second line anew; the 10 s pacing and the two-try limit hold within one visit.
@Suite(.serialized) @MainActor
struct SecondLineRevisit {
    static let automatic: [String: Any] = ["preferredCaptionLanguages": ["ja", "en"]]
    static let remembered: [String: Any] = ["captionTrack": "en", "captionTrack2": "ko"]

    private func seconds(_ h: Harness) -> [String] { h.picks.filter { $0.hasPrefix("2:") } }

    /// v1, v2, v1, v2, v1 in one tab, 12 s apart; the page answers every request.
    private func everyVisitShowsTheSecondLine(_ prefs: [String: Any], _ id: String) {
        let h = Harness(prefs: prefs); defer { h.tearDown() }
        for (i, vid) in ["v1", "v2", "v1", "v2", "v1"].enumerated() {
            if i > 0 { h.advance(12) }
            let before = seconds(h).count
            h.play(["en", id], vid); h.cues("en", vid)
            let asked = seconds(h).count - before
            #expect(asked == 1, "visit \(i + 1) (\(vid)) asks once")
            if asked > 0 { h.cues(id, slot: 2, vid) }
            #expect(h.model.secondaryTrackID == id, "visit \(i + 1) (\(vid)) shows its second line")
        }
        #expect(seconds(h) == Array(repeating: "2:" + id, count: 5))
    }

    @Test func automaticSecondLineOnEveryVisit() { everyVisitShowsTheSecondLine(Self.automatic, "ja:asr") }
    @Test func rememberedSecondLineOnEveryVisit() { everyVisitShowsTheSecondLine(Self.remembered, "ko") }

    /// Back at +4 s, before the first request is 10 s old: asks at once, then paces as in any visit.
    @Test func returningWithinTenSecondsAsksAgainThenPaces() {
        let h = Harness(prefs: Self.automatic); defer { h.tearDown() }
        h.play(["en", "ja:asr"]); h.cues("en")
        h.advance(2); h.play(["en"], "v2"); h.cues("en", "v2")
        h.advance(2); h.play(["en", "ja:asr"]); h.cues("en")
        #expect(seconds(h).count == 2)
        h.advance(9); h.clock()
        #expect(seconds(h).count == 2)
        h.advance(1); h.clock()
        #expect(seconds(h).count == 3) // one retry
        h.advance(30); h.clock()
        #expect(seconds(h).count == 3) // two tries per visit
    }

    /// The line chosen with "Automatic" while it was already showing (nothing sent) is asked for on return.
    @Test func keptByAutomaticThenRevisited() {
        let h = Harness(prefs: Self.automatic.merging(["captionTrack2": "ja:asr"]) { $1 }); defer { h.tearDown() }
        h.play(["en", "ja:asr"]); h.cues("en"); h.cues("ja:asr", slot: 2)
        h.model.selectAutomaticSecondary()
        #expect(seconds(h) == ["2:ja:asr"])
        h.advance(2); h.play(["en"], "v2"); h.cues("en", "v2")
        h.advance(2); h.play(["en", "ja:asr"]); h.cues("en")
        #expect(seconds(h) == ["2:ja:asr", "2:ja:asr"])
        h.advance(2); h.play(["en"], "v2"); h.cues("en", "v2")
        h.advance(2); h.play(["en", "ja:asr"]); h.cues("en") // that request is 4 s old, from an earlier visit
        #expect(seconds(h) == ["2:ja:asr", "2:ja:asr", "2:ja:asr"])
    }

    /// The page repeats the track message for the video it is already on (metadata, ad end): same visit.
    @Test func repeatedTrackMessageKeepsTheRequest() {
        let h = Harness(prefs: Self.automatic); defer { h.tearDown() }
        h.play(["en", "ja:asr"]); h.cues("en")
        h.advance(3); h.play(["en", "ja:asr"])
        h.advance(5); h.clock()
        #expect(seconds(h) == ["2:ja:asr"])
    }

    /// "None" stays off when the video comes back.
    @Test func noneStaysOffOnReturn() {
        let h = Harness(prefs: Self.automatic); defer { h.tearDown() }
        h.play(["en", "ja:asr"]); h.cues("en"); h.cues("ja:asr", slot: 2)
        h.model.selectSecondary(nil); h.emptySecondary()
        h.advance(12); h.play(["en"], "v2"); h.cues("en", "v2")
        h.advance(12); h.play(["en", "ja:asr"]); h.cues("en")
        h.advance(30); h.clock()
        #expect(seconds(h) == ["2:ja:asr", "2:"])
        #expect(h.model.secondaryTrackID == nil)
    }
}

/// Changing the language list, or going back to "Automatic", while a second line is showing or on its way.
@Suite(.serialized) @MainActor
struct SecondLineRevisitAutomatic {
    static let list: [String: Any] = ["preferredCaptionLanguages": ["ja", "en"]]

    @Test(arguments: [["en"], []]) func lineTheNewListDoesNotWantGoes(_ languages: [String]) {
        let h = Harness(prefs: Self.list.merging(["captionTrack": "en"]) { $1 }); defer { h.tearDown() }
        h.play(["en", "ja:asr"]); h.cues("en"); h.cues("ja:asr", slot: 2)
        h.model.setPreferredCaptionLanguages(languages)
        #expect(h.picks == ["1:en", "2:ja:asr", "2:"])
    }

    /// The app restarted: the page replays both lines, so the app never asked for the second one.
    @Test(arguments: [["en"], []]) func replayedLineTheNewListDoesNotWantGoes(_ languages: [String]) {
        let h = Harness(prefs: Self.list.merging(["captionTrack": "en"]) { $1 }); defer { h.tearDown() }
        h.track(); h.clock(); h.cues("en"); h.cues("ja:asr", slot: 2); h.tracks(["en", "ja:asr"])
        #expect(h.picks.isEmpty)
        #expect(h.model.secondaryTrackID == "ja:asr")
        h.model.setPreferredCaptionLanguages(languages)
        #expect(h.picks == ["2:"])
    }

    /// The same while the video is paused: nothing is sent until it plays again.
    @Test func lineReplayedWhilePausedGoesOnPlay() {
        let h = Harness(prefs: Self.list.merging(["captionTrack": "en"]) { $1 }); defer { h.tearDown() }
        h.track(); h.clock(paused: true); h.cues("en"); h.cues("ja:asr", slot: 2); h.tracks(["en", "ja:asr"])
        h.model.setPreferredCaptionLanguages(["en"])
        #expect(h.picks.isEmpty)
        h.clock()
        #expect(h.picks == ["2:"])
    }

    /// Romanization picked while the automatic line is on its way: it is called off, or it would replace
    /// the romanized line when it arrives.
    @Test func romanizationCallsOffARequestOnItsWay() {
        let h = Harness(prefs: Self.list); defer { h.tearDown() }
        h.play(["en", "ja:asr"]); h.cues("en")
        #expect(h.picks == ["1:en", "2:ja:asr"])
        h.model.selectSecondary("@romaji")
        #expect(h.picks == ["1:en", "2:ja:asr", "2:"])
        h.model.selectAutomaticSecondary()
        #expect(h.picks == ["1:en", "2:ja:asr", "2:", "2:ja:asr"])
    }

    @Test func automaticAfterRomanizationAsksAtOnceEveryTime() {
        let h = Harness(prefs: Self.list); defer { h.tearDown() }
        h.play(["en", "ja:asr"]); h.cues("en"); h.cues("ja:asr", slot: 2)
        for round in 1...3 {
            h.advance(2)
            h.model.selectSecondary("@romaji"); h.emptySecondary()
            h.receive(#"{"v":1,"type":"cues","tabId":1,"videoId":"v1","source":"romanized","kind":"manual","synced":true,"trackId":"@romaji","slot":2,"cues":[{"s":0,"e":10,"text":"a"}]}"#)
            #expect(h.model.secondaryTrackID == "@romaji")
            h.model.selectAutomaticSecondary()
            #expect(h.picks.last == "2:ja:asr", "round \(round)")
            #expect(h.model.secondaryTrackID == nil, "round \(round)")
            h.cues("ja:asr", slot: 2)
        }
        #expect(h.picks.filter { $0 == "2:ja:asr" }.count == 4)
    }

    /// A remembered track hidden by an ad, with no automatic choice for this video: gone after the ad.
    @Test func automaticDuringAnAdRemovesTheHiddenLine() {
        let h = Harness(prefs: Self.list.merging(["captionTrack2": "ko"]) { $1 }); defer { h.tearDown() }
        h.play(["en", "ko"]); h.cues("en"); h.cues("ko", slot: 2)
        h.track(ad: true)
        h.model.selectAutomaticSecondary()
        h.track(); h.clock()
        #expect(h.picks == ["1:en", "2:ko", "2:"])
    }

    /// The remembered track was asked for but hasn't arrived: it is called off as well.
    @Test func automaticCallsOffARequestOnItsWay() {
        let h = Harness(prefs: Self.list.merging(["captionTrack2": "ko"]) { $1 }); defer { h.tearDown() }
        h.play(["en", "ko"]); h.cues("en")
        h.model.selectAutomaticSecondary()
        #expect(h.picks == ["1:en", "2:ko", "2:"])
    }

    /// The romanized line is still being made when "Automatic" is picked: it must not turn up afterwards.
    /// Without that pick it does turn up. The only tests that suspend: other tests may take over the static
    /// seams meanwhile, so nothing here depends on the clock or the preferences after the wait.
    @Test(arguments: [false, true]) func automaticWhileALineIsBeingMade(_ automatic: Bool) async throws {
        let h = Harness(prefs: Self.list); defer { h.tearDown() }
        h.play(["ja"])
        h.receive(#"{"v":1,"type":"cues","tabId":1,"videoId":"v1","source":"yt-captions","lang":"ja","kind":"manual","synced":true,"trackId":"ja","cues":[{"s":0,"e":10,"text":"こんにちは"}]}"#)
        h.model.selectSecondary("@romaji")
        let making = try #require(h.model.derivedTask)
        if automatic { h.model.selectAutomaticSecondary() }
        await making.value
        #expect(h.model.store.active?.secondaryCueSet?.trackID == (automatic ? nil : "@romaji"))
    }
}
