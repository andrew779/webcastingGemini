import Foundation
import Darwin
import Combine

enum DLNAError: LocalizedError {
    case invalidResponse, unavailable, fault(String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: String(localized: "No playback service found. Check the TV address.")
        case .unavailable: String(localized: "Can’t search for TVs. Check Local Network access.")
        case .fault(let code): String(localized: "The TV rejected this action (UPnP \(code)).")
        }
    }
}

// Preserve service boundaries and handle namespaced, split XML text.
private final class XMLNode: NSObject, XMLParserDelegate {
    var name = ""
    var text = ""
    var children = [XMLNode]()
    private var stack = [XMLNode]()

    static func parse(_ data: Data) throws -> XMLNode {
        let root = XMLNode()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = root
        guard parser.parse(), let first = root.children.first else { throw DLNAError.invalidResponse }
        return first
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        let node = XMLNode()
        node.name = elementName
        (stack.last ?? self).children.append(node)
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
    func parser(_ parser: XMLParser, foundCDATA data: Data) { stack.last?.text += String(decoding: data, as: UTF8.self) }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        stack.removeLast()
    }

    subscript(_ key: String) -> String? {
        children.first { $0.name == key }?.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func find(_ key: String) -> XMLNode? {
        if name == key { return self }
        for child in children {
            if let result = child.find(key) { return result }
        }
        return nil
    }
}

enum DLNACommand {
    case load(URL, title: String = "Video", mime: String? = nil, duration: Int? = nil), play, pause, stop, seek(Int), transport, position, actions

    var name: String {
        switch self {
        case .load: "SetAVTransportURI"
        case .play: "Play"
        case .pause: "Pause"
        case .stop: "Stop"
        case .seek: "Seek"
        case .transport: "GetTransportInfo"
        case .position: "GetPositionInfo"
        case .actions: "GetCurrentTransportActions"
        }
    }

    var timeout: TimeInterval {
        switch self {
        case .load, .play: return 25
        default: return 5
        }
    }

    var arguments: String {
        switch self {
        case .load(let url, let title, let mime, let duration):
            func escaped(_ value: String) -> String {
                value.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            }
            let uri = escaped(url.absoluteString)
            let length = duration.flatMap { $0 > 0 ? " duration=\"\(Self.clock($0))\"" : nil } ?? ""
            let type = mime ?? (url.pathExtension.lowercased() == "mp4" ? "video/mp4" : "*")
            let features = ["video/mp2t", "video/mp4"].contains(type) ? TransportStream.dlnaFeatures : "*"
            let metadata = """
            <DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/"><item id="1" parentID="0" restricted="1"><dc:title>\(escaped(title))</dc:title><upnp:class>object.item.videoItem</upnp:class><res protocolInfo="http-get:*:\(type):\(features)"\(length)>\(uri)</res></item></DIDL-Lite>
            """
            return "<CurrentURI>\(uri)</CurrentURI><CurrentURIMetaData>\(escaped(metadata))</CurrentURIMetaData>"
        case .play: return "<Speed>1</Speed>"
        case .seek(let seconds): return "<Unit>REL_TIME</Unit><Target>\(Self.clock(seconds))</Target>"
        default: return ""
        }
    }

    static func clock(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return String(format: "%02ld:%02ld:%02ld", s / 3600, s / 60 % 60, s % 60)
    }

    static func seconds(_ value: String?) -> Int? {
        guard let parts = value?.split(separator: ":", omittingEmptySubsequences: false), parts.count == 3,
              let h = Int(parts[0]), (0...99999).contains(h), let m = Int(parts[1]), (0..<60).contains(m),
              let s = Double(parts[2]), (0..<60).contains(s) else { return nil }
        return h * 3600 + m * 60 + Int(s)
    }
}

final class DLNAService {
    static let shared = DLNAService()
    @Published var discoveredDevices: [CastDevice] = []
    @Published var discoveryError: String?
    private var discovery: Task<Void, Never>?
    private var pending = [URL: Task<Void, Never>]()
    private let session: URLSession

    private let defaults: UserDefaults
    private let savedKey = "dlna.lastRenderer"
    var savedRenderer: [String:String]? { defaults.dictionary(forKey: savedKey) as? [String:String] }

