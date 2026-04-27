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
    }
    
    let actionSubject = PassthroughSubject<BrowserAction, Never>()
    
    // MARK: - Intents
    
    func loadURL(_ string: String) {
        // Basic normalization
        var urlString = string
        if !urlString.lowercased().hasPrefix("http") {
             urlString = "https://\(urlString)"
        }
        
        if let url = URL(string: urlString) {
            actionSubject.send(.load(url))
        }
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
    func didStartNavigation() {
        isLoading = true
        // Clear detected videos from previous session/page
        detectedVideos.removeAll()
    }
    
    // Called when navigation completes (from VC)
    func didFinishLoading() {
        // We previously saved history here, but now we only save when casting starts.
    }
    
    func addDetectedVideo(_ video: DetectedVideo) {
        guard !detectedVideos.contains(where: { $0.url == video.url }) else { return }
        // Manifests (HLS/DASH) always sort above progressive/unknown — those are
        // what the user actually wants to cast. Within each tier, newest first.
        if video.isPreferred {
            if let firstNonPreferred = detectedVideos.firstIndex(where: { !$0.isPreferred }) {
                detectedVideos.insert(video, at: firstNonPreferred)
            } else {
                detectedVideos.insert(video, at: 0)
            }
        } else {
            detectedVideos.append(video)
        }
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

    /// Within each tier (preferred first), sort longer videos before shorter
    /// ones so a 33-min real video naturally floats above a 13-sec ad.
    /// Items without a duration yet keep their existing position via stable sort.
    private func resort() {
        detectedVideos.sort { a, b in
            if a.isPreferred != b.isPreferred { return a.isPreferred && !b.isPreferred }
            let da = a.metadata?.duration ?? -1
            let db = b.metadata?.duration ?? -1
            return da > db
        }
    }
}
