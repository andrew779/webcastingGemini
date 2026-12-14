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

    func didStartNavigation() {
        failure = nil
        generation = UUID()
        isLoading = true
        // Clear detected videos from previous session/page
        detectedVideos.removeAll()
    }
    
    // Called when navigation completes (from VC)
    func didFinishLoading() {
        // We previously saved history here, but now we only save when casting starts.
    }
    
    func addDetectedVideo(_ video: DetectedVideo) {
        if let index = detectedVideos.firstIndex(where: { $0.url == video.url }) {
            if video.primary && !detectedVideos[index].primary {
                detectedVideos[index].primary = true
                resort()
            }
            return
        }
        detectedVideos.insert(video, at: 0)
        resort()
        probeMetadata(for: video)
    }

    private func probeMetadata(for video: DetectedVideo) {
        Task { [weak self] in
            let meta = await VideoProber.shared.probe(video)
            await MainActor.run { self?.applyMetadata(meta, to: video.id) }
        }
    }

    private func applyMetadata(_ metadata: VideoMetadata, to id: UUID) {
        guard let i = detectedVideos.firstIndex(where: { $0.id == id }) else { return }
        var updated = detectedVideos[i]
        updated.metadata = metadata
        detectedVideos[i] = updated
        resort()
    }

    private func resort() {
        detectedVideos.sort { a, b in
            let da = a.metadata?.duration ?? -1
            let db = b.metadata?.duration ?? -1
            let shortA = da >= 0 && da < 60
            let shortB = db >= 0 && db < 60
            if shortA != shortB { return !shortA }
            if a.primary != b.primary { return a.primary }
            if da != db { return da > db }
            return a.isPreferred && !b.isPreferred
        }
    }
}
