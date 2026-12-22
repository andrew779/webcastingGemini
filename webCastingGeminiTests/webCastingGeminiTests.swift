import Foundation
import Testing
@testable import webCastingGemini

private final class Renderer: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var commands = [String]()
    nonisolated(unsafe) private static var state = "STOPPED"
    nonisolated(unsafe) private static var time = "00:01:23"
    static func history() -> [String] { lock.withLock { commands } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var status = 200
        let xml: String
        if request.httpMethod == "GET" {
            xml = """
            <root><URLBase>http://tv.test:1234/upnp/</URLBase><device>
            <friendlyName>Living &amp; Dining</friendlyName><UDN>uuid:test</UDN>
            <serviceList><service><serviceType>Other</serviceType><controlURL>/wrong</controlURL></service>
            <service><controlURL>control</controlURL><serviceType>urn:schemas-upnp-org:service:AVTransport:2</serviceType></service>
            </serviceList></device></root>
            """
        } else {
            let header = request.value(forHTTPHeaderField: "SOAPACTION") ?? ""
            let action = String(header.dropLast().split(separator: "#").last ?? "")
            let fields = Self.lock.withLock {
                Self.commands.append(action)
                switch action {
                case "Play": Self.state = "PLAYING"
                case "Pause": Self.state = "PAUSED_PLAYBACK"
                case "Stop": Self.state = "STOPPED"
                case "Seek": Self.time = "00:10:00"
                case "GetPositionInfo": return "<RelTime>\(Self.time)</RelTime><TrackDuration>01:45:00</TrackDuration>"
                case "GetTransportInfo": return "<CurrentTransportState>\(Self.state)</CurrentTransportState>"
                case "GetCurrentTransportActions": return "<Actions>Play, Pause, Seek</Actions>"
                default: break
                }
                return ""
            }
            var result = "<u:\(action)Response xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:2\">\(fields)</u:\(action)Response>"
            if request.url?.path == "/reject" || !header.contains("AVTransport:2#") {
                status = 500
                result = "<s:Fault><detail><UPnPError><errorCode>710</errorCode></UPnPError></detail></s:Fault>"
            }
            xml = "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\"><s:Body>\(result)</s:Body></s:Envelope>"
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(xml.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
struct CastingTests {
    @Test func videoStartupTimeouts() {
        let url = URL(string: "http://tv.test/video.mp4")!
        #expect(DLNACommand.load(url).timeout == 25)
        #expect(DLNACommand.play.timeout == 25)
        for action in [DLNACommand.transport, .position, .pause, .stop, .seek(5)] {
            #expect(action.timeout == 5)
        }
    }

    @Test func discoveryAndTime() {
        #expect(DLNAService.location("HTTP/1.1 200 OK\r\nLoCaTion: http://tv.test/root.xml\r\n")?.path == "/root.xml")
        #expect(DLNAService.location("NOTIFY * HTTP/1.1\r\nLOCATION: http://tv.test/") == nil)
        #expect(DLNACommand.seconds("101:02:03.999") == 363723)
        #expect(DLNACommand.seconds("NOT_IMPLEMENTED") == nil)
        #expect(DLNACommand.seconds("00:60:00") == nil)
        #expect(DLNACommand.seek(600).arguments == "<Unit>REL_TIME</Unit><Target>00:10:00</Target>")
        let payload = DLNACommand.load(URL(string: "https://test.example/a.mp4")!, title: "A & B", duration: 100).arguments
        #expect(payload.contains("A &amp;amp; B"))
        #expect(payload.contains("http-get:*:video/mp4:*"))
        #expect(payload.contains("00:01:40"))
        #expect(DLNACommand.load(URL(string: "https://test.example/a?x=1&y=2")!).arguments.contains("x=1&amp;y=2"))
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition())
    }

    @Test func playback() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Renderer.self]
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = DLNAService(session: URLSession(configuration: config), defaults: defaults)
        let tv = try await service.describe(URL(string: "http://tv.test/desc.xml")!)
        #expect(tv.name == "Living & Dining")
        #expect(tv.controlURL == "http://tv.test:1234/upnp/control")
        let manager = CastingManager(service: service)
        manager.connect(to: tv)
        let reopened = DLNAService(session: URLSession(configuration: config), defaults: defaults)
        #expect(reopened.savedRenderer?["id"] == tv.id)
        reopened.startDiscovery()
        defer { reopened.stopDiscovery() }
        try await waitFor { reopened.discoveredDevices.first?.id == tv.id }
        reopened.forgetRenderer()
        #expect(service.savedRenderer == nil)
        manager.cast(DetectedVideo(title: "Movie", url: URL(string: "https://test.example/movie.mp4")!, quality: "MP4", isPreferred: false))
        try await waitFor { manager.isPlaying && manager.canSeek }
        #expect(manager.duration == 6300 && manager.position == 83)
        #expect(Array(Renderer.history().filter { !$0.hasPrefix("Get") }.prefix(2)) == ["SetAVTransportURI","Play"])
        manager.pause()
        try await waitFor { manager.connectedDevice?.state == .paused }
        manager.seek(600)
        try await waitFor { manager.position == 600 }
        manager.play()
        try await waitFor { manager.isPlaying }
        // A second sender should recover the control bar without loading again.
        let restored = CastingManager(service: service)
        restored.connect(to: tv)
        try await waitFor { restored.isPlaying && restored.position == 600 }
        #expect(restored.canSeek)
        #expect(Renderer.history().filter { $0 == "SetAVTransportURI" }.count == 1)
        restored.disconnect()
        try await waitFor { restored.connectedDevice == nil }
        manager.disconnect()
        try await waitFor { manager.connectedDevice == nil }
        #expect(Renderer.history().last == "Stop")
        #expect(!manager.isCasting && !manager.canSeek)
        let rejecting = CastDevice(uuid: "other", name: "TV", modelName: "", host: tv.host, port: 80,
                                   type: .dlna, location: nil, controlURL: "http://tv.test/reject")
        do {
            try await service.send(.seek(5), to: rejecting)
            Issue.record("Expected a SOAP fault")
        } catch DLNAError.fault(let code) { #expect(code == "710") }
    }
}

@MainActor
struct BrowserPresentationTests {
    @Test func addressAndSearch() throws {
        #expect(BrowserViewModel.address(for: " kubb.tv/play/abc ")?.absoluteString == "https://kubb.tv/play/abc")
        #expect(BrowserViewModel.address(for: "http://10.0.0.1:8080/")?.scheme == "http")
        #expect(BrowserViewModel.address(for: "   ") == nil)
        #expect(BrowserViewModel.address(for: "file:///tmp/video") == nil)
        #expect(BrowserViewModel.address(for: "javascript:alert(1)") == nil)
        let url = try #require(BrowserViewModel.address(for: "电影 A+B & 预告"))
        #expect(url.host == "www.google.com")
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "电影 A+B & 预告")
    }

    @Test func featureOneVideoAndKeepClipsInOtherSources() {
        var clip = DetectedVideo(title: "Clip", url: URL(string: "https://example.org/clip.mp4")!, quality: "MP4", isPreferred: false)
        var movie = DetectedVideo(title: "Movie", url: URL(string: "https://example.org/movie.m3u8")!, quality: "HLS", isPreferred: true)
        clip.metadata = VideoMetadata(duration: 1)
        #expect([clip].featured.isEmpty)
        #expect([movie, clip].featured == [movie])
        movie.metadata = VideoMetadata(duration: 6477)
        #expect([movie, clip].featured == [movie])
        clip.primary = true
        #expect([movie, clip].featured == [movie])
    }

    @Test func episodeSwitchAndPlayerReplacement() {
        let vm = BrowserViewModel()
        vm.changeEpisode("EP 3")
        var source = DetectedVideo(title: "Show", url: URL(string: "https://example.org/a.mp4")!, quality: "MP4", isPreferred: true, metadata: VideoMetadata(duration: 1500))
        source.playerID = "player"
        source.primary = true
        source.playing = true
        vm.addDetectedVideo(source)
        #expect(vm.detectedVideos.featured.first?.displayTitle == "EP 3 · Show")
        source = DetectedVideo(title: "Show", url: URL(string: "https://example.org/b.mp4")!, quality: "MP4", isPreferred: true, metadata: VideoMetadata(duration: 1500))
        source.primary = true
        source.playerID = "player"
        vm.addDetectedVideo(source)
        #expect(vm.detectedVideos.first(where: { $0.url != source.url })?.superseded == true)
        let previous = vm.generation
        vm.changeEpisode("EP 4")
        #expect(vm.detectedVideos.isEmpty && previous != vm.generation)
        source.likelyAd = true
        vm.addDetectedVideo(source)
        #expect(vm.detectedVideos.featured.isEmpty)
    }

    @Test func adHostMatchIsExact() {
        #expect(DetectedVideo.blocked(URL(string:"https://S1-A1.global-cdn.me./ad.mp4")!))
        #expect(!DetectedVideo.blocked(URL(string:"https://s1-a2.global-cdn.me/movie.mp4")!))
    }
}