    /// Looking for the player of a device that answered the search.
    @Published private(set) var examining = false
    private var examination: Task<Void, Never>? { didSet { examining = examination != nil } }
    private var candidates = [String]()
    private var examined = Set<String>()
    private var searchBegan: ContinuousClock.Instant?
    private let targets: () -> [sockaddr_in]

    init(session: URLSession = URLSession(configuration: .ephemeral), defaults: UserDefaults = .standard,
         targets: @escaping () -> [sockaddr_in] = { DLNAService.everyone() }) {
        self.session = session
        self.defaults = defaults
        self.targets = targets
    }

    static func target(_ host: String, port: UInt16 = 1900) -> sockaddr_in {
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = port.bigEndian
        target.sin_addr.s_addr = inet_addr(host)
        return target
    }

    private static let multicast = "239.255.255.250"

    /// iOS refuses the multicast address without a permission from Apple, but
    /// lets an app ask every address of the home network by itself.
    private static func everyone() -> [sockaddr_in] {
        var hosts = Set<UInt32>()
        for item in LocalNetwork.interfaces() where item.address >> 16 != 0xA9FE { // not self-assigned
            hosts.formUnion(neighbours(of: item.address, mask: item.mask))
        }
        return [target(multicast)] + hosts.sorted().map { host in
            var item = target("0.0.0.0")
            item.sin_addr.s_addr = host.bigEndian
            return item
        }
    }

    /// The other addresses of a network, or of the nearest part of a large one.
    static func neighbours(of address: UInt32, mask: UInt32) -> [UInt32] {
        let mask = max(mask, 0xFFFFFF00), first = address & mask, last = first | ~mask
        guard last - first > 2 else { return [] }
        return (first + 1..<last).filter { $0 != address }
    }

    func remember(_ device: CastDevice) {
        guard let location = device.location, let url = URL(string: location),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return }
        defaults.set(["url":location, "id":device.id, "name":device.name], forKey: savedKey)
    }

    func forgetRenderer() { defaults.removeObject(forKey: savedKey) }

