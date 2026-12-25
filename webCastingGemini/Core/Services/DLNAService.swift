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

    init(session: URLSession = URLSession(configuration: .ephemeral), defaults: UserDefaults = .standard) {
        self.session = session
        self.defaults = defaults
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
        return try await locate(url) { Self.matches($0, saved: saved) }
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
        guard ["http","https"].contains(url.scheme), let host = url.host else { throw DLNAError.invalidResponse }
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: timeout))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw DLNAError.invalidResponse }
        let root = try XMLNode.parse(data)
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

    // SSDP replies arrive on the ephemeral source port. Keep the same unconnected
    // UDP socket for all responders, including TVs replying from another port.
    func startDiscovery() {
        guard discovery == nil else { return }
        discoveredDevices.removeAll()
        discoveryError = nil
        // A direct description request works even when SSDP multicast is unavailable.
        discoverSaved()
        discovery = Task {
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { discoveryError = DLNAError.unavailable.localizedDescription; return }
            defer { close(fd) }
            var destination = sockaddr_in()
            destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            destination.sin_family = sa_family_t(AF_INET)
            destination.sin_port = UInt16(1900).bigEndian
            destination.sin_addr.s_addr = inet_addr("239.255.255.250")
            var tick = 0
            var buffer = [UInt8](repeating: 0, count: 8192)
            while !Task.isCancelled {
                if tick % 100 == 0 {
                    // The saved TV may have been waking up when first asked.
                    if tick > 0 { discoverSaved() }
                    for target in ["device:MediaRenderer:1", "service:AVTransport:1"] {
                        let query = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 3\r\nST: urn:schemas-upnp-org:\(target)\r\n\r\n"
                        let count = withUnsafePointer(to: &destination) { address in
                            address.withMemoryRebound(to: sockaddr.self, capacity: 1) { ptr in
                                sendto(fd, query, query.utf8.count, MSG_DONTWAIT, ptr, socklen_t(MemoryLayout<sockaddr_in>.size))
                            }
                        }
                        if count < 0 { discoveryError = DLNAError.unavailable.localizedDescription }
                    }
                }
                for _ in 0..<16 {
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
                tick += 1
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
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
            guard let device = try? await describe(url), !Task.isCancelled else { return }
            if let saved, !Self.matches(device, saved: saved) { return }
            discoveryError = nil
            discoveredDevices.removeAll { $0.id == device.id }
            discoveredDevices.append(device)
        }
    }

    func stopDiscovery() {
        discovery?.cancel()
        discovery = nil
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
    }
}
