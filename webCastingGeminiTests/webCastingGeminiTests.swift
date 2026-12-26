import Combine
import Foundation
import Network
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
        #expect(payload.contains("http-get:*:video/mp4:DLNA.ORG_OP=01;"))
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
        let reopened = DLNAService(session: URLSession(configuration: config), defaults: defaults, doors: [])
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
        try await waitFor { !manager.busy && manager.position == 600 }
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

/// Answers with a device description on chosen ports and refuses all others.
private final class Ports: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    /// Description by "host:port". A host called "off…" never answers, and one
    /// called "slow…" takes its time, even to refuse a closed port.
    nonisolated(unsafe) private static var devices = [String: (id: String?, name: String)]()
    nonisolated(unsafe) private static var asked = [String: Int]()
    static func serve(_ id: String?, _ name: String, at address: String) { lock.withLock { devices[address] = (id, name) } }
    static func requests(to host: String) -> Int { lock.withLock { asked[host] ?? 0 } }
    /// Any other answer by "host:port".
    nonisolated(unsafe) private static var pages = [String: String]()
    nonisolated(unsafe) private static var slow = Set<String>()
    static func slowDown(_ host: String) { lock.withLock { _ = slow.insert(host) } }
    static func serve(page: String, at address: String) { lock.withLock { pages[address] = page } }
    static func clear(_ host: String) {
        lock.withLock {
            devices = devices.filter { !$0.key.hasPrefix(host + ":") }
            pages = pages.filter { !$0.key.hasPrefix(host + ":") }
            asked[host] = nil
            slow.remove(host)
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let host = request.url!.host!
        guard host.hasPrefix("slow") || Self.lock.withLock({ Self.slow.contains(host) }) else { return reply() }
        let open = Self.lock.withLock { Self.devices["\(request.url!.host!):\(request.url!.port ?? 80)"] != nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + (open ? 0.6 : 1)) { self.reply() }
    }
    private func reply() {
        let url = request.url!, host = url.host!
        let (device, page) = Self.lock.withLock {
            Self.asked[host, default: 0] += 1
            return (Self.devices["\(host):\(url.port ?? 80)"], Self.pages["\(host):\(url.port ?? 80)"])
        }
        if let page {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(page.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        guard let device else {
            client?.urlProtocol(self, didFailWithError: URLError(host.hasPrefix("off") ? .timedOut : .cannotConnectToHost))
            return
        }
        let udn = device.id.map { "<UDN>\($0)</UDN>" } ?? ""
        let xml = "<root><device><friendlyName>\(device.name)</friendlyName>\(udn)<serviceList><service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType><controlURL>/control</controlURL></service></serviceList></device></root>"
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(xml.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class SavedTVTests {
    private let suite = UUID().uuidString
    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }

    private func service(saved id: String, name: String = "TV", at address: String) -> DLNAService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Ports.self]
        let service = DLNAService(session: URLSession(configuration: config), defaults: UserDefaults(suiteName: suite)!)
        service.remember(CastDevice(uuid: id, name: name, modelName: "", host: "", port: 80, type: .dlna, location: address, controlURL: nil))
        return service
    }

    // LG webOS serves its description on another port after a restart.
    @Test func savedTVIsFoundOnItsNewPort() async throws {
        Ports.serve("uuid:neighbour", "TV", at: "moved.test:1500")
        Ports.serve("uuid:mine", "TV", at: "moved.test:1473")
        let service = service(saved: "uuid:mine", at: "http://moved.test:1519/")
        let tv = try await service.locateSaved()
        #expect(tv.id == "uuid:mine" && tv.controlURL == "http://moved.test:1473/control")
        service.remember(tv)
        #expect(service.savedRenderer?["url"] == "http://moved.test:1473/")
    }

    @Test func savedTVWithoutAnIdentifierIsMatchedByName() async throws {
        Ports.serve(nil, "Kitchen", at: "unnamed.test:1500")
        Ports.serve(nil, "Bedroom", at: "unnamed.test:1473")
        let service = service(saved: "http://unnamed.test:1519/", name: "Bedroom", at: "http://unnamed.test:1519/")
        #expect(try await service.locateSaved().name == "Bedroom")
    }

    @Test func tvThatIsOffIsReportedWithoutSearching() async throws {
        let service = service(saved: "uuid:mine", at: "http://off.test:1519/")
        await #expect(throws: (any Error).self) { try await service.locateSaved() }
        #expect(Ports.requests(to: "off.test") == 1)
    }

    @Test func addressWithoutAPortIsEnough() async throws {
        #expect(DLNAService.address(" 10.0.0.9 ")?.absoluteString == "http://10.0.0.9")
        #expect(DLNAService.address("http://10.0.0.9:80/a.xml")?.absoluteString == "http://10.0.0.9:80/a.xml")
        #expect(DLNAService.address("ftp://10.0.0.9") == nil && DLNAService.address("") == nil)
        Ports.serve("uuid:mine", "TV", at: "bare.test:1473")
        let service = service(saved: "uuid:unused", at: "http://bare.test:1/")
        #expect(try await service.locate(URL(string: "http://bare.test")!).id == "uuid:mine")
    }

    // Measured on a real network: every closed port took a second to refuse, so
    // the search used to give up long before it reached the TV's port.
    @Test func tvIsFoundWhenClosedPortsRefuseSlowly() async throws {
        Ports.serve("uuid:mine", "TV", at: "slow.test:1473")
        let service = service(saved: "uuid:unused", at: "http://slow.test:1/")
        let start = ContinuousClock.now
        #expect(try await service.locate(URL(string: "http://slow.test")!).id == "uuid:mine")
        #expect(start.duration(to: .now) < .seconds(9))
    }
}

/// A device on this computer that answers discovery questions sent to it.
private final class Responder: @unchecked Sendable {
    let target: sockaddr_in
    private let source: DispatchSourceRead

    init(_ answer: @escaping @Sendable (String) -> String?) {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        var address = DLNAService.target("127.0.0.1", port: 0)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                precondition(bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0)
            }
        }
        target = address
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global())
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 2048), sender = sockaddr_in()
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            withUnsafeMutablePointer(to: &sender) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    let count = recvfrom(fd, &buffer, buffer.count, 0, $0, &size)
                    guard count > 0, let reply = answer(String(decoding: buffer.prefix(count), as: UTF8.self)) else { return }
                    sendto(fd, reply, reply.utf8.count, 0, $0, size)
                }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
    }
    deinit { source.cancel() }

    /// Like an LG webOS TV: only a service that has nothing to do with DLNA
    /// answers a direct question, and only one worded like a multicast search.
    static func otherService(at location: String) -> Responder {
        Responder { question in
            guard question.hasPrefix("M-SEARCH"), question.contains("HOST: 239.255.255.250:1900\r\n"),
                  question.contains("ST: upnp:rootdevice\r\n") else { return nil }
            return "HTTP/1.1 200 OK\r\nLOCATION: \(location)\r\nST: upnp:rootdevice\r\n\r\n"
        }
    }
}

/// A port on this computer that accepts connections, which is all a knock needs.
private final class OpenPort {
    let number: UInt16
    private let fd: Int32
    init(_ wanted: UInt16 = 0) {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1, address = DLNAService.target("127.0.0.1", port: wanted)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let fd = fd
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                precondition(bind(fd, $0, size) == 0 && listen(fd, 16) == 0 && getsockname(fd, $0, &size) == 0)
            }
        }
        number = UInt16(bigEndian: address.sin_port)
    }
    deinit { close(fd) }
}

