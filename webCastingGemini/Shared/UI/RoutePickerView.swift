import SwiftUI
import AVKit

struct RoutePickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.activeTintColor = .systemBlue
        view.tintColor = .white
        view.backgroundColor = .clear
        
        // CRITICAL: Prioritize video devices (Apple TV) over audio-only (HomePod)
        view.prioritizesVideoDevices = true
        
        return view
    }
    
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        // No updates needed
    }
}
