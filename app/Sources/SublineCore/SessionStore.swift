import Foundation

public struct TabKey: Hashable, Sendable, CustomStringConvertible {
    public let conn: Int
    public let tab: Int
    public init(conn: Int, tab: Int) { self.conn = conn; self.tab = tab }
    public var description: String { "\(conn):\(tab)" }
}

public struct TabState: Sendable, Equatable {
    public let key: TabKey
    public var track: TrackInfo?
    public var clock: PlaybackClock?
    public var cueSet: CueSet?
    public var timeline: CueTimeline = .empty
    /// Secondary caption track shown under the main text.
    public var secondaryCueSet: CueSet?
    public var secondaryTimeline: CueTimeline = .empty
    public var liveCaption: String?
    public var captionTracks: [CaptionTrack] = []
    public var translations: [CaptionTrack] = []
    /// True once the extension reported the track list for this video (it may be empty: no captions).
    public var captionTracksKnown = false
    public var lastSeq: Int = Int.min
    public var lastActivity: Double = 0
    public var startedAt: Double = 0 // last paused→playing transition
    /// Goes up when the tab starts over: another video, or the page was reloaded.
    public var visit = 0
    /// True once this visit's page reported its playback. Until then `clock` is from before a reload.
    public var clockKnown = false

    public var isPlaying: Bool { clock.map { !$0.paused } ?? false }
    /// Playing, by this page's own word: a page that is still loading can't answer a caption request.
    public var canAsk: Bool { isPlaying && clockKnown }
}

/// Pure state machine for all known tabs across host connections.
public struct SessionStore: Sendable {
    public private(set) var tabs: [TabKey: TabState] = [:]
    public var pinned: TabKey?
    /// Extension version reported in `hello`, per host connection.
    public private(set) var extensionVersions: [Int: String] = [:]

    public init() {}

    /// Applies a message. Returns true when observable state changed.
    @discardableResult
    public mutating func apply(_ msg: Incoming, conn: Int, now: Double) -> Bool {
        switch msg {
        case let .hello(ext):
            if let ext { extensionVersions[conn] = ext }
            // New extension session on this connection: seq restarts.
            for k in tabs.keys where k.conn == conn { tabs[k]?.lastSeq = Int.min }
            return false
        case .unknown:
            return false
        case let .gone(tab):
            let k = TabKey(conn: conn, tab: tab)
            if pinned == k { pinned = nil }
            return tabs.removeValue(forKey: k) != nil
        case let .track(tab, seq, info):
            return mutate(TabKey(conn: conn, tab: tab), seq: seq, now: now) { s in
                if s.track?.videoId != info.videoId || info.newPage == true {
                    s.visit += 1
                    s.clockKnown = false
                    // A reloaded page sends its text again, but not this.
                    s.liveCaption = nil
                    // It sends its track list again once its player is ready.
                    s.captionTracks = []; s.translations = []; s.captionTracksKnown = false
                }
                if s.track?.videoId != info.videoId {
                    // New video: nothing from the previous one may leak (clock, cues, captions).
                    s.cueSet = nil; s.timeline = .empty
                    s.secondaryCueSet = nil; s.secondaryTimeline = .empty
                    s.clock = nil; s.startedAt = 0
                }
                s.track = info
                s.track?.newPage = nil // about this message, not the track
                if let d = info.duration { s.clock?.duration = d }
            }
        case let .clock(tab, seq, c):
            return mutate(TabKey(conn: conn, tab: tab), seq: seq, now: now, videoId: c.videoId) { s in
                let wasPlaying = s.isPlaying
                s.clock = PlaybackClock(t: c.t, rate: c.rate, paused: c.paused,
                                        buffering: c.buffering ?? false, anchor: now,
                                        duration: s.track?.duration)
                s.clockKnown = true
                if !c.paused && !wasPlaying { s.startedAt = now }
            }
        case let .cues(tab, seq, incomingSet):
            return mutate(TabKey(conn: conn, tab: tab), seq: seq, now: now, videoId: incomingSet.videoId) { s in
                var set = incomingSet
                if set.source == "yt-captions" {
                    for index in set.cues.indices {
                        let text = set.cues[index].text
                        let flattened = Self.flattenCaption(text)
                        if flattened != text { set.cues[index].text = flattened }
                    }
                }
                if set.isSecondary {
                    // The page clearing its own sub track must not remove a line made on this Mac.
                    if set.cues.isEmpty, let cur = s.secondaryCueSet, cur.trackID?.hasPrefix("@") == true,
                       !(set.source == "derived" || set.trackID?.hasPrefix("@") == true) { return }
                    s.secondaryCueSet = set.cues.isEmpty ? nil : set
                    s.secondaryTimeline = set.cues.isEmpty ? .empty : CueTimeline(cues: set.cues, synced: set.synced)
                } else {
                    // Lyrics the app found (LRCLIB) outrank the page's empty or unsynced placeholder.
                    if let cur = s.cueSet, cur.source == "lrclib", cur.videoId == set.videoId, set.source != "lrclib",
                       !cur.cues.isEmpty, set.cues.isEmpty || !set.synced { return }
                    s.cueSet = set
                    s.timeline = CueTimeline(cues: set.cues, synced: set.synced)
                }
            }
        case let .captionTracks(tab, seq, list):
            return mutate(TabKey(conn: conn, tab: tab), seq: seq, now: now, videoId: list.videoId) { s in
                s.captionTracks = Array(list.tracks.prefix(200))
                s.translations = Array((list.translations ?? []).prefix(200))
                s.captionTracksKnown = true
            }
        case let .liveCaption(tab, seq, lc):
            return mutate(TabKey(conn: conn, tab: tab), seq: seq, now: now, videoId: lc.videoId) { s in
                s.liveCaption = lc.text.isEmpty ? nil : Self.flattenCaption(lc.text)
            }
        }
    }

    /// Let the overlay wrap a caption to its available width.
    private static func flattenCaption(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: " ")
    }

    /// Applies `f` if `seq` is fresh and, for per-video messages, `videoId` matches the current track.
    private mutating func mutate(_ k: TabKey, seq: Int?, now: Double, videoId: String? = nil,
                                 _ f: (inout TabState) -> Void) -> Bool {
        var s = tabs[k] ?? TabState(key: k)
        if let videoId, let current = s.track?.videoId, current != videoId { return false }
        if let seq {
            guard seq > s.lastSeq else { return false }
            s.lastSeq = seq
        }
        let before = s
        f(&s)
        s.lastActivity = now
        tabs[k] = s
        // Clock-only ticks always "change" (anchor moves); callers can diff further.
        return s != before
    }

    public mutating func removeConnection(_ conn: Int) {
        tabs = tabs.filter { $0.key.conn != conn }
        if pinned?.conn == conn { pinned = nil }
        extensionVersions[conn] = nil
    }

    /// Pinned tab, else most recently started playing tab, else most recently active tab.
    public var activeKey: TabKey? {
        if let p = pinned, tabs[p] != nil { return p }
        let withTrack = tabs.values.filter { $0.track != nil }
        if let playing = withTrack.filter(\.isPlaying).max(by: { $0.startedAt < $1.startedAt }) {
            return playing.key
        }
        return withTrack.max(by: { $0.lastActivity < $1.lastActivity })?.key
    }

    public var active: TabState? { activeKey.flatMap { tabs[$0] } }
}