// These share one address, so they take turns.
@MainActor @Suite(.serialized)
final class SearchTests {
    private let suite = UUID().uuidString
    init() { Ports.clear("127.0.0.1") }
    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }

    private func service(asking targets: [sockaddr_in], doors: [DLNAService.Door] = []) -> DLNAService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Ports.self]
        return DLNAService(session: URLSession(configuration: config), defaults: UserDefaults(suiteName: suite)!, doors: doors) { targets }
    }

    private func waitFor(at location: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        for _ in 0..<250 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition(), sourceLocation: location)
    }

    @Test func everyAddressOfTheHomeNetworkIsAsked() {
        let home = DLNAService.neighbours(of: 0xC0A80114, mask: 0xFFFFFF00) // 192.168.1.20
        #expect(home.count == 253 && home.first == 0xC0A80101 && home.last == 0xC0A801FE && !home.contains(0xC0A80114))
        // A hotspot is smaller. In a large network only the nearest are asked.
        #expect(DLNAService.neighbours(of: 0xAC140A02, mask: 0xFFFFFFF0).count == 13)
        let office = DLNAService.neighbours(of: 0x0A010203, mask: 0xFFFF0000)
        #expect(office.count == 253 && office.first == 0x0A010201)
        #expect(DLNAService.neighbours(of: 0x0A010203, mask: 0xFFFFFFFF).isEmpty)
    }

    @Test func tvIsFoundThroughItsOtherService() async throws {
        Ports.serve(page: "status=ok", at: "127.0.0.1:9080")
        Ports.serve("uuid:mine", "TV", at: "127.0.0.1:1473")
        let tv = Responder.otherService(at: "http://127.0.0.1:9080")
        let service = service(asking: [tv.target])
        service.startDiscovery()
        defer { service.stopDiscovery() }
        try await waitFor { !service.discoveredDevices.isEmpty }
        #expect(service.discoveredDevices.map(\.id) == ["uuid:mine"])
        #expect(service.discoveredDevices.first?.location == "http://127.0.0.1:1473")
        try await waitFor { !service.examining }
        #expect(service.discoveryError == nil)
    }

    @Test func tvThatDescribesAnotherServiceIsFound() async throws {
        Ports.serve(page: "<root><device><deviceType>urn:dial-multiscreen-org:service:dial:1</deviceType><manufacturer>Any</manufacturer></device></root>", at: "127.0.0.1:1398")
        Ports.serve("uuid:mine", "TV", at: "127.0.0.1:1473")
        let tv = Responder.otherService(at: "http://127.0.0.1:1398/")
        let service = service(asking: [tv.target])
        service.startDiscovery()
        defer { service.stopDiscovery() }
        try await waitFor { service.discoveredDevices.first?.id == "uuid:mine" }
    }

    // A lamp or a router says what it is. Its ports are none of our business.
    @Test func otherDevicesAreLeftAlone() async throws {
        Ports.serve(page: "<root><device><deviceType>urn:schemas-upnp-org:device:Basic:1</deviceType><manufacturer>Lamps</manufacturer></device></root>", at: "127.0.0.1:80")
        Ports.serve("uuid:mine", "TV", at: "127.0.0.1:1473")
        let lamp = Responder.otherService(at: "http://127.0.0.1:80/description.xml")
        let service = service(asking: [lamp.target])
        service.startDiscovery()
        defer { service.stopDiscovery() }
        try await waitFor { Ports.requests(to: "127.0.0.1") > 0 }
        try await Task.sleep(for: .milliseconds(500))
        // Requests are not counted: some of the previous test can still be on their way.
        #expect(service.discoveredDevices.isEmpty && !service.examining)
    }

    // On a real TV it takes over five seconds to find the player's port.
    @Test func savedTVIsFoundAtItsNewAddress() async throws {
        Ports.slowDown("127.0.0.1")
        Ports.serve(page: "status=ok", at: "127.0.0.1:9080")
        Ports.serve("uuid:mine", "TV", at: "127.0.0.1:1473")
        let tv = Responder.otherService(at: "http://127.0.0.1:9080")
        let service = service(asking: [tv.target])
        service.remember(CastDevice(uuid: "uuid:mine", name: "TV", modelName: "", host: "", port: 80, type: .dlna,
                                    location: "http://off-moved.test:1519/", controlURL: nil))
        service.startDiscovery()
        defer { service.stopDiscovery() }
        #expect(try await service.locateSaved().location == "http://127.0.0.1:1473")
    }

    // Seen on the LG a day later: it no longer answers any direct question.
    @Test func silentTVIsFoundByItsOpenPort() async throws {
        Ports.serve("uuid:mine", "TV", at: "127.0.0.1:1473")
        let quiet = Responder { _ in nil }, port = OpenPort()
        let service = service(asking: [quiet.target], doors: [.init(port: port.number)])
        service.startDiscovery()
        defer { service.stopDiscovery() }
        try await waitFor { !service.discoveredDevices.isEmpty }
        #expect(service.discoveredDevices.map(\.location) == ["http://127.0.0.1:1473"])
    }

    // Other makers keep the player at a fixed place.
    @Test func playerAtAKnownPlaceIsFound() async throws {
        let quiet = Responder { _ in nil }, port = OpenPort()
        Ports.serve("uuid:mine", "TV", at: "127.0.0.1:\(port.number)")
        let service = service(asking: [quiet.target], doors: [.init(port: port.number, paths: ["dmr"])])
        service.startDiscovery()
        defer { service.stopDiscovery() }
        try await waitFor { !service.discoveredDevices.isEmpty }
        #expect(service.discoveredDevices.map(\.location) == ["http://127.0.0.1:\(port.number)/dmr"])
    }

    // Something else can use such a port. Its other ports are none of our business.
    @Test func otherServicesOnKnownPortsAreLeftAlone() async throws {
        let quiet = Responder { _ in nil }, port = OpenPort()
        Ports.serve(page: "Something else", at: "127.0.0.1:\(port.number)")
        Ports.serve("uuid:elsewhere", "Not looked for", at: "127.0.0.1:1473")
        let service = service(asking: [quiet.target], doors: [.init(port: port.number, paths: ["dmr"])])
        service.startDiscovery()
        defer { service.stopDiscovery() }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(service.discoveredDevices.isEmpty && !service.examining)
    }

    @Test func silentSavedTVIsFoundAtItsNewAddress() async throws {
        Ports.slowDown("127.0.0.1")
        Ports.serve("uuid:mine", "TV", at: "127.0.0.1:1473")
        let quiet = Responder { _ in nil }, port = OpenPort()
        let service = service(asking: [quiet.target], doors: [.init(port: port.number)])
        service.remember(CastDevice(uuid: "uuid:mine", name: "TV", modelName: "", host: "", port: 80, type: .dlna,
                                    location: "http://off-moved.test:1519/", controlURL: nil))
        service.startDiscovery()
        defer { service.stopDiscovery() }
        #expect(try await service.locateSaved().location == "http://127.0.0.1:1473")
    }

    // The TV may still be starting, or the viewer reading iOS's question.
    @Test func closedPortsAreTriedAgain() async throws {
        Ports.serve("uuid:mine", "TV", at: "127.0.0.1:1473")
        let quiet = Responder { _ in nil }, number = OpenPort().number
        let service = service(asking: [quiet.target], doors: [.init(port: number)])
        service.startDiscovery()
        defer { service.stopDiscovery() }
        try await Task.sleep(for: .seconds(1))
        #expect(service.discoveredDevices.isEmpty)
        let port = OpenPort(number)
        try await Task.sleep(for: .seconds(3))
        try await waitFor { !service.discoveredDevices.isEmpty }
        _ = port.number
    }

    // Without the multicast permission that one question always fails on iPhone.
    @Test func searchIsUnavailableOnlyIfNobodyCanBeAsked() async throws {
        let refused = DLNAService.target("127.0.0.1", port: 0)
        let blocked = service(asking: [refused])
        blocked.startDiscovery()
        defer { blocked.stopDiscovery() }
        try await waitFor { blocked.discoveryError != nil }
        let quiet = Responder { _ in nil }
        let partly = service(asking: [refused, quiet.target])
        partly.startDiscovery()
        defer { partly.stopDiscovery() }
        try await Task.sleep(for: .milliseconds(500))
        #expect(partly.discoveryError == nil)
    }
}

