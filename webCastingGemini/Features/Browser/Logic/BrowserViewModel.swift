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
        // Avoid duplicates
        if !detectedVideos.contains(where: { $0.url == video.url }) {
            // Prepend new videos so the latest ones appear at the top
            detectedVideos.insert(video, at: 0)
        }
    }
}
