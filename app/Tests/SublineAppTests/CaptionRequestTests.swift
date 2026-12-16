import Foundation
import Testing
@testable import Subline
import SublineCore

/// A PlayerModel with its own preferences suite, a clock the test moves, delayed work collected instead
/// of scheduled, and outgoing messages recorded. Tracks carry no title or artwork URLs and are on
/// YouTube, so no recents are saved and no lyrics, artwork download or derived line starts (an artwork
/// task with no URLs may start and do nothing). RecentStore still *reads* the standard defaults at init.
/// Every test is synchronous on the main actor and uses one harness, so no main-queue work (timers,
/// tasks) runs in the middle of a test and the static seams are never shared.
@MainActor
final class Harness {
    let suite = "subline-tests-\(UUID().uuidString)"
    let defaults: UserDefaults
    var now = 1000.0
    var delayed: [(at: Double, work: DispatchWorkItem)] = []
    var sent: [Outgoing] = []
    private(set) var model: PlayerModel!
    let conn = 7, tab = 1

    init(prefs: [String: Any] = [:]) {
        defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: "debugDump") // would write to the real support folder
        for (k, v) in prefs { defaults.set(v, forKey: k) }
        PlayerModel.defaults = defaults
        PlayerModel.clock = { [unowned self] in self.now }
        PlayerModel.after = { [unowned self] seconds, work in self.delayed.append((self.now + seconds, work)) }
        model = PlayerModel()
        model.send = { [unowned self] msg, _ in
            if case .visibility = msg { return }
            self.sent.append(msg)
        }
    }

    func tearDown() {
        model.setVisible(false) // cancels a cue timer armed while the panel was showing
        defaults.removePersistentDomain(forName: suite)
        PlayerModel.defaults = .standard
        PlayerModel.clock = { ProcessInfo.processInfo.systemUptime }
        PlayerModel.after = { seconds, work in DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work) }
    }

    /// Moves the clock and runs the delayed work that came due, in order.
    func advance(_ seconds: Double) {
        now += seconds
        while let i = delayed.indices.filter({ delayed[$0].at <= now }).min(by: { delayed[$0].at < delayed[$1].at }) {
            let w = delayed.remove(at: i).work
            if !w.isCancelled { w.perform() }
        }
    }

    func receive(_ json: String) {
        model.handle(conn: conn, try! Incoming.parse(Data(json.utf8)))
    }

    func track(_ vid: String = "v1", ad: Bool = false, site: String = "yt") {
        receive(#"{"v":1,"type":"track","tabId":1,"site":"\#(site)","videoId":"\#(vid)","title":"","artist":"","artwork":[],"isAd":\#(ad)}"#)
    }

    func clock(_ vid: String = "v1", paused: Bool = false) {
        receive(#"{"v":1,"type":"clock","tabId":1,"videoId":"\#(vid)","t":5,"rate":1,"paused":\#(paused)}"#)
    }

    /// ids like "en", "ja:asr".
    func tracks(_ ids: [String], _ vid: String = "v1") {
        let list = ids.map { id -> String in
            let lang = id.replacingOccurrences(of: ":asr", with: "")
            let kind = id.hasSuffix(":asr") ? #","kind":"asr""# : ""
            return #"{"id":"\#(id)","lang":"\#(lang)","name":"\#(lang)"\#(kind)}"#
        }.joined(separator: ",")
        receive(#"{"v":1,"type":"captionTracks","tabId":1,"videoId":"\#(vid)","tracks":[\#(list)]}"#)
    }

    /// Caption text for `id` arriving from the page (slot 2 = second line).
    func cues(_ id: String, slot: Int = 1, _ vid: String = "v1") {
        let lang = id.replacingOccurrences(of: ":asr", with: "")
        let kind = id.hasSuffix(":asr") ? "asr" : "manual"
        let slotField = slot == 2 ? #","slot":2"# : ""
        receive(#"{"v":1,"type":"cues","tabId":1,"videoId":"\#(vid)","source":"yt-captions","lang":"\#(lang)","kind":"\#(kind)","synced":true,"trackId":"\#(id)"\#(slotField),"cues":[{"s":0,"e":10,"text":"line \#(id)"}]}"#)
    }

    /// What the page sends when its second line is turned off.
    func emptySecondary(_ vid: String = "v1") {
        receive(#"{"v":1,"type":"cues","tabId":1,"videoId":"\#(vid)","source":"yt-captions","kind":"manual","synced":true,"slot":2,"cues":[]}"#)
    }

    /// Caption selections sent so far as "slot:id" ("2:" = second line off).
    var picks: [String] {
        sent.compactMap { if case let .selectCaptions(_, id, slot) = $0 { return "\(slot):\(id)" } else { return nil } }
    }
    var connects: Int { sent.filter { if case .connectCaptions = $0 { return true } else { return false } }.count }

    /// A YouTube video playing with these tracks.
    func play(_ ids: [String], _ vid: String = "v1") {
        track(vid); clock(vid); tracks(ids, vid)
    }
}

@Suite(.serialized) @MainActor
struct MainCaptionRequests {
    @Test func remembersLanguageAndAsksOnce() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.play(["ja", "en"])
        #expect(h.picks == ["1:en"])
        #expect(h.model.captionsLoading)
        h.advance(5); h.clock()
        #expect(h.picks == ["1:en"]) // nothing new within 10 s
    }

    @Test func retriesOnceAfterTenSecondsThenStops() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.play(["en"])
        h.advance(9.9); h.clock()
        #expect(h.picks == ["1:en"])
        h.advance(0.1); h.clock()
        #expect(h.picks == ["1:en", "1:en"])
        h.advance(30); h.clock()
        #expect(h.picks == ["1:en", "1:en"]) // two tries per video
    }

    @Test func arrivingTextEndsLoadingAndRetries() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.play(["en"])
        h.cues("en")
        #expect(h.model.captionTrackID == "en")
        #expect(!h.model.captionsLoading)
        h.advance(30); h.clock()
        #expect(h.picks == ["1:en"])
    }

    @Test func loadingGivesUpAfterNineSeconds() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.play(["en"])
        h.advance(8.9)
        #expect(h.model.captionsLoading)
        h.advance(0.2)
        #expect(!h.model.captionsLoading)
    }

    @Test func notWhilePausedThenOnPlay() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.track(); h.clock(paused: true); h.tracks(["en"])
        #expect(h.picks.isEmpty)
        h.clock(paused: false)
        #expect(h.picks == ["1:en"])
    }

    @Test func notDuringAnAd() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.track(ad: true); h.clock(); h.tracks(["en"])
        #expect(h.picks.isEmpty)
    }

    @Test func notOffYouTube() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.track(site: "ytm"); h.clock(); h.tracks(["en"])
        #expect(h.picks.isEmpty)
    }

    @Test func prefersManualTrackInTheRememberedLanguage() {
        // No exact match for "en-GB": same base language, manual before auto-generated, whatever the order.
        let h = Harness(prefs: ["captionTrack": "en-GB"]); defer { h.tearDown() }
        h.play(["en:asr", "ja", "en"])
        #expect(h.picks == ["1:en"])
    }

    @Test func userPickIsRememberedForTheNextVideo() {
        let h = Harness(prefs: ["captionTrack": "en"]); defer { h.tearDown() }
        h.play(["en", "ko"])
        h.cues("en")
        h.model.selectCaptions("ko")
        #expect(h.defaults.string(forKey: "captionTrack") == "ko")
        h.play(["en", "ko"], "v2")
        #expect(h.picks == ["1:en", "1:ko", "1:ko"])
    }

    @Test func autoCaptionsTwoAttemptsAtTwoAndEightSeconds() {
        let h = Harness(); defer { h.tearDown() }
        h.track(); h.clock() // track list not in yet: nothing to pick, so the player is asked to connect
        h.advance(1.9)
        #expect(h.connects == 0)
        h.advance(0.1)
        #expect(h.connects == 1)
        h.advance(5.9)
        #expect(h.connects == 1)
        h.advance(0.1)
        #expect(h.connects == 2)
        h.advance(60); h.clock()
        #expect(h.connects == 2)
    }

    @Test func noAutoConnectForAVideoWithoutCaptions() {
        let h = Harness(); defer { h.tearDown() }
        h.play([])
        h.advance(60); h.clock()
        #expect(h.connects == 0)
        #expect(!h.model.captionsLoading)
    }
}

