import Foundation
import Combine
import WebKit

class BrowserViewModel: ObservableObject {
    // MARK: - State (Published to SwiftUI)
    @Published var currentURLString: String = ""
    @Published var pageTitle: String = ""
    @Published var estimatedProgress: Double = 0.0
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    
    // Video Detection
    @Published var detectedVideos: [DetectedVideo] = []
    
    // MARK: - Actions (Commands to WebView)
    // We use a PassthroughSubject to send one-time commands to the ViewController
    enum BrowserAction {
        case load(URL)
        case goBack
        case goForward
        case reload
        case stop
        case pausePageMedia
    }
    
    let actionSubject = PassthroughSubject<BrowserAction, Never>()
    
    // MARK: - Intents
    
    @Published var failure: String?

    static func address(for input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        let explicit = lower.hasPrefix("http://") || lower.hasPrefix("https://")
        if !explicit && (text.contains("://") || lower.hasPrefix("javascript:") || lower.hasPrefix("data:")) { return nil }
        if explicit || (!text.contains(where: { $0.isWhitespace }) && (text.contains(".") || lower.hasPrefix("localhost"))) {
            guard let url = URL(string: explicit ? text : "https://" + text), url.host?.isEmpty == false else { return nil }
            return url
        }
        var search = URLComponents(string: "https://www.google.com/search")
        search?.queryItems = [URLQueryItem(name: "q", value: text)]
        let encoded = search?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        search?.percentEncodedQuery = encoded
        return search?.url
    }

    func loadURL(_ string: String) {
        guard let url = Self.address(for: string) else { return }
        actionSubject.send(.load(url))
    }

    func goBack() { actionSubject.send(.goBack) }
    func goForward() { actionSubject.send(.goForward) }
    func reload() { actionSubject.send(.reload) }
    
    // MARK: - Ingestion (Called by ViewController)
    
    func urlDidChange(_ url: URL?) {
        guard let url = url else { return }
        if self.currentURLString != url.absoluteString {
            self.currentURLString = url.absoluteString
        }
    }
    
    // Called when navigation completes (from VC)
    // Called when navigation starts (from VC)
    private(set) var generation = UUID()

    private(set) var currentEpisode = ""
    private var probes: [UUID: Task<Void, Never>] = [:]
    /// Page playback positions. Not published: they change every second.
    private var positions: [URL: Double] = [:]

    func changeEpisode(_ episode: String) {
        generation = UUID()
        probes.values.forEach { $0.cancel() }
        probes.removeAll()
        detectedVideos.removeAll()
        positions.removeAll()
        currentEpisode = episode
    }

    func updateContext(title: String, episode: String) {
        currentEpisode = episode
        for i in detectedVideos.indices where detectedVideos[i].primary && !detectedVideos[i].superseded && !detectedVideos[i].likelyAd {
            if !title.isEmpty { detectedVideos[i].title = title }
            if detectedVideos[i].episode.isEmpty { detectedVideos[i].episode = episode }
        }
    }

    func didStartNavigation() {
        failure = nil
        changeEpisode("")
        isLoading = true
    }
    
    // Called when navigation completes (from VC)
    func didFinishLoading() {
        // We previously saved history here, but now we only save when casting starts.
    }
    
    func addDetectedVideo(_ incoming: DetectedVideo) {
        var video = incoming
        if video.primary && !video.likelyAd && video.episode.isEmpty { video.episode = currentEpisode }
        if video.primary && !video.playerID.isEmpty && !video.likelyAd {
            for i in detectedVideos.indices where detectedVideos[i].playerID == video.playerID && detectedVideos[i].url != video.url {
                detectedVideos[i].superseded = true
            }
        }
        if let index = detectedVideos.firstIndex(where: { $0.url == video.url }) {
            var existing = detectedVideos[index]
            if video.primary || video.playing {
                existing.primary = existing.primary || video.primary
                existing.playing = video.playing
                existing.superseded = false
                existing.title = video.title
                existing.playerID = video.playerID
                if !video.episode.isEmpty { existing.episode = video.episode }
                existing.observedDuration = video.observedDuration ?? existing.observedDuration
                detectedVideos[index] = existing
                resort()
            }
            return
        }
        detectedVideos.insert(video, at: 0)
        resort()
        if !video.likelyAd && video.metadata == nil { probeMetadata(for: video) }
    }

    func recordPosition(_ seconds: Double, for url: URL) {
        guard (0...8640000).contains(seconds), positions[url] != nil || positions.count < 100 else { return }
        positions[url] = seconds
    }

    /// Where casting should begin. A video that has barely started or is about
    /// to end plays from the beginning.
    func startTime(for video: DetectedVideo) -> Double {
        guard let position = positions[video.url], position >= 5 else { return 0 }
        if let duration = video.duration, position > duration - 10 { return 0 }
        return position
    }

    private func probeMetadata(for video: DetectedVideo) {
        probes[video.id] = Task { [weak self] in
            let meta = await VideoProber.shared.probe(video)
            guard !Task.isCancelled, let self else { return }
            probes[video.id] = nil
            guard let i = detectedVideos.firstIndex(where: { $0.id == video.id }) else { return }
            detectedVideos[i].metadata = meta
            resort()
        }
    }

    private func resort() {
        detectedVideos.sort { a, b in
            if a.rank != b.rank { return a.rank > b.rank }
            if a.duration != b.duration { return (a.duration ?? -1) > (b.duration ?? -1) }
            return a.isPreferred && !b.isPreferred
        }
    }
}
