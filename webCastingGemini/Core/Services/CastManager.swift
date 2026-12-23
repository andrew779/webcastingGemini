import Foundation
import AVKit
import Combine

import MediaPlayer
import WebKit

class CastManager: NSObject, ObservableObject {
    static let shared = CastManager()
    
    @Published private(set) var running = false
    @Published private(set) var waiting = false
    @Published private(set) var seekable = false
    @Published private(set) var elapsed = 0.0
    @Published private(set) var total = 0.0
    @Published private(set) var title = ""
    @Published private(set) var issue: String?
    @Published var externalPlayback = false
    @Published private(set) var airPlayOutput: String?
    private func refreshOutput() {
        let output = AVAudioSession.sharedInstance().currentRoute.outputs.first { $0.portType == .airPlay }
        if airPlayOutput != output?.portName { airPlayOutput = output?.portName }
    }

    private var routeObservation: NSKeyValueObservation?
    private var playbackTimer: Timer?
    @Published var isCasting: Bool = false
    @Published var currentVideoURL: URL?
    @Published var player: AVPlayer?
    
    override init() {
        super.init()
        setupRemoteCommands()
    }
    
    private var preparing: Task<Void, Never>?

    func castVideo(_ video: DetectedVideo) {
        stopCasting()
        guard CastingManager.shared.useRelay else { startPlayer(video, video.url); return }
        preparing = Task {
            do {
                let url = try await VideoProxyServer.shared.proxiedURL(for: video)
                guard !Task.isCancelled else { return }
                startPlayer(video, url)
            } catch {
                if !Task.isCancelled {
                    CastingManager.shared.error = String(localized: "Relay unavailable. Check Wi-Fi or turn off relay.")
                }
            }
        }
    }

    private func startPlayer(_ video: DetectedVideo, _ playbackURL: URL) {
        self.currentVideoURL = playbackURL
        title = video.displayTitle.isEmpty ? String(localized: "Now playing") : video.displayTitle

        // Ensure Audio Session is set
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("CastManager: Failed to set audio session: \(error)")
        }

        let playerItem = AVPlayerItem(url: playbackURL)
        
        self.player = AVPlayer(playerItem: playerItem)
        self.player?.allowsExternalPlayback = true
        self.player?.preventsDisplaySleepDuringVideoPlayback = true
        
        routeObservation = player?.observe(\.isExternalPlaybackActive, options: [.initial, .new]) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                guard self?.player === player else { return }
                self?.externalPlayback = player.isExternalPlaybackActive
            }
        }

        if video.startTime > 0 {
            player?.seek(to: CMTime(seconds: video.startTime, preferredTimescale: 600))
        }
        self.player?.play()
        waiting = true
        self.isCasting = true

        self.updateNowPlayingInfo(title: video.displayTitle.isEmpty ? String(localized: "Now playing") : video.displayTitle, url: playbackURL)
        thisStartTimer()
    }

    /// Back-compat shim for any existing call sites that pass a bare URL.
    func castVideo(url: URL) {
        let video = DetectedVideo(title: String(localized: "Now playing"), url: url, quality: "Auto", isPreferred: false)
        castVideo(video)
    }
    
    private func thisStartTimer() {
        playbackTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self = self, self.isCasting else {
                timer.invalidate()
                return
            }
            self.updatePlaybackState()
        }
    }

    func stopCasting() {
        preparing?.cancel()
        preparing = nil
        running = false
        waiting = false
        elapsed = 0
        total = 0
        seekable = false
        issue = nil
        playbackTimer?.invalidate()
        routeObservation = nil
        externalPlayback = false
        airPlayOutput = nil
        self.player?.pause()
        self.player = nil
        self.isCasting = false
        self.currentVideoURL = nil
        
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
    
    // MARK: - Remote Commands (Lock Screen)
    
    private func setupRemoteCommands() {
        let commandCenter = MPRemoteCommandCenter.shared()
        
        commandCenter.playCommand.addTarget { [weak self] _ in
            self?.player?.play()
            return .success
        }
        
        commandCenter.pauseCommand.addTarget { [weak self] _ in
            self?.player?.pause()
            return .success
        }
        
        commandCenter.stopCommand.addTarget { [weak self] _ in
            self?.stopCasting()
            return .success
        }
        
        // Seek Backward (-15s)
        commandCenter.skipBackwardCommand.preferredIntervals = [15]
        commandCenter.skipBackwardCommand.addTarget { [weak self] event in
            guard let self = self, let player = self.player else { return .commandFailed }
            let newTime = player.currentTime() - CMTime(seconds: 15, preferredTimescale: 1)
            player.seek(to: newTime)
            return .success
        }
        
        // Seek Forward (+15s)
        commandCenter.skipForwardCommand.preferredIntervals = [15]
        commandCenter.skipForwardCommand.addTarget { [weak self] event in
            guard let self = self, let player = self.player else { return .commandFailed }
            let newTime = player.currentTime() + CMTime(seconds: 15, preferredTimescale: 1)
            player.seek(to: newTime)
            return .success
        }
        
        // Scrubber (Bar)
        commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let self = self, let player = self.player else { return .commandFailed }
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            
            player.seek(to: CMTime(seconds: positionEvent.positionTime, preferredTimescale: 1))
            return .success
        }
    }
    
    private func updateNowPlayingInfo(title: String, url: URL) {
        var nowPlayingInfo = [String: Any]()
        nowPlayingInfo[MPMediaItemPropertyTitle] = title
        // In a real app, you'd fetch metadata or thumbnail
        nowPlayingInfo[MPMediaItemPropertyArtist] = url.host
        
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
    }
    
    // Call this periodically or when state changes
    func updatePlaybackState() {
        refreshOutput()
        guard let player = player, let currentItem = player.currentItem else { return }
        
        var nowPlayingInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [String: Any]()
        
        let duration = currentItem.duration.seconds
        let currentTime = player.currentTime().seconds
        
        running = player.rate > 0
        waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        issue = currentItem.status == .failed ? String(localized: "Can’t play this video. Try another source.") : nil
        total = duration.isFinite && duration > 0 && duration < 1e9 ? duration : 0
        elapsed = currentTime.isFinite && currentTime >= 0 && currentTime < 1e9 ? currentTime : 0
        seekable = total > 0 && !currentItem.seekableTimeRanges.isEmpty
        if total > 0 {
            nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration
        }
        nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = player.rate
        
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
    }
}
