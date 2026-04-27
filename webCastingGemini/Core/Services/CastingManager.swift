import Foundation
import Combine

class CastingManager: ObservableObject {
    static let shared = CastingManager()
    
    @Published var discoveredDevices: [CastDevice] = []
    @Published var connectedDevice: CastDevice?
    @Published var isScanning = false
    @Published var isCasting = false
    
    // Playback State
    @Published var isPlaying = false
    @Published var currentMediaURL: URL?
    
    private var cancellables = Set<AnyCancellable>()
    private let dlnaService = DLNAService.shared
    
    private init() {
        setupBindings()
    }
    
    private func setupBindings() {
        dlnaService.$discoveredDevices
            .receive(on: RunLoop.main)
            .assign(to: \.discoveredDevices, on: self)
            .store(in: &cancellables)
    }
    
    // MARK: - Discovery
    
    func startScanning() {
        isScanning = true
        dlnaService.startDiscovery()
    }
    
    func stopScanning() {
        isScanning = false
        dlnaService.stopDiscovery()
    }
    
    // MARK: - Session
    
    func connect(to device: CastDevice) {
        // DLNA is stateless, but we simulate a connection 
        // by setting it as the active target.
        self.connectedDevice = device
        self.connectedDevice?.state = .connected
        // Stop scanning to save battery/network
        // stopScanning() 
    }
    
    func disconnect() {
        self.connectedDevice = nil
        self.isCasting = false
        // Ideally send Stop command
        stop()
    }
    
    // MARK: - Playback Control
    
    func cast(_ video: DetectedVideo) {
        guard let device = connectedDevice else { return }

        // Always go through the proxy when we captured headers, so the TV
        // receives the manifest with a hostname it can reach (and segments
        // get fetched with the original Referer).
        let playbackURL = VideoProxyServer.shared.proxiedURL(for: video)
        self.currentMediaURL = playbackURL
        self.isCasting = true

        // Optimistic UI
        self.connectedDevice?.state = .connecting

        dlnaService.loadMedia(url: playbackURL, to: device) { [weak self] success in
            DispatchQueue.main.async {
                if success {
                    self?.connectedDevice?.state = .playing
                    self?.isPlaying = true
                } else {
                    self?.connectedDevice?.state = .connected
                    self?.isCasting = false // Failed
                }
            }
        }
    }

    /// Back-compat shim for any existing call sites that still pass a bare URL.
    func cast(videoURL: URL, title: String = "") {
        let video = DetectedVideo(title: title, url: videoURL, quality: "Auto", isPreferred: false)
        cast(video)
    }
    
    func play() {
        guard let device = connectedDevice else { return }
        dlnaService.sendAction(.play, to: device) { [weak self] success in
            if success {
                DispatchQueue.main.async { self?.isPlaying = true }
            }
        }
    }
    
    func pause() {
        guard let device = connectedDevice else { return }
        dlnaService.sendAction(.pause, to: device) { [weak self] success in
            if success {
                DispatchQueue.main.async { self?.isPlaying = false }
            }
        }
    }
    
    func stop() {
        guard let device = connectedDevice else { return }
        dlnaService.sendAction(.stop, to: device) { [weak self] success in
            if success {
                DispatchQueue.main.async {
                     self?.isPlaying = false
                     self?.isCasting = false
                }
            }
        }
    }
}