/// A scriptable TV and video source. Every test uses its own host names, so the
/// shared table never mixes sessions.
private final class FakeNetwork: URLProtocol, @unchecked Sendable {
    typealias Reply = @Sendable (_ action: String, _ body: String) -> (Int, String)?
    private static let lock = NSLock()
    nonisolated(unsafe) private static var hosts = [String: Reply]()
    static func on(_ host: String, _ reply: @escaping Reply) { lock.withLock { hosts[host] = reply } }
    static var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeNetwork.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(contentsOf: buffer.prefix(count)) }
            stream.close()
        }
        let soap = request.value(forHTTPHeaderField: "SOAPACTION")
        let action = soap.map { String($0.dropLast().split(separator: "#").last ?? "") } ?? request.url!.path
        let reply = Self.lock.withLock { Self.hosts[request.url!.host!] }
        guard let (status, fields) = reply?(action, String(decoding: body, as: UTF8.self)) else {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        var text = fields
        if soap != nil {
            let result = status == 200 ? "<\(action)Response>\(fields)</\(action)Response>" : "<Fault><errorCode>\(fields)</errorCode></Fault>"
            text = "<Envelope><Body>\(result)</Body></Envelope>"
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Length": "\(text.utf8.count)"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if request.httpMethod != "HEAD" { client?.urlProtocol(self, didLoad: Data(text.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class FakeTV: @unchecked Sendable {
    private let lock = NSLock()
    private var states = ["STOPPED"]
    private var online = true
    private var refusal: String?
    private var loads = [String]()
    private var targets = [String]()
    private var current = "STOPPED"
    private var seekable: Set = ["PLAYING", "PAUSED_PLAYBACK"]
    private var followsCommands = false
    private var time = "00:00:02"
    private var commands = [String]()
    private var positions = 0
    private var details = ""
    private var miss: (near: Int, far: Int)?
    private var ticking = false
    private var frozen = false
    private var briefRefusals = [String: String]()
    private var load: (answer: UInt32, polls: Int, stale: Int)?
    private var loading = 0
    private var stale = (left: 0, time: "")
    let host: String
    init(_ host: String) {
        self.host = host
        FakeNetwork.on(host) { [weak self] action, body in self?.reply(action, body) }
    }
    /// Transport states in polling order. The last one repeats.
    func afterPlay(_ next: String...) { lock.withLock { states = next } }
    func refusePlay(_ code: String) { lock.withLock { refusal = code } }
    /// Measured on an LG UJ6570: it seeks while playing, but answers 501 when
    /// paused. A Seek before playback can make it refuse the next Play (701).
    func behaveLikeLG(seeking: Bool = true) {
        lock.withLock {
            followsCommands = true
            seekable = seeking ? ["PLAYING"] : []
        }
    }
    /// An LG guesses the byte position of a distant jump from the average bit
    /// rate and lands up to 37 s away. A second jump from nearby is accurate.
    func missJumps(near: Int = 0, far: Int) { lock.withLock { miss = (near, far) } }
    /// Playback advances by a second whenever its position is queried.
    func advance() { lock.withLock { ticking = true } }
    /// Seen on the LG: it reports PLAYING but stops reading and moving, refuses
    /// to seek, and only recovers when the video is loaded again.
    func freeze() { lock.withLock { frozen = true } }
    /// The LG also answers with errors while it is still changing state.
    func refuseOnce(_ codes: [String: String]) { lock.withLock { briefRefusals = codes } }
    /// Measured on the LG: it takes most of a second to answer a Seek, then loads.
    /// Meanwhile it refuses to seek (710), and afterwards it can report the old
    /// position for a moment.
    func loadAfterSeek(answer milliseconds: UInt32 = 30, polls: Int, stale: Int = 0) {
        lock.withLock { load = (milliseconds, polls, stale) }
    }
    private func clock(_ value: Int) -> String {
        String(format: "%02d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
    }
    /// The viewer used the TV's own remote.
    func moveWithRemote(to value: String) { lock.withLock { time = value } }
    func setOnline(_ value: Bool) { lock.withLock { online = value } }
    var loaded: [String] { lock.withLock { loads } }
    var seeks: [String] { lock.withLock { targets } }
    /// Accepted and refused commands since the last call, without status queries.
    func takeCommands() -> [String] { lock.withLock { defer { commands = [] }; return commands } }
    var metadata: String { lock.withLock { details } }
    /// How often the TV was asked for its position.
    var reports: Int { lock.withLock { positions } }
    var device: CastDevice {
        CastDevice(uuid: host, name: "TV", modelName: "LG TV", host: "127.0.0.1", port: 80, type: .dlna,
                   location: nil, controlURL: "http://\(host)/control")
    }
    private func reply(_ action: String, _ body: String) -> (Int, String)? {
        if action == "Seek", let load = lock.withLock({ load }) { usleep(load.answer * 1000) }
        return lock.withLock {
            guard online else { return nil }
            if !action.hasPrefix("Get") { commands.append(action) }
            if let code = briefRefusals.removeValue(forKey: action) { return (500, code) }
            let next = ["SetAVTransportURI": "STOPPED", "Play": "PLAYING", "Pause": "PAUSED_PLAYBACK", "Stop": "STOPPED"][action]
            if followsCommands, let next { states = [next]; current = next }
            switch action {
            case "SetAVTransportURI":
                details = body
                frozen = false
                time = "00:00:02"
                loads.append(String(body.components(separatedBy: "<CurrentURI>").last!.prefix { $0 != "<" }))
            case "Play": if let refusal { return (500, refusal) }
            case "GetTransportInfo":
                if loading > 0 {
                    loading -= 1
                    return (200, "<CurrentTransportState>TRANSITIONING</CurrentTransportState>")
                }
                current = states.count > 1 ? states.removeFirst() : states[0]
                return (200, "<CurrentTransportState>\(current)</CurrentTransportState>")
            case "Seek":
                // Real TVs refuse to seek before playback has begun.
                guard !frozen, seekable.contains(current) else { return (500, followsCommands ? "501" : "701") }
                guard loading == 0 else { return (500, "710") }
                if let load {
                    loading = load.polls
                    stale = (load.stale, time)
                }
                let wanted = String(body.components(separatedBy: "<Target>").last!.prefix { $0 != "<" })
                targets.append(wanted)
                if let miss, let target = DLNACommand.seconds(wanted), let now = DLNACommand.seconds(time) {
                    time = clock(target + (abs(target - now) > 60 ? miss.far : miss.near))
                } else { time = wanted }
            case "GetPositionInfo":
                positions += 1
                if stale.left > 0 {
                    stale.left -= 1
                    return (200, "<RelTime>\(stale.time)</RelTime><TrackDuration>00:00:11</TrackDuration>")
                }
                if ticking, !frozen, current == "PLAYING", let now = DLNACommand.seconds(time) { time = clock(now + 1) }
                return (200, "<RelTime>\(time)</RelTime><TrackDuration>00:00:11</TrackDuration>")
            default: break
            }
            return (200, "")
        }
    }
}

/// Stands in for iOS, which grants a request a moment later or not at all.
@MainActor
private final class FakeRun: BackgroundRun {
    var isActive = false
    var onEnd: (() -> Void)?
    var refuses = false
    private(set) var starts = [String]()
    private(set) var ends = [Bool]()
    private(set) var progress = [Double]()
    private(set) var detail = ""
    func start(title: String, detail: String) {
        starts.append(title)
        self.detail = detail
        isActive = !refuses
    }
    func update(progress: Double, detail: String) {
        guard isActive else { return }
        self.progress.append(progress)
        self.detail = detail
    }
    func finish(success: Bool) {
        guard isActive else { return }
        isActive = false
        ends.append(success)
    }
    func expire() {
        isActive = false
        onEnd?()
    }
}

@MainActor
struct RelaySessionTests {
    private func manager(_ tv: FakeTV, background: BackgroundRun? = nil) -> CastingManager {
        let service = DLNAService(session: FakeNetwork.session, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let manager = CastingManager(service: service, relay: VideoProxyServer(upstream: FakeNetwork.session), background: background, pollInterval: .milliseconds(10))
        manager.connect(to: tv.device)
        return manager
    }

    /// Two transport segments of 188 bytes, 4 and 7 seconds long.
    private func episode(_ host: String, segment: Int = 200, lengths: (Int, Int) = (4, 7)) -> DetectedVideo {
        FakeNetwork.on(host) { path, _ in
            path == "/ep.m3u8" ? (200, "#EXTM3U\n#EXTINF:\(lengths.0),\na.ts\n#EXTINF:\(lengths.1),\nb.ts\n#EXT-X-ENDLIST\n")
                : (segment, "G" + String(repeating: "x", count: 187))
        }
        return DetectedVideo(title: "Episode", url: URL(string: "https://\(host)/ep.m3u8?token=secret")!, quality: "HLS", isPreferred: true)
    }

    private func waitFor(at location: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        for _ in 0..<250 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition(), sourceLocation: location)
    }

    @Test func outageKeepsSessionAndRelayedEpisode() async throws {
        let tv = FakeTV("outage.test")
        tv.afterPlay("PLAYING")
        let manager = manager(tv)
        manager.cast(episode("outage-source.test"), relay: true)
        try await waitFor { manager.canSeek && manager.duration == 11 }
        let stream = try #require(tv.loaded.last.flatMap(URL.init(string:)))
        #expect(stream.pathExtension == "ts")

        tv.setOnline(false)
        try await waitFor { manager.reconnecting || !manager.isCasting }
        #expect(manager.isCasting)
        // The TV may still be reading ahead while its control service is silent.
        let (_, response) = try await URLSession.shared.data(from: stream)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)

        tv.setOnline(true)
        try await waitFor { !manager.reconnecting }
        #expect(manager.isPlaying && manager.error == nil)
        manager.seek(6)
        try await waitFor { tv.seeks == ["00:00:06"] && manager.isPlaying && manager.position == 6 }
        #expect(tv.loaded.count == 1)
        manager.stop()
    }

    @Test func slowStartIsNotAFailure() async throws {
        let tv = FakeTV("slow.test")
        tv.afterPlay("STOPPED", "STOPPED", "STOPPED", "STOPPED", "STOPPED", "STOPPED", "PLAYING")
        let manager = manager(tv)
        try await Task.sleep(for: .milliseconds(100))
        tv.afterPlay("STOPPED", "STOPPED", "STOPPED", "STOPPED", "STOPPED", "STOPPED", "PLAYING")
        manager.cast(DetectedVideo(title: "Movie", url: URL(string: "https://slow-source.test/a.mp4")!, quality: "MP4", isPreferred: true))
        try await waitFor { manager.isPlaying || manager.error != nil }
        #expect(manager.isPlaying && manager.error == nil)
        manager.stop()
    }

    @Test func startupThatNeverPlaysIsReported() async throws {
        let tv = FakeTV("never.test")
        let manager = manager(tv)
        manager.cast(DetectedVideo(title: "Movie", url: URL(string: "https://never-source.test/a.mp4")!, quality: "MP4", isPreferred: true))
        try await waitFor { manager.error != nil }
        #expect(!manager.isCasting)
    }

    @Test func compatibilityFailureIsExplainedWithoutTheAddress() async throws {
        let tv = FakeTV("refuse.test")
        tv.refusePlay("501")
        let manager = manager(tv)
        manager.cast(episode("refuse-source.test", segment: 403), relay: true)
        try await waitFor { manager.error != nil }
        let message = try #require(manager.error)
        #expect(tv.loaded.last?.hasSuffix(".m3u8") == true)
        #expect(message.contains("501") && message.contains("403"))
        #expect(!message.contains("refuse-source") && !message.contains("secret"))
    }

    @Test func relayedEpisodeKeepsItsWholeTimelineOnTheTV() async throws {
        let tv = FakeTV("resume.test")
        tv.behaveLikeLG()
        let manager = manager(tv)
        var video = episode("resume-source.test")
        video.startTime = 6
        manager.cast(video, relay: true)
        try await waitFor { manager.canSeek && manager.isPlaying }
        try await waitFor { manager.position == 6 }
        #expect(tv.takeCommands() == ["SetAVTransportURI", "Play", "Seek"])
        #expect(manager.position == 6 && manager.duration == 11)
        // The TV learns the full length and that its own controls can seek.
        #expect(tv.metadata.contains("00:00:11") && tv.metadata.contains("DLNA.ORG_OP=01"))
        let stream = try #require(tv.loaded.last.flatMap(URL.init(string:)))
        let (data, response) = try await URLSession.shared.data(from: stream)
        #expect(data.count == 376)
        let features = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "contentFeatures.dlna.org")
        #expect(features?.contains("DLNA.ORG_OP=01") == true)

        manager.seek(9)
        try await waitFor { !manager.busy && manager.position == 9 }
        #expect(tv.takeCommands() == ["Seek"])
        manager.pause()
        try await waitFor { manager.connectedDevice?.state == .paused && !manager.busy }
        manager.seek(3)
        try await waitFor { !manager.busy && manager.position == 3 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(tv.takeCommands() == ["Pause", "Seek", "Play", "Seek", "Pause"])
        #expect(manager.connectedDevice?.state == .paused && manager.error == nil)
        #expect(tv.loaded.count == 1)
        manager.stop()
    }

    @Test func distantJumpIsCorrectedOnce() async throws {
        let tv = FakeTV("distant.test")
        tv.behaveLikeLG()
        tv.missJumps(far: 37)
        let manager = manager(tv)
        var video = episode("distant-source.test", lengths: (900, 900))
        video.startTime = 300
        manager.cast(video, relay: true)
        // Resuming must not skip half a minute of the episode either.
        try await waitFor { tv.seeks == ["00:05:00", "00:05:00"] && manager.position == 300 && manager.canSeek }
        manager.seek(1200)
        try await waitFor { tv.seeks.count == 4 && manager.position == 1200 && manager.canSeek }
        #expect(tv.seeks.suffix(2) == ["00:20:00", "00:20:00"])
        // A short skip is accurate, and the remote may go wherever it likes.
        manager.seek(1215)
        try await waitFor { !manager.busy && manager.position == 1215 }
        try await Task.sleep(for: .milliseconds(150))
        tv.moveWithRemote(to: "00:02:00")
        try await waitFor { manager.position == 120 }
        try await Task.sleep(for: .milliseconds(150))
        #expect(tv.seeks.count == 5 && manager.position == 120)
        manager.stop()
    }

    /// A half-hour episode playing at 10:00 on a TV that behaves like the LG.
    private func playing(_ name: String, on tv: FakeTV) async throws -> CastingManager {
        tv.behaveLikeLG()
        let manager = manager(tv)
        manager.cast(episode("\(name)-source.test", lengths: (900, 900)), relay: true)
        try await waitFor { manager.canSeek && manager.isPlaying }
        manager.seek(600)
        try await waitFor { tv.seeks == ["00:10:00"] && !manager.busy && manager.position == 600 }
        try await Task.sleep(for: .milliseconds(100))
        _ = tv.takeCommands()
        return manager
    }

    // Four presses used to move the TV by 15 seconds: it was still answering the
    // first one, and the others were dropped.
    @Test func quickPressesBecomeOneJump() async throws {
        let tv = FakeTV("presses.test")
        let manager = try await playing("presses", on: tv)
        tv.loadAfterSeek(polls: 3)
        for _ in 0..<4 { manager.skip(15) }
        #expect(manager.position == 660 && manager.canSeek)
        try await waitFor { tv.seeks.count > 1 }
        try await Task.sleep(for: .milliseconds(250))
        #expect(tv.seeks == ["00:10:00", "00:11:00"] && manager.position == 660)
        for _ in 0..<2 { manager.skip(-15) }
        #expect(manager.position == 630)
        try await waitFor { tv.seeks.count > 2 }
        try await Task.sleep(for: .milliseconds(250))
        #expect(tv.seeks.last == "00:10:30" && tv.seeks.count == 3 && manager.position == 630 && manager.error == nil)
        manager.stop()
    }

    @Test func pressesWhileTheTVLoadsAreKept() async throws {
        let tv = FakeTV("loading-presses.test")
        let manager = try await playing("loading-presses", on: tv)
        tv.loadAfterSeek(polls: 8)
        manager.skip(15)
        try await waitFor { manager.busy }
        // The TV has not even answered yet.
        #expect(manager.canSeek)
        manager.skip(15)
        #expect(manager.position == 630)
        try await waitFor { tv.seeks.count > 1 && !manager.busy }
        try await Task.sleep(for: .milliseconds(5))
        // Now it loads and would refuse, which used to cost seconds of retries.
        manager.skip(15)
        #expect(manager.position == 645)
        try await waitFor { tv.seeks.count > 2 }
        try await Task.sleep(for: .milliseconds(250))
        #expect(tv.seeks == ["00:10:00", "00:10:15", "00:10:45"] && manager.position == 645)
        #expect(tv.takeCommands() == ["Seek", "Seek"] && manager.error == nil)
        manager.stop()
    }

    @Test func pausingRightAfterAPressKeepsBoth() async throws {
        let tv = FakeTV("press-pause.test")
        let manager = try await playing("press-pause", on: tv)
        manager.skip(15)
        manager.pause()
        try await waitFor { tv.seeks.count > 1 && !manager.busy && manager.connectedDevice?.state == .paused }
        try await Task.sleep(for: .milliseconds(150))
        #expect(tv.seeks == ["00:10:00", "00:10:15"] && manager.position == 615)
        #expect(tv.takeCommands().last == "Pause" && manager.connectedDevice?.state == .paused && manager.error == nil)
        manager.stop()
    }

    @Test func timeNeverRunsBackDuringAJump() async throws {
        let tv = FakeTV("steady.test")
        let manager = try await playing("steady", on: tv)
        tv.loadAfterSeek(polls: 3, stale: 2)
        var shown = [Int]()
        let watcher = manager.$position.sink { shown.append($0) }
        manager.skip(15)
        try await waitFor { tv.seeks.count > 1 }
        // By then the app has checked where the jump ended.
        let asked = tv.reports
        try await waitFor { tv.reports > asked + 20 }
        #expect(shown.first == 600 && shown.dropFirst().allSatisfy { $0 == 615 }, "\(shown)")
        // A TV that ends up elsewhere is still shown where it really is.
        tv.moveWithRemote(to: "00:03:00")
        try await waitFor { manager.position == 180 }
        watcher.cancel()
        manager.stop()
    }

    @Test func pressesStayWithinTheEpisodeAndEndWithIt() async throws {
        let tv = FakeTV("edges.test")
        let manager = try await playing("edges", on: tv)
        for _ in 0..<50 { manager.skip(-15) }
        #expect(manager.position == 0)
        try await waitFor { tv.seeks.last == "00:00:00" && !manager.busy }
        try await Task.sleep(for: .milliseconds(100))
        for _ in 0..<150 { manager.skip(15) }
        #expect(manager.position == manager.duration)
        // A press that the TV has not heard of yet dies with the cast.
        manager.stop()
        try await waitFor { !manager.isCasting }
        try await Task.sleep(for: .milliseconds(100))
        #expect(tv.seeks.count == 2 && tv.takeCommands().last == "Stop" && manager.position == 0)
    }

    @Test func frozenTVResumesTheWholeEpisode() async throws {
        let tv = FakeTV("frozen.test")
        tv.behaveLikeLG()
        tv.advance()
        let manager = manager(tv)
        manager.cast(episode("frozen-source.test", lengths: (900, 900)), relay: true)
        try await waitFor { manager.canSeek }
        manager.seek(600)
        try await waitFor { manager.position >= 603 }
        tv.freeze()
        // Nobody has to notice: the same stream is opened again where it stopped.
        try await waitFor { tv.loaded.count == 2 && tv.seeks.count > 1 && manager.isPlaying && manager.position > 603 }
        let resumed = try #require(tv.seeks.last.flatMap(DLNACommand.seconds))
        #expect(resumed >= 603 && resumed < 660)

        // A jump on a frozen TV is refused, but still ends where it was asked to.
        try await waitFor { manager.canSeek }
        tv.freeze()
        manager.seek(1200)
        try await waitFor { tv.loaded.count == 3 && manager.isPlaying && manager.position >= 1201 }
        #expect(tv.seeks.last == "00:20:00")
        #expect(Set(tv.loaded).count == 1 && manager.duration == 1800 && manager.error == nil)
        manager.stop()
    }

    /// Measured on the LG: once iOS had suspended the app, the TV played on from
    /// its buffer, paused by itself and never asked the relay again.
    @Test func episodeContinuesAfterTheAppWasSuspended() async throws {
        let tv = FakeTV("suspended.test")
        tv.behaveLikeLG()
        tv.advance()
        let manager = manager(tv)
        manager.cast(episode("suspended-source.test", lengths: (900, 900)), relay: true)
        try await waitFor { manager.canSeek && manager.position > 5 }
        manager.appLeft()
        tv.afterPlay("PAUSED_PLAYBACK")
        try await waitFor { manager.connectedDevice?.state == .paused }
        // Only now, since the position would move on while it plays.
        tv.moveWithRemote(to: "00:10:00")
        try await waitFor { manager.position == 600 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(tv.loaded.count == 1)
        manager.appReturned()
        try await waitFor { tv.loaded.count == 2 && manager.isPlaying && manager.position > 601 }
        // It is still the whole episode, continued where the TV had stopped.
        #expect(tv.seeks == ["00:10:00"] && manager.duration == 1800 && manager.error == nil)
        let stream = try #require(tv.loaded.last.flatMap(URL.init(string:)))
        let (data, _) = try await URLSession.shared.data(from: stream)
        #expect(data.count == 376)
        // The matter is settled: pausing with the remote works as usual again.
        tv.afterPlay("PAUSED_PLAYBACK")
        try await waitFor { manager.connectedDevice?.state == .paused }
        try await Task.sleep(for: .milliseconds(150))
        #expect(tv.loaded.count == 2 && manager.connectedDevice?.state == .paused)
        manager.stop()
    }

    @Test func pausedEpisodeWaitsForPlayAfterTheAppWasSuspended() async throws {
        let tv = FakeTV("resting.test")
        tv.behaveLikeLG()
        tv.advance()
        let manager = manager(tv)
        manager.cast(episode("resting-source.test", lengths: (900, 900)), relay: true)
        try await waitFor { manager.canSeek && manager.position > 5 }
        tv.moveWithRemote(to: "00:10:00")
        try await waitFor { manager.position >= 600 }
        manager.pause()
        try await waitFor { manager.connectedDevice?.state == .paused && !manager.busy }
        let position = manager.position
        manager.appLeft()
        manager.appReturned()
        try await Task.sleep(for: .milliseconds(150))
        #expect(tv.loaded.count == 1 && manager.connectedDevice?.state == .paused)
        // Play alone would leave the TV waiting for data that never comes.
        manager.play()
        try await waitFor { tv.loaded.count == 2 && manager.isPlaying && manager.position > position }
        #expect(tv.seeks == [DLNACommand.clock(position)] && manager.error == nil)
        manager.stop()
    }

    /// Measured on the LG: four minutes after running dry it unloads the video.
    /// By then it may show something else, so only the viewer may start it again.
    @Test func episodeStaysReadyWhenTheTVGaveUp() async throws {
        for skipping in [false, true] {
            let tv = FakeTV("gaveup-\(skipping).test")
            tv.behaveLikeLG()
            tv.advance()
            let manager = manager(tv)
            manager.cast(episode("gaveup-source.test", lengths: (900, 900)), relay: true)
            try await waitFor { manager.canSeek && manager.position > 5 }
            tv.moveWithRemote(to: "00:10:00")
            try await waitFor { manager.position >= 600 }
            manager.appLeft()
            // It can report 0 before it reports that it has stopped.
            tv.moveWithRemote(to: "00:00:00")
            try await waitFor { manager.position < 600 }
            tv.afterPlay("STOPPED")
            try await Task.sleep(for: .milliseconds(100))
            manager.appReturned()
            try await Task.sleep(for: .milliseconds(150))
            let position = manager.position
            #expect(manager.connectedDevice?.state == .paused && position >= 600 && manager.duration == 1800)
            #expect(tv.loaded.count == 1 && !manager.keepsAwake && manager.error == nil)
            _ = tv.takeCommands()
            if skipping {
                manager.seek(900)
                try await waitFor { tv.loaded.count == 2 && tv.seeks.last == "00:15:00" && !manager.busy && manager.connectedDevice?.state == .paused }
                #expect(tv.takeCommands().prefix(3) == ["Stop", "SetAVTransportURI", "Play"])
            } else {
                manager.play()
                try await waitFor { tv.loaded.count == 2 && manager.isPlaying && manager.position > position }
                #expect(tv.seeks == [DLNACommand.clock(position)] && manager.keepsAwake)
            }
            #expect(manager.error == nil)
            manager.stop()
        }
    }

    @Test func tvIsNotStartedLongAfterTheAppWasLeft() async throws {
        let tv = FakeTV("evening.test")
        tv.behaveLikeLG()
        tv.advance()
        let manager = manager(tv)
        manager.cast(episode("evening-source.test", lengths: (900, 900)), relay: true)
        try await waitFor { manager.canSeek && manager.position > 5 }
        manager.appLeft(at: .now - 3600)
        tv.afterPlay("PAUSED_PLAYBACK")
        manager.appReturned()
        try await waitFor { manager.connectedDevice?.state == .paused }
        try await Task.sleep(for: .milliseconds(150))
        #expect(tv.loaded.count == 1)
        manager.play()
        try await waitFor { tv.loaded.count == 2 && manager.isPlaying }
        manager.stop()
    }

    /// A short look at another app does not cut the TV off.
    @Test func survivingConnectionIsLeftAlone() async throws {
        let tv = FakeTV("glance.test")
        tv.behaveLikeLG()
        tv.advance()
        let manager = manager(tv)
        var video = episode("glance-source.test", lengths: (900, 900))
        let segment = "G" + String(repeating: "x", count: 188 * 60000 - 1)
        FakeNetwork.on("glance-source.test") { path, _ in
            (200, path == "/ep.m3u8" ? "#EXTM3U\n#EXTINF:900,\na.ts\n#EXTINF:900,\nb.ts\n#EXT-X-ENDLIST\n" : segment)
        }
        video.startTime = 0
        manager.cast(video, relay: true)
        try await waitFor { manager.canSeek && manager.position > 5 }
        // The TV's buffer is full, so it keeps its connection without reading.
        let stream = try #require(tv.loaded.last.flatMap(URL.init(string:)))
        let reader = NWConnection(host: .init(stream.host!), port: .init(rawValue: UInt16(stream.port!))!, using: .tcp)
        reader.start(queue: .global())
        reader.send(content: Data("GET \(stream.path) HTTP/1.1\r\nHost: tv\r\n\r\n".utf8), completion: .contentProcessed { _ in })
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            reader.receive(minimumIncompleteLength: 1000, maximumLength: 1000) { _, _, _, error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
        manager.appLeft()
        manager.appReturned()
        tv.afterPlay("PAUSED_PLAYBACK")
        try await waitFor { manager.connectedDevice?.state == .paused }
        try await Task.sleep(for: .milliseconds(150))
        #expect(tv.loaded.count == 1 && manager.connectedDevice?.state == .paused)
        manager.play()
        try await waitFor { manager.isPlaying && !manager.busy }
        #expect(tv.loaded.count == 1)
        // Now the connection is lost after all, and the TV runs dry later on.
        reader.cancel()
        tv.afterPlay("PAUSED_PLAYBACK")
        try await waitFor { tv.loaded.count == 2 && manager.isPlaying }
        manager.stop()
    }

    /// The phone feeds the TV only when it relays, so only then it has to go on.
    @Test func onlyARelayedCastRunsInTheBackground() async throws {
        let tv = FakeTV("run.test")
        tv.behaveLikeLG()
        tv.advance()
        let run = FakeRun()
        let manager = manager(tv, background: run)
        let video = episode("run-source.test", lengths: (900, 900))
        manager.cast(video)
        try await waitFor { manager.isPlaying && manager.canSeek }
        #expect(run.starts.isEmpty)
        manager.cast(video, relay: true)
        // It is requested at once, as the viewer may lock the phone right away.
        #expect(run.starts == ["Episode"])
        try await waitFor { manager.canSeek && manager.position > 5 && run.progress.count > 3 }
        #expect(run.progress == run.progress.sorted() && run.progress.last! > 0 && run.detail.contains("TV"))
        let playing = run.detail
        manager.pause()
        try await waitFor { manager.connectedDevice?.state == .paused && !manager.busy && run.detail != playing }
        manager.stop()
        try await waitFor { !manager.isCasting }
        #expect(run.ends == [true] && run.starts.count == 1)
    }

    @Test func failedCastEndsTheBackgroundRun() async throws {
        let tv = FakeTV("runfail.test")
        tv.refusePlay("716")
        let run = FakeRun()
        let manager = manager(tv, background: run)
        manager.cast(episode("runfail-source.test"), relay: true)
        try await waitFor { manager.error != nil && !manager.isCasting }
        #expect(run.ends == [false])
    }

    /// While the app is kept running, the TV's reports mean what they always mean.
    @Test func castGoesOnUndisturbedInTheBackground() async throws {
        let tv = FakeTV("locked.test")
        tv.behaveLikeLG()
        tv.advance()
        let run = FakeRun()
        let manager = manager(tv, background: run)
        manager.cast(episode("locked-source.test", lengths: (900, 900)), relay: true)
        try await waitFor { manager.canSeek && manager.position > 5 }
        manager.appLeft()
        let before = manager.position
        try await waitFor { manager.position > before + 5 }
        // The viewer pauses with the TV's remote and looks at the app later.
        tv.afterPlay("PAUSED_PLAYBACK")
        try await waitFor { manager.connectedDevice?.state == .paused }
        manager.appReturned()
        try await Task.sleep(for: .milliseconds(150))
        #expect(tv.loaded.count == 1 && manager.connectedDevice?.state == .paused && run.starts.count == 1)
        // Then stops it with the remote while the phone is locked.
        manager.appLeft()
        tv.afterPlay("STOPPED")
        try await waitFor { !manager.isCasting }
        #expect(run.ends == [true] && !manager.keepsAwake && manager.error == nil)
    }

    /// iOS may take the permission back. Then it is as if there had been none.
    @Test func episodeContinuesAfterTheBackgroundRunWasEnded() async throws {
        let tv = FakeTV("expired.test")
        tv.behaveLikeLG()
        tv.advance()
        let run = FakeRun()
        let manager = manager(tv, background: run)
        manager.cast(episode("expired-source.test", lengths: (900, 900)), relay: true)
        try await waitFor { manager.canSeek && manager.position > 5 }
        manager.appLeft(at: .now - 3600)
        tv.moveWithRemote(to: "00:10:00")
        try await waitFor { manager.position >= 600 }
        run.expire()
        tv.afterPlay("PAUSED_PLAYBACK")
        try await waitFor { manager.connectedDevice?.state == .paused }
        #expect(tv.loaded.count == 1 && run.starts.count == 1)
        manager.appReturned()
        // The hour counts from when the relay ended, so it still continues. The
        // next time the phone is locked, it can go on in the background again.
        try await waitFor { tv.loaded.count == 2 && manager.isPlaying && manager.position > 600 }
        #expect(run.starts.count == 2 && run.isActive && manager.error == nil)
        manager.stop()
    }

    /// Some devices stop the app when locked although iOS never ended the run.
    @Test func silentSuspensionIsNoticedOnReturn() async throws {
        let tv = FakeTV("frozenapp.test")
        tv.behaveLikeLG()
        tv.advance()
        let run = FakeRun()
        let manager = manager(tv, background: run)
        manager.cast(episode("frozenapp-source.test", lengths: (900, 900)), relay: true)
        try await waitFor { manager.canSeek && manager.position > 5 }
        manager.appLeft()
        tv.afterPlay("PAUSED_PLAYBACK")
        manager.appReturned(at: .now + .seconds(120))
        try await waitFor { tv.loaded.count == 2 && manager.isPlaying }
        #expect(manager.error == nil)
        manager.stop()
    }

    @Test func refusedBackgroundRunIsRequestedAgainByTheViewer() async throws {
        let tv = FakeTV("refused.test")
        tv.behaveLikeLG()
        tv.advance()
        let run = FakeRun()
        run.refuses = true
        let manager = manager(tv, background: run)
        manager.cast(episode("refused-source.test", lengths: (900, 900)), relay: true)
        try await waitFor { manager.canSeek && manager.position > 5 }
        #expect(run.starts.count == 1 && manager.isPlaying && manager.error == nil)
        run.refuses = false
        manager.pause()
        try await waitFor { manager.connectedDevice?.state == .paused && !manager.busy }
        #expect(run.starts.count == 1)
        manager.play()
        #expect(run.starts.count == 2 && run.isActive)
        // A TV that stays unreachable must not drain the phone.
        try await waitFor { manager.isPlaying && !manager.busy }
        tv.setOnline(false)
        try await waitFor { !run.isActive }
        #expect(run.ends == [false] && manager.isCasting)
        manager.disconnect()
    }

    /// iOS ends work that seems to stand still, also after a jump back.
    @Test func progressAlwaysMovesForward() {
        var progress = CastProgress()
        for second in 600...1200 { progress.play(to: second, of: 1800) }
        #expect(abs(progress.value - 1200.0 / 1800) < 0.0001)
        var last = progress.value
        progress.play(to: 0, of: 1800)
        #expect(progress.value == last)
        var advances = 0
        for second in 1...1700 {
            progress.play(to: second, of: 1800)
            if progress.value > last, progress.value < 1 { advances += 1 }
            last = progress.value
        }
        #expect(advances == 1700)
        progress.play(to: 1800, of: 1800)
        #expect(abs(progress.value - 1) < 0.0001)
        progress.play(to: 5, of: 0)
        #expect(abs(progress.value - 1) < 0.0001)
    }

    @Test func loadingOnAnLGIsNotAnOutage() async throws {
        let tv = FakeTV("loading.test")
        tv.afterPlay("LG_TRANSITIONING")
        let manager = manager(tv)
        try await waitFor { manager.connectedDevice?.state == .buffering }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!manager.reconnecting && manager.connectedDevice?.state == .buffering)
        manager.stop()
    }

    @Test func relaySettingIsRemembered() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!CastingManager(defaults: defaults).useRelay)
        CastingManager(defaults: defaults).useRelay = true
        #expect(CastingManager(defaults: defaults).useRelay)
        CastingManager(defaults: defaults).useRelay = false
        #expect(!CastingManager(defaults: defaults).useRelay)
    }

    @Test func relayAnswersAtTheSameAddressAfterARestart() async throws {
        let relay = VideoProxyServer(upstream: FakeNetwork.session)
        let video = episode("restart-source.test")
        relay.restart()
        let url = try await relay.proxiedURL(for: video)
        let (stream, _) = try await relay.transportURL(for: url) { _ in }
        relay.restart()
        #expect(try await relay.address(of: stream) == stream)
        let (data, _) = try await URLSession.shared.data(from: stream)
        #expect(data.count == 376)
    }

    @Test func relayMovesWhenItsPortIsTaken() async throws {
        let taken = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(taken) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                #expect(bind(taken, $0, size) == 0 && listen(taken, 1) == 0 && getsockname(taken, $0, &size) == 0)
            }
        }
        let port = UInt16(bigEndian: address.sin_port)
        let relay = VideoProxyServer(upstream: FakeNetwork.session, port: port)
        let url = try await relay.proxiedURL(for: episode("taken-source.test"))
        #expect(url.port != Int(port))
        let (data, _) = try await URLSession.shared.data(from: url)
        #expect(String(decoding: data, as: UTF8.self).contains("#EXTM3U"))
    }

    @Test func briefRefusalsDoNotEndTheCast() async throws {
        let tv = FakeTV("refusals.test")
        tv.behaveLikeLG()
        tv.refuseOnce(["SetAVTransportURI": "501", "Play": "701", "Seek": "501"])
        let manager = manager(tv)
        var video = episode("refusals-source.test")
        video.startTime = 6
        manager.cast(video, relay: true)
        try await waitFor { manager.isPlaying && manager.position == 6 }
        // This TV never reports progress, which alone is no reason to reload.
        try await Task.sleep(for: .milliseconds(400))
        #expect(tv.loaded.count == 1 && tv.seeks == ["00:00:06"] && manager.error == nil)
        // While changing state the LG also claims it cannot seek at all (710).
        tv.refuseOnce(["Seek": "710"])
        manager.seek(9)
        try await waitFor { !manager.busy && manager.position == 9 }
        #expect(tv.loaded.count == 1 && tv.seeks == ["00:00:06", "00:00:09"] && manager.error == nil)
        manager.stop()
    }

    @Test func inaccurateTVIsNotCorrectedForever() async throws {
        let tv = FakeTV("inaccurate.test")
        tv.behaveLikeLG()
        tv.missJumps(near: 20, far: 20)
        let manager = manager(tv)
        manager.cast(episode("inaccurate-source.test", lengths: (900, 900)), relay: true)
        try await waitFor { manager.canSeek }
        manager.seek(600)
        try await waitFor { tv.seeks.count == 2 && manager.position == 620 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(tv.seeks.count == 2 && manager.position == 620)
        manager.stop()
    }

    @Test func relayedEpisodeReopensWhenTheTVCannotSeek() async throws {
        let tv = FakeTV("noseek.test")
        tv.behaveLikeLG(seeking: false)
        let manager = manager(tv)
        var video = episode("noseek-source.test")
        video.startTime = 6
        manager.cast(video, relay: true)
        // The second segment begins at 4 s, and the TV reports 2 s into it.
        try await waitFor { tv.loaded.count == 2 && manager.canSeek && manager.position == 6 }
        #expect(manager.duration == 11)
        let stream = try #require(tv.loaded.last.flatMap(URL.init(string:)))
        let (data, _) = try await URLSession.shared.data(from: stream)
        #expect(data.count == 188)
        manager.pause()
        try await waitFor { manager.connectedDevice?.state == .paused && !manager.busy }
        manager.seek(0)
        try await waitFor { tv.loaded.count == 3 && manager.canSeek && manager.position == 2 }
        #expect(manager.connectedDevice?.state == .paused && manager.error == nil)
        manager.stop()
    }

    private func movie(_ host: String, from start: Double) -> DetectedVideo {
        var video = DetectedVideo(title: "Movie", url: URL(string: "https://\(host)/a.mp4")!, quality: "MP4", isPreferred: true)
        video.startTime = start
        return video
    }

    @Test func directVideoSeeksOnceItIsPlaying() async throws {
        let tv = FakeTV("direct.test")
        let manager = manager(tv)
        try await Task.sleep(for: .milliseconds(60))
        tv.afterPlay("STOPPED", "TRANSITIONING", "PLAYING")
        manager.cast(movie("direct-source.test", from: 7))
        try await waitFor { !tv.seeks.isEmpty }
        try await Task.sleep(for: .milliseconds(150))
        #expect(tv.seeks == ["00:00:07"] && tv.loaded.count == 1)
        manager.cast(movie("direct-source.test", from: 0))
        try await waitFor { tv.loaded.count == 2 && manager.canSeek }
        try await Task.sleep(for: .milliseconds(150))
        #expect(tv.seeks.count == 1)
        manager.stop()
    }

    @Test func manualSeekReplacesTheStartPosition() async throws {
        let tv = FakeTV("manual.test")
        let manager = manager(tv)
        try await Task.sleep(for: .milliseconds(60))
        tv.afterPlay("PAUSED_PLAYBACK")
        manager.cast(movie("manual-source.test", from: 7))
        try await waitFor { manager.canSeek }
        manager.seek(3)
        try await waitFor { tv.seeks == ["00:00:03"] }
        tv.afterPlay("PLAYING")
        try await waitFor { manager.isPlaying }
        try await Task.sleep(for: .milliseconds(150))
        #expect(tv.seeks == ["00:00:03"])
        manager.stop()
    }

    @Test func screenStaysAwakeOnlyWhileRelaying() async throws {
        let tv = FakeTV("awake.test")
        tv.afterPlay("PLAYING")
        let manager = manager(tv)
        let video = episode("awake-source.test")
        manager.cast(video)
        try await waitFor { manager.canSeek }
        #expect(!manager.keepsAwake)
        manager.cast(video, relay: true)
        try await waitFor { tv.loaded.count == 2 && manager.canSeek }
        #expect(manager.keepsAwake)
        // A TV that stays unreachable must not drain the phone.
        tv.setOnline(false)
        try await waitFor { !manager.keepsAwake }
        #expect(manager.isCasting)
        tv.setOnline(true)
        try await waitFor { manager.keepsAwake }
        manager.stop()
        try await waitFor { !manager.isCasting }
        #expect(!manager.keepsAwake)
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

    @Test func castingContinuesFromThePagePosition() {
        let vm = BrowserViewModel()
        let url = URL(string: "https://example.org/a.m3u8")!
        let show = DetectedVideo(title: "Show", url: url, quality: "HLS", isPreferred: true, metadata: VideoMetadata(duration: 1500))
        #expect(vm.startTime(for: show) == 0)
        vm.recordPosition(190, for: url)
        #expect(vm.startTime(for: show) == 190)
        let other = DetectedVideo(title: "Show", url: URL(string: "https://example.org/b.m3u8")!, quality: "HLS", isPreferred: true)
        #expect(vm.startTime(for: other) == 0)
        // Barely started or already finished: play the whole video.
        vm.recordPosition(3, for: url)
        #expect(vm.startTime(for: show) == 0)
        vm.recordPosition(1495, for: url)
        #expect(vm.startTime(for: show) == 0)
        for invalid in [-1, .nan, .infinity, 1e12] as [Double] {
            vm.recordPosition(190, for: url)
            vm.recordPosition(invalid, for: url)
            #expect(vm.startTime(for: show) == 190)
        }
        vm.changeEpisode("EP 2")
        #expect(vm.startTime(for: show) == 0)
    }

    /// iOS 26 sliders write the released value once more, without a second end event.
    @Test func releasedSliderFollowsPlaybackAgain() {
        var slider = Scrubber()
        slider.move(to: 14.6)
        slider.move(to: 17.25)
        #expect(slider.preview == 17.25)
        #expect(slider.finish() == 17.25)
        slider.move(to: 17.25)
        #expect(slider.preview == nil)
        // A real drag may still pass through or end at the same place.
        slider.move(to: 20)
        #expect(slider.preview == 20)
        slider.move(to: 17.25)
        #expect(slider.preview == 17.25)
        #expect(slider.finish() == 17.25)
        #expect(slider.finish() == nil)
    }

    @Test func adHostMatchIsExact() {
        #expect(DetectedVideo.blocked(URL(string:"https://S1-A1.global-cdn.me./ad.mp4")!))
        #expect(!DetectedVideo.blocked(URL(string:"https://s1-a2.global-cdn.me/movie.mp4")!))
    }
}
