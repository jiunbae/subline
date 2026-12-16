import Foundation
import Testing
@testable import Subline

/// The harness's preferences stay in memory: nothing a test writes reaches the process's standard
/// defaults or a plist in ~/Library/Preferences, and one test's values never show up in the next.
@Suite(.serialized) @MainActor
struct PreferencesIsolation {
    /// Every preference PlayerModel writes.
    static let keys = ["layout", "style", "clearContrast", "opacity", "autoCaptions", "showNextLine",
                       "syncOffsets", "captionTrack", "captionTrack2", "preferredCaptionLanguages"]

    static func standardSnapshot() -> [String: String] {
        var out: [String: String] = [:]
        for k in keys { out[k] = UserDefaults.standard.object(forKey: k).map { "\($0)" } ?? "-" }
        return out
    }

    @Test func modelWritesStayInTheHarness() {
        let before = Self.standardSnapshot()
        let h = Harness(); defer { h.tearDown() }
        h.play(["en", "ja"])
        let m = h.model!
        m.layout = OverlayLayout.allCases.first { $0 != m.layout }!
        m.style = OverlayStyle.allCases.first { $0 != m.style }!
        m.clearContrast = ClearContrast.allCases.first { $0 != m.clearContrast }!
        m.opacity = 0.42
        m.autoCaptions = false
        m.showNextLine = false
        m.captionOffset = 1.5
        m.preferredCaptionID = "ja"
        m.preferredSecondaryID = "en"
        m.setPreferredCaptionLanguages(["ko"])

        #expect(h.defaults.string(forKey: "layout") == m.layout.rawValue)
        #expect(h.defaults.string(forKey: "style") == m.style.rawValue)
        #expect(h.defaults.string(forKey: "clearContrast") == m.clearContrast.rawValue)
        #expect(h.defaults.object(forKey: "opacity") as? Double == 0.42)
        #expect(h.defaults.object(forKey: "autoCaptions") as? Bool == false)
        #expect(h.defaults.object(forKey: "showNextLine") as? Bool == false) // stored, not just absent
        #expect((h.defaults.dictionary(forKey: "syncOffsets") as? [String: Double])?["yt:v1"] == 1.5)
        #expect(h.defaults.string(forKey: "captionTrack") == "ja")
        #expect(h.defaults.string(forKey: "captionTrack2") == "en")
        #expect(h.defaults.stringArray(forKey: "preferredCaptionLanguages") == ["ko"])
        #expect(Self.standardSnapshot() == before)
    }

    @Test func nextHarnessStartsEmpty() {
        let first = Harness()
        for k in Self.keys { first.defaults.set("left over", forKey: k) }
        first.tearDown()
        let h = Harness(); defer { h.tearDown() }
        for k in Self.keys { #expect(h.defaults.object(forKey: k) == nil, "\(k)") }
        h.defaults.set("x", forKey: "captionTrack")
        h.defaults.removeObject(forKey: "captionTrack")
        #expect(h.defaults.string(forKey: "captionTrack") == nil)
    }
}
