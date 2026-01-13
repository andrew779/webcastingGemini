import Foundation
import Network
import Combine

enum DLNAAction: String {
    case play = "Play"
    case pause = "Pause"
    case stop = "Stop"
}

/// Handles SSDP Discovery, XML Parsing, and AVTransport Control for DLNA Devices
class DLNAService {
    static let shared = DLNAService()
    
    // Published stream of discovered devices
    @Published var discoveredDevices: [CastDevice] = []
    
    private var connectionGroup: NWConnectionGroup?
    private var multicastListener: NWListener?
    private var isScanning = false
    
    // SSDP Configuration
    private let ssdpAddress = "239.255.255.250"
    private let ssdpPort: UInt16 = 1900
    
    // Timer to clear stale devices
    private var cleanupTimer: Timer?
    
    init() {}
    
    // MARK: - Discovery
    
    func startDiscovery() {
        guard !isScanning else { return }
        isScanning = true
        print("DLNAService: Starting Discovery...")
        
        setupMulticastListener()
        sendMSearch()
        
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            self?.sendMSearch()
        }
    }
    
    func stopDiscovery() {
        isScanning = false
        print("DLNAService: Stopping Discovery")
        
        multicastListener?.cancel()
        multicastListener = nil
        
        cleanupTimer?.invalidate()
        cleanupTimer = nil
    }
    
    // MARK: - Control (AVTransport)
    
    func loadMedia(url: URL, to device: CastDevice, completion: @escaping (Bool) -> Void) {
        guard let controlURL = device.controlURL else {
            completion(false)
            return
        }
        
        // 1. SetAVTransportURI
        let soapBody = """
        <u:SetAVTransportURI xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
            <InstanceID>0</InstanceID>
            <CurrentURI>\(url.absoluteString)</CurrentURI>
            <CurrentURIMetaData></CurrentURIMetaData>
        </u:SetAVTransportURI>
        """
        
        sendSOAPRequest(to: controlURL, action: "SetAVTransportURI", body: soapBody) { success in
            if success {
                // 2. Play
                self.sendAction(.play, to: device, completion: completion)
            } else {
                completion(false)
            }
        }
    }
    
    func sendAction(_ action: DLNAAction, to device: CastDevice, completion: @escaping (Bool) -> Void) {
        guard let controlURL = device.controlURL else {
            completion(false)
            return
        }
        
        let soapBody: String
        
        switch action {
        case .play:
            soapBody = """
            <u:Play xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
                <InstanceID>0</InstanceID>
                <Speed>1</Speed>
            </u:Play>
            """
        case .pause:
            soapBody = """
            <u:Pause xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
                <InstanceID>0</InstanceID>
            </u:Pause>
            """
        case .stop:
            soapBody = """
            <u:Stop xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
                <InstanceID>0</InstanceID>
            </u:Stop>
            """
        }
        
        sendSOAPRequest(to: controlURL, action: action.rawValue, body: soapBody, completion: completion)
    }
    
    private func sendSOAPRequest(to urlString: String, action: String, body: String, completion: @escaping (Bool) -> Void) {
        guard let url = URL(string: urlString) else {
            completion(false)
            return
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"urn:schemas-upnp-org:service:AVTransport:1#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        request.timeoutInterval = 5.0
        
        let envelope = """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
            <s:Body>
                \(body)
            </s:Body>
        </s:Envelope>
        """
        
        request.httpBody = envelope.data(using: .utf8)
        
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                print("DLNAService: SOAP Error (\(action)): \(error)")
                completion(false)
                return
            }
            
            if let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) {
                print("DLNAService: SOAP Success (\(action))")
                completion(true)
            } else {
                print("DLNAService: SOAP Failed (\(action)) - Status: \((response as? HTTPURLResponse)?.statusCode ?? 0)")
                if let data = data, let str = String(data: data, encoding: .utf8) {
                    print("Response: \(str)")
                }
                completion(false)
            }
        }.resume()
    }
    
    // MARK: - Networking (Network.framework)
    
    private func setupMulticastListener() {
        do {
            let parameters = NWParameters.udp
            parameters.allowLocalEndpointReuse = true
            guard let localEndpoint = NWEndpoint.Port(rawValue: ssdpPort) else { return }
            
            self.multicastListener = try NWListener(using: parameters, on: localEndpoint)
            
            self.multicastListener?.newConnectionHandler = { [weak self] newConnection in
                newConnection.start(queue: .global())
                self?.receive(on: newConnection)
            }
            
            self.multicastListener?.stateUpdateHandler = { state in
                // print("Listener state: \(state)")
            }
            
            self.multicastListener?.start(queue: .global())
            
        } catch {
            print("DLNAService: Failed to create listener: \(error)")
        }
    }
    
    private func sendMSearch() {
        let message = """
        M-SEARCH * HTTP/1.1\r
        HOST: \(ssdpAddress):\(ssdpPort)\r
        MAN: "ssdp:discover"\r
        MX: 3\r
        ST: urn:schemas-upnp-org:service:AVTransport:1\r
        \r
        """
        
        guard let data = message.data(using: .utf8) else { return }
        
        let host = NWEndpoint.Host(ssdpAddress)
        guard let port = NWEndpoint.Port(rawValue: ssdpPort) else { return }
        
        let parameters = NWParameters.udp
        let connection = NWConnection(host: host, port: port, using: parameters)
        
        connection.start(queue: .global())
        connection.send(content: data, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
    
    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] (data, context, isComplete, error) in
            if let data = data, !data.isEmpty, let message = String(data: data, encoding: .utf8) {
                self?.handleSSDPResponse(message, from: connection.endpoint)
            }
            
            if error == nil {
                self?.receive(on: connection)
            }
        }
    }
    
    // MARK: - Parsing
    
    private func handleSSDPResponse(_ response: String, from endpoint: NWEndpoint?) {
        let lines = response.components(separatedBy: "\r\n")
        var headers: [String: String] = [:]
        
        for line in lines {
            let parts = line.split(separator: ":", maxSplits: 1).map { String($0) }
            if parts.count == 2 {
                headers[parts[0].uppercased()] = parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        
        guard let location = headers["LOCATION"] else { return }
        let usn = headers["USN"] ?? location
        
        Task {
            await parseDeviceDescription(location: location, usn: usn)
        }
    }
    
    private func parseDeviceDescription(location: String, usn: String) async {
        guard let url = URL(string: location) else { return }
        
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            
            let parser = DeviceXMLParser(data: data)
            if parser.parse() {
                let friendlyName = parser.friendlyName ?? "Unknown Device"
                let modelName = parser.modelName ?? "Generic DLNA"
                
                // Construct Base URL if controlURL is relative
                let fullControlURL: String?
                if let control = parser.avTransportControlURL {
                    if control.hasPrefix("http") {
                        fullControlURL = control
                    } else {
                        fullControlURL = URL(string: control, relativeTo: url)?.absoluteString
                    }
                } else {
                    fullControlURL = nil
                }
                
                // Only add if we have a control URL (it's a renderer)
                guard let finalControlURL = fullControlURL else { return }
                
                let device = CastDevice(
                    uuid: usn,
                    name: friendlyName,
                    modelName: modelName,
                    host: url.host ?? "",
                    port: url.port ?? 80,
                    type: .dlna,
                    location: location,
                    controlURL: finalControlURL
                )
                
                DispatchQueue.main.async { [weak self] in
                    self?.addOrUpdateDevice(device)
                }
            }
            
        } catch {
            // print("DLNAService: Failed to fetch description: \(error)")
        }
    }
    
    private func addOrUpdateDevice(_ device: CastDevice) {
        if let index = discoveredDevices.firstIndex(where: { $0.uuid == device.uuid }) {
            discoveredDevices[index] = device
        } else {
            print("DLNAService: Found Device: \(device.name)")
            discoveredDevices.append(device)
        }
    }
}

// MARK: - Helper XML Parser
class DeviceXMLParser: NSObject, XMLParserDelegate {
    private let parser: XMLParser
    
    var friendlyName: String?
    var modelName: String?
    var avTransportControlURL: String?
    
    private var currentElement = ""
    private var foundAVTransport = false
    
    init(data: Data) {
        self.parser = XMLParser(data: data)
        super.init()
        self.parser.delegate = self
    }
    
    func parse() -> Bool {
        return parser.parse()
    }
    
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
        currentElement = elementName
    }
    
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        let content = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        
        if currentElement == "friendlyName" && friendlyName == nil {
            friendlyName = content
        } else if currentElement == "modelName" && modelName == nil {
            modelName = content
        } else if currentElement == "serviceType" {
            if content.contains("AVTransport") {
                foundAVTransport = true
            }
        } else if currentElement == "controlURL" && foundAVTransport && avTransportControlURL == nil {
            avTransportControlURL = content
            foundAVTransport = false
        }
    }
    
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "service" {
            foundAVTransport = false
        }
        currentElement = ""
    }
}
