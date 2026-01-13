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
    
    func cast(videoURL: URL, title: String = "") {
        guard let device = connectedDevice else { return }
        
        self.currentMediaURL = videoURL
        self.isCasting = true
        
        // Optimistic UI
        self.connectedDevice?.state = .connecting
        
        dlnaService.loadMedia(url: videoURL, to: device) { [weak self] success in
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
