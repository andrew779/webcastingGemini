import Foundation

struct DetectedVideo: Identifiable, Hashable {
    let id = UUID()
    static func blocked(_ url: URL) -> Bool {
        url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) == "s1-a1.global-cdn.me"
    }

    var title: String
    var episode = ""
    var playerID = ""
    var playing = false
    var likelyAd = false
    var superseded = false
    var observedDuration: Double?
    /// Where the page player was when casting was requested, in seconds.
    var startTime = 0.0

    var duration: Double? { observedDuration ?? metadata?.duration }
    var shortClip: Bool { duration.map { $0 > 0 && $0 < 60 } ?? false }
    var displayTitle: String {
        guard !episode.isEmpty, !title.localizedCaseInsensitiveContains(episode) else { return title }
        return episode + " · " + title
    }

    var timeLabel: String? {
        if let observedDuration { return VideoMetadata(duration: observedDuration).displayDuration }
        return metadata?.displayDuration
    }

    var sourceLabel: String {
        if likelyAd { return String(localized: "Possible ad") }
        if superseded { return String(localized: "Previous source") }
        if shortClip { return String(localized: "Short clip") }
        if primary && playing { return String(localized: "Playing on page") }
        if primary { return String(localized: "Main player") }
        return String(localized: "Unconfirmed source")
    }

    var rank: Int {
        if superseded || likelyAd { return 0 }
        if shortClip { return 1 }
        if primary && playing { return 6 }
        if primary { return 5 }
        if playing { return 4 }
        if let duration, duration >= 60 { return 3 }
        return 2
    }
    let url: URL
    let quality: String // e.g., "1080p", "HLS"
    let isPreferred: Bool
    let referer: String?
    let userAgent: String?
    var primary = false
    var metadata: VideoMetadata?

    init(title: String,
         url: URL,
         quality: String,
         isPreferred: Bool,
         referer: String? = nil,
         userAgent: String? = nil,
         metadata: VideoMetadata? = nil) {
        self.title = title
        self.url = url
        self.quality = quality
        self.isPreferred = isPreferred
        self.referer = referer
        self.userAgent = userAgent
        self.metadata = metadata
    }
}

extension Array where Element == DetectedVideo {
    // The picker always offers the full list separately. Never auto-cast.
    var featured: Self {
        guard let best = filter({ !$0.likelyAd && !$0.superseded }).max(by: { $0.rank < $1.rank }),
              !best.shortClip else { return [] }
        return [best]
    }
}
