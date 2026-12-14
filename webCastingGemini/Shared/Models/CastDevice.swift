import Foundation

enum CastDeviceType: String, Codable {
    case dlna
    case chromecast
    case airplay // If we wrap airplay
}

struct CastDevice: Identifiable, Hashable, Codable {
    var id: String { uuid } // Unique ID (USN for DLNA)
    let uuid: String
    let name: String
    let modelName: String
    let host: String // IP Address
    let port: Int
    let type: CastDeviceType
    
    // DLNA Specifics
    let location: String? // Full URL to device description
    let controlURL: String? // AVTransport Control URL
    var transportService = "urn:schemas-upnp-org:service:AVTransport:1"
    
    // UI Helper
    var state: CastState = .disconnected
}

enum CastState: String, Codable {
    case disconnected
    case connecting
    case connected
    case playing
    case paused
    case buffering
}
