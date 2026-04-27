import Foundation
import AVKit
import Combine

import MediaPlayer
import WebKit

class CastManager: NSObject, ObservableObject {
    static let shared = CastManager()
    
    @Published var isCasting: Bool = false
    @Published var currentVideoURL: URL?
    @Published var player: AVPlayer?
    
    override init() {
        super.init()
        setupRemoteCommands()
    }
    
    func castVideo(_ video: DetectedVideo) {
        // If the source needs a Referer/UA, route through the local proxy
        // so the AirPlay receiver (or AVPlayer itself) gets a hostname it can fetch.
        let playbackURL = VideoProxyServer.shared.proxiedURL(for: video)
        print("CastManager: Casting \(video.url) via \(playbackURL)")
        self.currentVideoURL = playbackURL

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
        
        // Monitor status
        self.player?.addObserver(self, forKeyPath: "currentItem.status", options: [.new, .initial], context: nil)
        self.player?.addObserver(self, forKeyPath: "currentItem.error", options: [.new, .initial], context: nil)

        self.player?.play()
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
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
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
        guard let player = player, let currentItem = player.currentItem else { return }
        
        var nowPlayingInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [String: Any]()
        
        let duration = currentItem.duration.seconds
        let currentTime = player.currentTime().seconds
        
        if !duration.isNaN {
            nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration
        }
        nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = player.rate
        
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
    }
}
