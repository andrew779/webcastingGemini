import SwiftUI
import AVKit

struct HiddenPlayerView: UIViewControllerRepresentable {
    var player: AVPlayer
    
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = false // Hide native controls
        controller.videoGravity = .resizeAspect // Maintain aspect ratio
        
        // Critical for Mac AirPlay:
        // Ensure the view is fully opaque and part of the hierarchy
        controller.view.backgroundColor = .black
        controller.view.alpha = 1.0 
        
        return controller
    }
    
    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player != player {
            uiViewController.player = player
        }
    }
}
