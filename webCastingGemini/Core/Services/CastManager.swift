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
    
    func castVideo(_ video: DetectedVideo) {
        stopCasting()
        let playbackURL = CastingManager.shared.useRelay ? VideoProxyServer.shared.proxiedURL(for: video) : video.url
        self.currentVideoURL = playbackURL
        title = video.title.isEmpty ? "正在播放" : video.title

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
        // Monitor status
        self.player?.addObserver(self, forKeyPath: "currentItem.status", options: [.new, .initial], context: nil)
        self.player?.addObserver(self, forKeyPath: "currentItem.error", options: [.new, .initial], context: nil)

        self.player?.play()
        waiting = true
        self.isCasting = true

        self.updateNowPlayingInfo(title: video.title.isEmpty ? "Casting Video" : video.title, url: playbackURL)
        thisStartTimer()
    }

    /// Back-compat shim for any existing call sites that pass a bare URL.
    func castVideo(url: URL) {
        let video = DetectedVideo(title: "Casting Video", url: url, quality: "Auto", isPreferred: false)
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

    // KVO for debugging
    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey : Any]?, context: UnsafeMutableRawPointer?) {
        if keyPath == "currentItem.status" {
            if let status = player?.currentItem?.status {
                if status == .failed {
                    print("CastManager Debug: PlayerItem Failed: \(String(describing: player?.currentItem?.error))")
                    if let errorLog = player?.currentItem?.errorLog() {
                         print("CastManager Debug: Error Log: \(errorLog)")
                    }
                } else if status == .readyToPlay {
                    print("CastManager Debug: Ready To Play")
                }
            }
        } else if keyPath == "currentItem.error" {
             if let error = player?.currentItem?.error {
                 print("CastManager Debug: Error Observed: \(error)")
             }
        }
    }
    
    func stopCasting() {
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
        player?.removeObserver(self, forKeyPath: "currentItem.status")
        player?.removeObserver(self, forKeyPath: "currentItem.error")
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
        issue = currentItem.status == .failed ? "无法播放，请更换视频源" : nil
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