@Suite(.serialized) @MainActor
struct SecondLineRequests {
    @Test func waitsForMainTextThenAsksOnce() {
        let h = Harness(prefs: ["captionTrack": "en", "captionTrack2": "ja"]); defer { h.tearDown() }
        h.play(["en", "ja"])
        #expect(h.picks == ["1:en"]) // not before the main text is in
        h.cues("en")
        #expect(h.picks == ["1:en", "2:ja"])
        h.advance(5); h.clock()
        #expect(h.picks == ["1:en", "2:ja"])
        h.cues("ja", slot: 2)
        #expect(h.model.secondaryTrackID == "ja")
        h.advance(30); h.clock()
        #expect(h.picks == ["1:en", "2:ja"])
    }

    @Test func retriesOnceWhenNothingArrives() {
        let h = Harness(prefs: ["captionTrack": "en", "captionTrack2": "ja"]); defer { h.tearDown() }
        h.play(["en", "ja"]); h.cues("en")
        h.advance(9.9); h.clock()
        #expect(h.picks == ["1:en", "2:ja"])
        h.advance(0.1); h.clock()
        #expect(h.picks == ["1:en", "2:ja", "2:ja"])
        h.advance(30); h.clock()
        #expect(h.picks == ["1:en", "2:ja", "2:ja"])
    }

    @Test func turnedOffStaysOff() {
        let h = Harness(prefs: ["captionTrack": "en", "captionTrack2": "ja"]); defer { h.tearDown() }
        h.play(["en", "ja"]); h.cues("en"); h.cues("ja", slot: 2)
        h.model.selectSecondary(nil)
        #expect(h.picks.last == "2:")
        #expect(h.defaults.string(forKey: "captionTrack2") == nil)
        #expect(h.model.secondaryTrackID == nil)
        h.emptySecondary() // the page confirms: its second line is gone
        h.advance(30); h.clock()
        #expect(h.picks == ["1:en", "2:ja", "2:"])
        #expect(h.model.secondaryTrackID == nil)
        #expect(h.model.secondaryCues.isEmpty)
    }

    @Test func mainPickOfTheSecondTrackTurnsTheSecondLineOffFirst() {
        let h = Harness(prefs: ["captionTrack": "en", "captionTrack2": "ja"]); defer { h.tearDown() }
        h.play(["en", "ja"]); h.cues("en"); h.cues("ja", slot: 2)
        h.model.selectCaptions("ja")
        #expect(Array(h.picks.suffix(2)) == ["2:", "1:ja"]) // "off" goes before the new main pick
        #expect(h.defaults.string(forKey: "captionTrack2") == nil)
    }

    @Test func neverTheSameTrackAsTheMainText() {
        let h = Harness(prefs: ["captionTrack": "en", "captionTrack2": "en"]); defer { h.tearDown() }
        h.play(["en"]); h.cues("en")
        h.advance(30); h.clock()
        #expect(h.picks == ["1:en"])
    }
}
