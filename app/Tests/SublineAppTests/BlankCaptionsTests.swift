import Foundation
import Testing
@testable import Subline
import SublineCore

/// Videos that could stay without captions because requests made for another tab, another connection or an
/// earlier page load of the same video used up the limits. Each visit (one page load of a video in one tab)
/// has its own 10 s pacing and two tries; a cap per video over ten minutes keeps repeated visits bounded.

private extension Harness {
    static let main: [String: Any] = ["captionTrack": "en"]
    static let both: [String: Any] = ["captionTrack": "en", "captionTrack2": "ko"]

    func page(_ json: String, conn c: Int?) { model.handle(conn: c ?? conn, try! Incoming.parse(Data(json.utf8))) }

    /// What a page sends when it (re)loads a video: no text, then the track list (nil: not known yet).
    /// `newPage` marks the first message of a freshly loaded document.
    func load(_ ids: [String]? = ["en", "ko"], _ vid: String = "v1", tab: Int = 1, conn c: Int? = nil, newPage: Bool = false) {
        let v = #""v":1,"tabId":\#(tab),"videoId":"\#(vid)""#
        page(#"{\#(v),"type":"track","site":"yt","title":"","artist":"","artwork":[],"isAd":false\#(newPage ? #","newPage":true"# : "")}"#, conn: c)
        playing(true, vid, tab: tab, conn: c)
        page(#"{\#(v),"type":"cues","source":"yt-captions","kind":"manual","synced":true,"cues":[]}"#, conn: c)
        guard let ids else { return }
        let list = ids.map { #"{"id":"\#($0)","lang":"\#($0)","name":"\#($0)"}"# }.joined(separator: ",")
        page(#"{\#(v),"type":"captionTracks","tracks":[\#(list)]}"#, conn: c)
    }
    /// Only the first message of a reloaded page.
    func mark(ad: Bool = false) {
        page(#"{"v":1,"type":"track","tabId":1,"site":"yt","videoId":"v1","title":"","artist":"","artwork":[],"isAd":\#(ad),"newPage":true}"#, conn: nil)
    }
    func playing(_ on: Bool, _ vid: String = "v1", tab: Int = 1, conn c: Int? = nil) {
        page(#"{"v":1,"type":"clock","tabId":\#(tab),"videoId":"\#(vid)","t":5,"rate":1,"paused":\#(!on)}"#, conn: c)
    }
    func text(_ id: String, slot: Int = 1, _ vid: String = "v1", tab: Int = 1, conn c: Int? = nil) {
        page(#"{"v":1,"type":"cues","tabId":\#(tab),"videoId":"\#(vid)","source":"yt-captions","lang":"\#(id)","kind":"manual","synced":true,"trackId":"\#(id)"\#(slot == 2 ? #","slot":2"# : ""),"cues":[{"s":0,"e":10,"text":"line \#(id)"}]}"#, conn: c)
    }
    /// The tabs whose player was asked to show its captions, in order.
    var connectedTabs: [Int] {
        sent.compactMap { if case let .connectCaptions(tab) = $0 { return tab } else { return nil } }
    }
    /// A page that never answers, watched for `seconds` with a clock message every 5 s.
    func wait(_ seconds: Int, tab: Int = 1, conn c: Int? = nil) {
        for _ in 0..<(seconds / 5) { advance(5); playing(true, tab: tab, conn: c) }
    }
}

// MARK: Another tab, another connection

@Suite(.serialized) @MainActor
struct BlankCaptionsTabs {
    /// Tab 1 used both tries without an answer; the same video in tab 2 still asks for itself.
    @Test func anotherTabAsksForItself() {
        let h = Harness(prefs: Harness.main); defer { h.tearDown() }
        h.load(); h.wait(30)
        #expect(h.picks == ["1:en", "1:en"])
        h.load(tab: 2)
        #expect(h.picks == ["1:en", "1:en", "1:en"])
        h.text("en", tab: 2)
        #expect(h.model.captionTrackID == "en")
    }

    @Test func anotherTabAsksForItsSecondLine() {
        let h = Harness(prefs: Harness.both); defer { h.tearDown() }
        h.load(); h.text("en"); h.wait(30)
        #expect(h.picks == ["1:en", "2:ko", "2:ko"])
        h.load(tab: 2); h.text("en", tab: 2)
        #expect(h.picks == ["1:en", "2:ko", "2:ko", "1:en", "2:ko"])
    }

    /// The browser reconnects (extension restarted) and its page has no text to replay.
    @Test func reconnectingAsksAgain() {
        let h = Harness(prefs: Harness.both); defer { h.tearDown() }
        h.load(); h.wait(30)
        #expect(h.picks == ["1:en", "1:en"])
        h.model.disconnected(h.conn)
        h.load(conn: 8)
        #expect(h.picks == ["1:en", "1:en", "1:en"])
        h.text("en", conn: 8)
        #expect(h.picks.last == "2:ko")
    }

    /// Going back and forth between two tabs of one video is not a new visit: two tries each, no more.
    @Test func switchingTabsBackAndForthAddsNothing() {
        let h = Harness(prefs: Harness.main); defer { h.tearDown() }
        h.load(); h.advance(1); h.load(tab: 2)
        for i in 0..<20 {
            let now = i % 2 == 0 ? 1 : 2
            h.playing(false, tab: 3 - now); h.playing(false, tab: now)
            h.advance(11); h.playing(true, tab: now)
        }
        #expect(h.picks.count == 4)
    }
}

// MARK: Reloading the page

@Suite(.serialized) @MainActor
struct BlankCaptionsReload {
    /// Loaded and then reloaded three times, 12 s apart; the page answers every request.
    @Test func everyReloadShowsBothLines() {
        let h = Harness(prefs: Harness.both); defer { h.tearDown() }
        for i in 0...3 {
            if i > 0 { h.advance(12) }
            let before = h.picks.count
            h.load(newPage: i > 0)
            #expect(Array(h.picks.dropFirst(before)) == ["1:en"], "load \(i)")
            if h.picks.count > before { h.text("en") }
            #expect(h.model.captionTrackID == "en", "load \(i)")
            if h.picks.last == "2:ko" { h.text("ko", slot: 2) }
            #expect(h.model.secondaryTrackID == "ko", "load \(i)")
        }
    }

    /// Reloaded 3 s after the first request: asks at once, then paces as in any visit.
    @Test func reloadWithinTenSecondsAsksThenPaces() {
        let h = Harness(prefs: Harness.main); defer { h.tearDown() }
        h.load(); h.advance(3); h.load(newPage: true)
        #expect(h.picks.count == 2)
        h.advance(9); h.playing(true)
        #expect(h.picks.count == 2)
        h.advance(1); h.playing(true)
        #expect(h.picks.count == 3)
        h.wait(60)
        #expect(h.picks.count == 3)
    }

    /// The reloaded page has only said which video it is on: the playing state and the track list are from
    /// before, and its player can't answer yet. The request waits for the page's own clock and list.
    @Test func waitsForTheNewPageToPlay() {
        let h = Harness(prefs: Harness.main); defer { h.tearDown() }
        h.load(); h.advance(3); h.mark()
        #expect(h.picks.count == 1)
        h.page(#"{"v":1,"type":"cues","tabId":1,"videoId":"v1","source":"yt-captions","kind":"manual","synced":true,"cues":[]}"#, conn: nil)
        #expect(h.picks.count == 1)
        h.playing(false); h.tracks(["en", "ko"]) // opened paused
        #expect(h.picks.count == 1)
        h.playing(true)
        #expect(h.picks == ["1:en", "1:en"])
    }

    /// Default settings: the tries at 2 s and 8 s count from when the new page plays, not from its first message.
    @Test func slowReloadStillConnects() {
        let h = Harness(); defer { h.tearDown() }
        h.load(nil); h.advance(1); h.mark()
        h.advance(9)
        #expect(h.connects == 0)
        h.playing(true); h.advance(2)
        #expect(h.connects == 1)
    }

    /// Reloaded into an ad, languages changed meanwhile: the automatic line kept from before still goes.
    @Test func automaticLineIsStillAutomaticAfterAReload() {
        let h = Harness(prefs: ["preferredCaptionLanguages": ["ko", "en"]]); defer { h.tearDown() }
        h.play(["en", "ko:asr"]); h.cues("en"); h.cues("ko:asr", slot: 2)
        #expect(h.model.secondaryTrackID == "ko:asr")
        h.mark(ad: true)
        h.model.setPreferredCaptionLanguages(["en"])
        h.track(); h.clock()
        #expect(h.picks.last == "2:ko:asr") // the new list isn't here yet: nothing is decided
        h.tracks(["en", "ko:asr"])
        #expect(h.picks.last == "2:")
    }

    /// Live caption text of the page before the reload doesn't stand in for the new page's captions.
    @Test func liveTextOfTheOldPageGoes() {
        let h = Harness(); defer { h.tearDown() }
        h.load(nil)
        h.page(#"{"v":1,"type":"liveCaption","tabId":1,"videoId":"v1","text":"old"}"#, conn: nil)
        #expect(h.model.liveCaption == "old")
        h.advance(3); h.load(nil, newPage: true)
        #expect(h.model.liveCaption == nil)
        h.advance(2)
        #expect(h.connects == 1)
    }

    /// Without the mark it is the same page repeating itself (metadata, ad end, snapshot).
    @Test func repeatedMessagesAreNotAReload() {
        let h = Harness(prefs: Harness.main); defer { h.tearDown() }
        h.load(); h.advance(3); h.load(); h.advance(3); h.load()
        #expect(h.picks == ["1:en"])
    }

    /// The tab stays pinned, and the user's own pick for this video stays, across a reload.
    @Test func pinAndPickSurviveAReload() {
        let h = Harness(prefs: ["preferredCaptionLanguages": ["en"]]); defer { h.tearDown() }
        h.load(); h.text("en")
        h.model.pin(TabKey(conn: h.conn, tab: 1)); h.model.selectCaptions("ko"); h.text("ko")
        h.advance(12); h.load(newPage: true)
        #expect(h.model.pinned == TabKey(conn: h.conn, tab: 1))
        #expect(h.picks.last == "1:ko")
        #expect(h.picks.count == 3)
    }
}

// MARK: Default settings (no remembered language: the player is asked to show its captions)

@Suite(.serialized) @MainActor
struct BlankCaptionsAutomatic {
    /// v1, v2, v1, v2, v1 a minute apart; every visit connects once and gets text.
    @Test func everyVisitConnects() {
        let h = Harness(); defer { h.tearDown() }
        for (i, vid) in ["v1", "v2", "v1", "v2", "v1"].enumerated() {
            if i > 0 { h.advance(60) }
            h.load(nil, vid); h.advance(2)
            #expect(h.connects == i + 1, "visit \(i + 1)")
            if h.connects == i + 1 { h.text("en", vid) }
            #expect(h.model.captionTrackID == "en", "visit \(i + 1)")
        }
    }

    @Test func everyReloadConnects() {
        let h = Harness(); defer { h.tearDown() }
        for i in 0...3 {
            if i > 0 { h.advance(60) }
            h.load(nil, newPage: i > 0); h.advance(2)
            #expect(h.connects == i + 1, "load \(i)")
            if h.connects == i + 1 { h.text("en") }
        }
    }

    /// Tab 2 starts while tab 1's first try is still scheduled: its own tries come 2 s and 8 s after it plays.
    @Test func switchingTabsConnectsInTime() {
        let h = Harness(); defer { h.tearDown() }
        h.load(nil); h.advance(1); h.load(nil, "v2", tab: 2)
        h.advance(1)
        #expect(h.connectedTabs == []) // tab 1's try would have been now
        h.advance(1)
        #expect(h.connectedTabs == [2])
        h.advance(5)
        #expect(h.connectedTabs == [2])
        h.advance(1)
        #expect(h.connectedTabs == [2, 2])
    }

    /// The browser is back on a new connection before the old one is seen to drop.
    @Test func reconnectingConnectsInTime() {
        let h = Harness(); defer { h.tearDown() }
        h.load(nil); h.advance(1)
        h.load(nil, conn: 8); h.model.disconnected(h.conn)
        h.advance(2)
        #expect(h.connects == 1)
    }

    /// The connection drops first: nothing stays scheduled while there is no tab, and the new one connects in time.
    @Test func droppedConnectionLeavesNothingScheduled() {
        let h = Harness(); defer { h.tearDown() }
        h.load(nil); h.advance(1); h.model.disconnected(h.conn)
        #expect(h.delayed.allSatisfy { $0.work.isCancelled })
        h.load(nil, conn: 8); h.advance(2)
        #expect(h.connects == 1)
    }

    /// Two playing tabs of one video, switched every second and then every ten: two tries each, no more.
    @Test func manySwitchesKeepTwoTriesPerTab() {
        let h = Harness(); defer { h.tearDown() }
        h.load(nil); h.advance(1); h.load(nil, tab: 2)
        for i in 0..<60 {
            h.model.pin(TabKey(conn: h.conn, tab: i % 2 + 1))
            h.advance(i < 40 ? 1 : 10)
        }
        #expect(h.connectedTabs.sorted() == [1, 1, 2, 2])
    }
}

// MARK: Upper bound

@Suite(.serialized) @MainActor
struct BlankCaptionsBound {
    /// The most automatic requests for one line of one video in ten minutes.
    static let cap = 10

    /// Most requests of one kind inside any ten-minute span.
    private func busiest(_ times: [Double]) -> Int {
        times.map { t in times.filter { $0 >= t && $0 < t + 600 }.count }.max() ?? 0
    }

    /// An hour of repeated visits, one every `every` seconds, on a page that never gets its text.
    private func hour(_ prefs: [String: Any], every: Double, mainArrives: Bool = false,
                      _ visit: (Harness, Int) -> Int) -> (main: [Double], second: [Double], connect: [Double]) {
        let h = Harness(prefs: prefs); defer { h.tearDown() }
        var out = (main: [Double](), second: [Double](), connect: [Double]())
        var seen = 0
        func note() {
            for m in h.sent.dropFirst(seen) {
                switch m {
                case let .selectCaptions(_, _, slot): if slot == 2 { out.second.append(h.now) } else { out.main.append(h.now) }
                case .connectCaptions: out.connect.append(h.now)
                default: break
                }
            }
            seen = h.sent.count
        }
        for i in 0..<Int(3600 / every) {
            let conn = visit(h, i); note()
            if mainArrives { h.text("en", conn: conn); note() }
            for _ in 0..<Int(every) { h.advance(1); h.playing(true, conn: conn); note() }
        }
        return out
    }

    @Test(arguments: [3.0, 30.0]) func reloadingForAnHour(_ every: Double) {
        let r = hour(Harness.main, every: every) { h, i in h.load(newPage: i > 0); return h.conn }
        #expect(busiest(r.main) == Self.cap)
        #expect(r.main.last! > 1000 + 3000) // never locked out for good
    }

    @Test func reloadingForAnHourWithASecondLine() {
        let r = hour(Harness.both, every: 30, mainArrives: true) { h, i in h.load(newPage: i > 0); return h.conn }
        #expect(busiest(r.main) == Self.cap)
        #expect(busiest(r.second) == Self.cap)
    }

    @Test func reconnectingForAnHour() {
        let r = hour(Harness.main, every: 30) { h, i in
            if i > 0 { h.model.disconnected(100 + i - 1) }
            h.load(conn: 100 + i); return 100 + i
        }
        #expect(busiest(r.main) == Self.cap)
    }

    @Test func reloadingForAnHourWithDefaultSettings() {
        let r = hour([:], every: 10) { h, i in h.load(nil, newPage: i > 0); return h.conn }
        #expect(busiest(r.connect) == Self.cap)
    }

    /// Two tabs of one video, reloaded and switched to in turn, share the video's cap.
    @Test func switchingAndReloadingForAnHourWithDefaultSettings() {
        let r = hour([:], every: 5) { h, i in
            let tab = i % 2 + 1
            h.load(nil, tab: tab, newPage: i > 1); h.model.pin(TabKey(conn: h.conn, tab: tab))
            return h.conn
        }
        #expect(busiest(r.connect) == Self.cap)
    }

    /// The cap is on what the app asks for by itself; the user's own pick always goes out.
    @Test func theUsersPickIsNotCapped() {
        let h = Harness(prefs: Harness.main); defer { h.tearDown() }
        for i in 0..<30 { h.load(newPage: i > 0); h.advance(3) }
        let before = h.picks.count
        #expect(before == Self.cap)
        h.model.selectCaptions("ko")
        #expect(h.picks.count == before + 1)
    }

    /// Changing the languages is the user's doing too: it applies at once, and is capped again after that.
    @Test func newLanguagesApplyAtTheCap() {
        let h = Harness(prefs: ["preferredCaptionLanguages": ["en"]]); defer { h.tearDown() }
        for i in 0..<30 { h.load(newPage: i > 0); h.advance(3) }
        #expect(h.picks.count == Self.cap)
        h.model.setPreferredCaptionLanguages(["ko"])
        #expect(h.picks.count == Self.cap + 1)
        #expect(h.picks.last == "1:ko")
        for _ in 0..<30 { h.load(newPage: true); h.advance(3) }
        #expect(h.picks.count == 2 * Self.cap)
    }

    @Test func automaticSecondLineAppliesAtTheCap() {
        let h = Harness(prefs: ["preferredCaptionLanguages": ["ko", "en"], "captionTrack2": "ja"]); defer { h.tearDown() }
        for i in 0..<30 { h.load(nil, newPage: i > 0); h.tracks(["en", "ja", "ko:asr"]); h.text("en"); h.advance(3) }
        #expect(h.picks.filter { $0 == "2:ja" }.count == Self.cap)
        h.model.selectAutomaticSecondary()
        #expect(h.picks.last == "2:ko:asr")
    }

    /// Other videos are not affected by one that ran into the cap.
    @Test func anotherVideoStillAsks() {
        let h = Harness(prefs: Harness.main); defer { h.tearDown() }
        for i in 0..<30 { h.load(newPage: i > 0); h.advance(3) }
        h.load(["en", "ko"], "v2")
        #expect(h.picks.count == Self.cap + 1)
    }
}