    /// Accepts a bare IP address as well as a full description URL.
    static func address(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text.contains("://") ? text : "http://" + text),
              ["http", "https"].contains(url.scheme), url.host?.isEmpty == false else { return nil }
        return url
    }

    /// A TV without an identifier was saved under its address, which can change.
    private static func matches(_ device: CastDevice, saved: [String:String]) -> Bool {
        guard let id = saved["id"], id != saved["url"] else { return device.name == saved["name"] }
        return device.id == id
    }

    func locateSaved() async throws -> CastDevice {
        guard let saved = savedRenderer, let url = saved["url"].flatMap(URL.init(string:)) else { throw DLNAError.invalidResponse }
        do {
            return try await locate(url) { Self.matches($0, saved: saved) }
        } catch {
            // It may have a new address, which the running search can find.
            while true {
                try Task.checkCancellation()
                if let found = discoveredDevices.first(where: { Self.matches($0, saved: saved) }) { return found }
                guard let began = searchBegan, began.duration(to: .now) < .seconds(3) || examining || !candidates.isEmpty else { throw error }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Finds the TV at `url` even if it has moved to another port, as LG webOS
    /// does after a restart. Only that TV is asked, so this also works where
    /// multicast search is unavailable.
    func locate(_ url: URL, where matches: @escaping (CastDevice) -> Bool = { _ in true }) async throws -> CastDevice {
        do {
            let device = try await describe(url)
            if matches(device) { return device }
        } catch let error as URLError where error.code != .cannotConnectToHost {
            // Nothing answers there: the TV is off, or access was denied.
            throw error
        } catch {}
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { throw DLNAError.invalidResponse }
        let old = url.port ?? 1024
        let range = (1024..<2048).contains(old) ? 1024..<2048 : max(1, old - 64)..<min(65536, old + 65)
        var ports = range.filter { $0 != url.port }.sorted { abs($0 - old) < abs($1 - old) }.makeIterator()
        let deadline = ContinuousClock.now + .seconds(12)
        return try await withThrowingTaskGroup(of: CastDevice?.self) { group in
            defer { group.cancelAll() }
            func candidate() -> URL? {
                parts.port = ports.next()
                return parts.port == nil ? nil : parts.url
            }
            // Closed ports can take a second to refuse. This many at once covers
            // the whole range in time, and stays below iOS's limit of 256 files.
            for _ in 0..<96 {
                guard let next = candidate() else { break }
                group.addTask { try? await self.describe(next, timeout: 1) }
            }
            while let result = try await group.next() {
                if let device = result, matches(device) { return device }
                guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
                if let next = candidate() { group.addTask { try? await self.describe(next, timeout: 1) } }
            }
            try Task.checkCancellation()
            throw DLNAError.invalidResponse
        }
    }


    func describe(_ url: URL, timeout: TimeInterval = 5) async throws -> CastDevice {
        try Self.renderer(in: await description(at: url, timeout: timeout), at: url)
    }

    private func description(at url: URL, timeout: TimeInterval = 5) async throws -> XMLNode {
        guard ["http","https"].contains(url.scheme) else { throw DLNAError.invalidResponse }
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: timeout))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw DLNAError.invalidResponse }
        return try XMLNode.parse(data)
    }

    private static func renderer(in root: XMLNode, at url: URL) throws -> CastDevice {
        guard let host = url.host else { throw DLNAError.invalidResponse }
        let base = root["URLBase"].flatMap { URL(string: $0, relativeTo: url) } ?? url
        guard let device = root.find("device"), let services = device.find("serviceList") else { throw DLNAError.invalidResponse }
        for service in services.children {
            guard let type = service["serviceType"],
                  type.range(of: #"^urn:schemas-upnp-org:service:AVTransport:[0-9]+$"#, options: .regularExpression) != nil,
                  let path = service["controlURL"], !path.isEmpty,
                  let control = URL(string: path, relativeTo: base)?.absoluteURL,
                  control.host == host, ["http","https"].contains(control.scheme) else { continue }
            return CastDevice(uuid: device["UDN"] ?? url.absoluteString, name: device["friendlyName"] ?? host,
                              modelName: device["modelName"] ?? "DLNA", host: host, port: url.port ?? 80,
                              type: .dlna, location: url.absoluteString, controlURL: control.absoluteString, transportService: type)
        }
        throw DLNAError.invalidResponse
    }

    @discardableResult
    func send(_ command: DLNACommand, to device: CastDevice) async throws -> [String:String] {
        guard let url = device.controlURL.flatMap(URL.init(string:)) else { throw DLNAError.invalidResponse }
        var request = URLRequest(url: url, timeoutInterval: command.timeout)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        let type = device.transportService
        let name = command.name
        request.setValue("\"\(type)#\(name)\"", forHTTPHeaderField: "SOAPACTION")
        request.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
        <s:Body><u:\(name) xmlns:u="\(type)"><InstanceID>0</InstanceID>\(command.arguments)</u:\(name)></s:Body>
        </s:Envelope>
        """.utf8)
        let (data, response) = try await session.data(for: request)
        let root = try XMLNode.parse(data)
        if let fault = root.find("Fault") { throw DLNAError.fault(fault.find("errorCode")?.text ?? "Fault") }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let result = root.find(name + "Response") else { throw DLNAError.invalidResponse }
        var values = [String:String]()
        for child in result.children { values[child.name] = result[child.name] }
        return values
    }

    /// Whether the device may have a player besides the service that answered.
    /// Lamps, routers and printers say what they are and are left alone.
    private static func mayBeTV(_ root: XMLNode) -> Bool {
        guard let device = root.find("device") else { return true }
        return device["deviceType"]?.contains("dial-multiscreen-org") == true
            || device["manufacturer"]?.hasPrefix("LG") == true
    }

    // SSDP replies arrive on the ephemeral source port. Keep the same unconnected
    // UDP socket for all responders, including TVs replying from another port.
    func startDiscovery() {
        guard discovery == nil else { return }
        discoveredDevices.removeAll()
        discoveryError = nil
        examined.removeAll()
        searchBegan = .now
        // A direct description request works even when nothing answers the search.
        discoverSaved()
        discovery = Task {
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { discoveryError = DLNAError.unavailable.localizedDescription; return }
            defer { close(fd) }
            var tick = 0
            var waiting = [sockaddr_in]()
            var reached = false
            var buffer = [UInt8](repeating: 0, count: 8192)
            while !Task.isCancelled {
                // The TV or the viewer's permission may come a little later.
                if tick % (discoveredDevices.isEmpty ? 50 : 100) == 0 {
                    // The saved TV may have been waking up when first asked.
                    if tick > 0 { discoverSaved() }
                    waiting = targets()
                    reached = false
                }
                if !waiting.isEmpty {
                    for target in waiting.prefix(64) where Self.ask(target, from: fd) { reached = true }
                    waiting.removeFirst(min(64, waiting.count))
                    if waiting.isEmpty { discoveryError = reached ? nil : DLNAError.unavailable.localizedDescription }
                }
                for _ in 0..<32 {
                    var source = sockaddr_in()
                    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let count = withUnsafeMutablePointer(to: &source) { address in
                        address.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            recvfrom(fd, &buffer, buffer.count, MSG_DONTWAIT, $0, &size)
                        }
                    }
                    guard count > 0 else { break }
                    let message = String(decoding: buffer.prefix(count), as: UTF8.self)
                    if let url = Self.location(message), url.host == String(cString: inet_ntoa(source.sin_addr)) {
                        discover(url)
                    }
                }
                examineNext()
                tick += 1
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Asks one address for a player, and a single device for anything it has:
    /// on LG webOS only an unrelated service answers a direct question. It also
    /// ignores one that does not name the multicast address as its host.
    private static func ask(_ target: sockaddr_in, from fd: Int32) -> Bool {
        var target = target
        let everyone = target.sin_addr.s_addr == inet_addr(multicast)
        var sent = false
        for type in ["urn:schemas-upnp-org:device:MediaRenderer:1",
                     everyone ? "urn:schemas-upnp-org:service:AVTransport:1" : "upnp:rootdevice"] {
            let query = "M-SEARCH * HTTP/1.1\r\nHOST: \(multicast):1900\r\nMAN: \"ssdp:discover\"\r\nMX: \(everyone ? 3 : 1)\r\nST: \(type)\r\n\r\n"
            let count = withUnsafePointer(to: &target) { address in
                address.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, query, query.utf8.count, MSG_DONTWAIT, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if count >= 0 { sent = true }
        }
        return sent
    }

    static func location(_ message: String) -> URL? {
        guard message.hasPrefix("HTTP/1.1 200") else { return nil }
        for line in message.components(separatedBy: .newlines) where line.lowercased().hasPrefix("location:") {
            return URL(string: line.dropFirst(9).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    private func discoverSaved() {
        guard let saved = savedRenderer, let url = saved["url"].flatMap(URL.init(string:)) else { return }
        discover(url, saved: saved)
    }

    private func discover(_ url: URL, saved: [String:String]? = nil) {
        guard pending[url] == nil, !discoveredDevices.contains(where: { $0.location == url.absoluteString }) else { return }
        pending[url] = Task {
            defer { if !Task.isCancelled { pending[url] = nil } }
            do {
                let root = try await description(at: url)
                guard !Task.isCancelled else { return }
                if let device = try? Self.renderer(in: root, at: url) {
                    if let saved, !Self.matches(device, saved: saved) { return }
                    add(device)
                } else if saved == nil, Self.mayBeTV(root) { consider(url) }
            } catch let error as URLError where error.code != .cannotConnectToHost {
                // It does not answer after all.
            } catch {
                if saved == nil, !Task.isCancelled { consider(url) }
            }
        }
    }

    private func add(_ device: CastDevice) {
        discoveryError = nil
        discoveredDevices.removeAll { $0.id == device.id }
        discoveredDevices.append(device)
    }

    private func consider(_ url: URL) {
        guard let host = url.host, examined.insert(host).inserted else { return }
        candidates.append(host)
    }

    /// Looks for a player on the ports of one device at a time, since the open
    /// connections of an app are limited.
    private func examineNext() {
        guard examination == nil, !candidates.isEmpty else { return }
        let host = candidates.removeFirst()
        // Known already, or the saved TV, which is located when it is chosen.
        guard !discoveredDevices.contains(where: { $0.host == host }),
              savedRenderer?["url"].flatMap(URL.init(string:))?.host != host,
              let url = Self.address(host) else { return }
        examination = Task {
            let device = try? await locate(url)
            guard !Task.isCancelled else { return }
            if let device { add(device) }
            examination = nil
        }
    }

    func stopDiscovery() {
        discovery?.cancel()
        discovery = nil
        searchBegan = nil
        examination?.cancel()
        examination = nil
        candidates.removeAll()
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
    }
}
