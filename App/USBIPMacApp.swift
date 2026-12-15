import AppKit
import Common
import CoreAudio
import Darwin
import Dispatch
import IOKit
import Network
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import USBIPDCore

private extension USBDevice {
    var stableListID: String { "\(busID)-\(deviceID)" }
}

/// Starts the installed root daemon through launchd. macOS authorizes each
/// privileged start/stop with its standard administrator dialog.
private enum AdminUSBIPServer {
    private static let oldService = SMAppService.daemon(plistName: "com.tarekwqasfy.usbip.server.plist")
    private static let label = "com.tarekwqasfy.usbip.rootserver"
    private static let plistPath = "/Library/LaunchDaemons/com.tarekwqasfy.usbip.rootserver.plist"
    private static let helperPath = "/Library/Application Support/USBIPMac/USBIPMacServer"
    private static let bundledPlistPath = Bundle.main.bundleURL
        .appendingPathComponent("Contents/Library/LaunchDaemons/com.tarekwqasfy.usbip.rootserver.plist").path
    private static let portFileName = "USBIPMac/server-port"

    static func start(port: UInt16) throws {
        let configURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(portFileName)
        try FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let configData = Data("\(port)\n".utf8)
        if FileManager.default.fileExists(atPath: configURL.path) {
            // Some macOS home folders have an inherited ACL denying deletion in
            // ~/Library/Application Support. Data.write(.atomic) replaces the
            // file by renaming a temporary file and fails with EPERM there.
            // The port is a single short line, so truncate/write the existing,
            // user-owned config file in place instead.
            let handle = try FileHandle(forWritingTo: configURL)
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: configData)
            try handle.synchronize()
            try handle.close()
        } else {
            try configData.write(to: configURL)
        }

        guard isInstalled else { throw installRequiredError() }
        try ensureDaemonPlistInstalled()
        // Remove a stale SMAppService registration from older releases. On
        // macOS 26, BTM can report it enabled while failing to resolve its path.
        try? oldService.unregister()
        let command = "if /bin/launchctl print system/\(label) >/dev/null 2>&1; then /bin/launchctl kickstart -k system/\(label); else /bin/launchctl bootstrap system \(shellQuote(plistPath)) && /bin/launchctl kickstart -k system/\(label); fi"
        try runAdministratorCommand(command)
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if isRunning(port: port) { return }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw NSError(domain: "USBIPAdminServer", code: 6,
                      userInfo: [NSLocalizedDescriptionKey: "USB/IP launchd helper was started, but TCP port \(port) is not listening. Check ~/Library/Application Support/USBIPMac/daemon.log and /var/log/com.tarekwqasfy.usbip.server.log."])
    }

    static func stop(port: UInt16) throws {
        guard isInstalled else { return }
        try runAdministratorCommand("/bin/launchctl kill SIGTERM system/\(label) >/dev/null 2>&1 || true")
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if !isRunning(port: port) { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    static var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: helperPath) && FileManager.default.fileExists(atPath: bundledPlistPath)
    }

    static var authorizationState: String { isInstalled ? "installed" : "notInstalled" }

    static func requestSetup() throws {
        guard isInstalled else { throw installRequiredError() }
        try ensureDaemonPlistInstalled()
        try? oldService.unregister()
        let command = "/bin/launchctl print system/\(label) >/dev/null 2>&1 || /bin/launchctl bootstrap system \(shellQuote(plistPath))"
        try runAdministratorCommand(command)
    }

    /// Recreate the system copy from the signed app payload when it was
    /// removed or an installer update left the LaunchDaemon unregistered.
    private static func ensureDaemonPlistInstalled() throws {
        if !FileManager.default.fileExists(atPath: plistPath) {
            let command = "/usr/bin/install -o root -g wheel -m 644 \(shellQuote(bundledPlistPath)) \(shellQuote(plistPath))"
            try runAdministratorCommand(command)
        }
        guard FileManager.default.fileExists(atPath: plistPath) else {
            throw NSError(domain: "USBIPAdminServer", code: 9,
                          userInfo: [NSLocalizedDescriptionKey: "The USB/IP LaunchDaemon plist could not be restored from the app bundle."])
        }
    }

    private static func installRequiredError() -> NSError {
        NSError(domain: "USBIPAdminServer", code: 3,
                userInfo: [NSLocalizedDescriptionKey: "The USB/IP root helper is not installed. Reinstall MacUSBIP from the signed PKG, then try again."])
    }

    private static func runAdministratorCommand(_ command: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "do shell script \(appleQuote(command)) with administrator privileges"]
        let errors = Pipe()
        process.standardError = errors
        do { try process.run() }
        catch { throw NSError(domain: "USBIPAdminServer", code: 7,
                              userInfo: [NSLocalizedDescriptionKey: "Could not open the macOS administrator prompt: \(error.localizedDescription)"]) }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "USBIPAdminServer", code: 8,
                          userInfo: [NSLocalizedDescriptionKey: message.isEmpty ? "Administrator authorization failed or was cancelled." : message])
        }
    }

    private static func shellQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private static func appleQuote(_ value: String) -> String { "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

    static func isRunning(port: UInt16) -> Bool {
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { return false }
        let connection = NWConnection(
            to: .hostPort(host: "127.0.0.1", port: endpointPort),
            using: .tcp
        )
        let resultLock = NSLock()
        let completed = DispatchSemaphore(value: 0)
        var result: Bool?
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                resultLock.lock(); result = true; resultLock.unlock()
                completed.signal()
            case .failed, .cancelled:
                resultLock.lock(); result = false; resultLock.unlock()
                completed.signal()
            default:
                break
            }
        }
        connection.start(queue: .global(qos: .utility))
        guard completed.wait(timeout: .now() + 1) == .success else {
            connection.cancel()
            return false
        }
        resultLock.lock()
        let isReady = result ?? false
        resultLock.unlock()
        connection.cancel()
        return isReady
    }

}

private final class USBIPControlServer {
    private let listener: NWListener
    private let token: Data
    private let discovery = IOKitDeviceDiscovery()
    private let boundDevices = BoundDeviceStore()
    private let lock = NSLock()
    private var server: ServerCoordinator?
    private var serverPort: UInt16?

    init(port: UInt16, tokenFile: String, loopbackOnly: Bool) throws {
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "USBIPControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid control port"])
        }
        let tokenValue = try String(contentsOfFile: tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard tokenValue.utf8.count >= 32 else {
            throw NSError(domain: "USBIPControl", code: 2, userInfo: [NSLocalizedDescriptionKey: "Control token must contain at least 32 bytes"])
        }
        token = Data(tokenValue.utf8)
        if loopbackOnly {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: endpointPort)
            listener = try NWListener(using: parameters)
        } else {
            listener = try NWListener(using: .tcp, on: endpointPort)
        }
    }

    func start() throws {
        let ready = DispatchSemaphore(value: 0)
        let stateLock = NSLock()
        var result: Result<Void, Error>?
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                stateLock.lock(); result = .success(()); stateLock.unlock(); ready.signal()
            case .failed(let error):
                stateLock.lock(); result = .failure(error); stateLock.unlock(); ready.signal()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        listener.start(queue: .global(qos: .userInitiated))
        guard ready.wait(timeout: .now() + 5) == .success else {
            listener.cancel()
            throw NSError(domain: "USBIPControl", code: 3, userInfo: [NSLocalizedDescriptionKey: "Timed out starting the remote control listener"])
        }
        stateLock.lock()
        let finalResult = result
        stateLock.unlock()
        try finalResult?.get()
    }

    func stop() {
        listener.cancel()
        stopUSBIPServer()
    }

    func startUSBIPServer(port: UInt16) throws {
        lock.lock()
        defer { lock.unlock() }
        guard server == nil else {
            throw NSError(domain: "USBIPControl", code: 4, userInfo: [NSLocalizedDescriptionKey: "USB/IP server is already running on port \(serverPort ?? 0)"])
        }
        let coordinator = makeUSBIPServer(port: port, discovery: discovery, boundDevices: boundDevices)
        coordinator.onError = { error in NSLog("USB/IP control server error: %@", error.localizedDescription) }
        try coordinator.start()
        server = coordinator
        serverPort = port
        UserDefaults.standard.set(String(port), forKey: "USBIPMac.ServerPort")
    }

    func stopUSBIPServer() {
        lock.lock()
        let current = server
        server = nil
        serverPort = nil
        lock.unlock()
        guard let current else { return }
        do { try current.stop() }
        catch { NSLog("USB/IP control server stop failed: %@", error.localizedDescription) }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: .global(qos: .userInitiated))
        receive(connection, accumulated: Data())
    }

    private func receive(_ connection: NWConnection, accumulated: Data) {
        guard accumulated.count <= 1_048_576 else {
            send(connection, status: 413, contentType: "application/json", body: json(["error": "request too large"]))
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let self else { connection.cancel(); return }
            if let error {
                self.send(connection, status: 400, contentType: "application/json", body: self.json(["error": error.localizedDescription]))
                return
            }
            var combined = accumulated
            if let data { combined.append(data) }
            guard let headerRange = combined.range(of: Data("\r\n\r\n".utf8)) else {
                if complete {
                    self.send(connection, status: 400, contentType: "application/json", body: self.json(["error": "malformed HTTP request"]))
                } else {
                    self.receive(connection, accumulated: combined)
                }
                return
            }
            let headerData = combined[..<headerRange.lowerBound]
            guard let headerText = String(data: headerData, encoding: .utf8) else {
                self.send(connection, status: 400, contentType: "application/json", body: self.json(["error": "invalid HTTP headers"]))
                return
            }
            let lines = headerText.components(separatedBy: "\r\n")
            let requestParts = lines.first?.split(separator: " ") ?? []
            guard requestParts.count >= 2 else {
                self.send(connection, status: 400, contentType: "application/json", body: self.json(["error": "invalid HTTP request line"]))
                return
            }
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                let pair = line.split(separator: ":", maxSplits: 1).map(String.init)
                if pair.count == 2 { headers[pair[0].trimmingCharacters(in: .whitespaces).lowercased()] = pair[1].trimmingCharacters(in: .whitespaces) }
            }
            let bodyStart = headerRange.upperBound
            let contentLength = Int(headers["content-length"] ?? "0") ?? 0
            guard contentLength >= 0, contentLength <= 65_536 else {
                self.send(connection, status: 413, contentType: "application/json", body: self.json(["error": "invalid content length"]))
                return
            }
            guard combined.count - bodyStart >= contentLength else {
                if complete {
                    self.send(connection, status: 400, contentType: "application/json", body: self.json(["error": "truncated HTTP body"]))
                } else {
                    self.receive(connection, accumulated: combined)
                }
                return
            }
            let body = Data(combined[bodyStart..<(bodyStart + contentLength)])
            let response = self.route(
                method: String(requestParts[0]), path: String(requestParts[1]),
                authorization: headers["authorization"] ?? "", body: body)
            self.send(connection, status: response.status, contentType: response.contentType, body: response.body)
        }
    }

    private func route(method: String, path: String, authorization: String, body: Data) -> (status: Int, contentType: String, body: Data) {
        guard let value = authorization.split(separator: " ", maxSplits: 1).last,
              constantTimeEqual(Data(value.utf8), token) else {
            return (401, "application/json", json(["error": "unauthorized"]))
        }
        let input = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        switch (method, path) {
        case ("GET", "/health"):
            lock.lock(); let running = server != nil; let port = serverPort; lock.unlock()
            return (200, "application/json", json(["ok": true, "appVersion": Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "unknown", "serverRunning": running, "serverPort": port as Any? ?? NSNull()]))
        case ("GET", "/logs"):
            return (200, "text/plain; charset=utf-8", Data(collectControlLogs().utf8))
        case ("GET", "/devices"):
            do {
                let devices = try discovery.discoverDevices().map { device in
                    let id = "\(device.busID)-\(device.deviceID)"
                    let problem = usbDeviceShareProblem(device, busID: id)
                    return ["id": id, "busID": device.busID, "deviceID": device.deviceID,
                     "vendorID": device.vendorID, "productID": device.productID,
                     "shareable": problem == nil, "shareProblem": problem as Any? ?? NSNull(),
                     "manufacturer": device.manufacturerString as Any? ?? NSNull(),
                     "product": device.productString as Any? ?? NSNull()] as [String: Any]
                }
                return (200, "application/json", json(devices))
            } catch { return (500, "application/json", json(["error": error.localizedDescription])) }
        case ("GET", "/shared"):
            return (200, "application/json", json(boundDevices.boundDevices()))
        case ("GET", "/settings"):
            return settingsResponse()
        case ("POST", "/settings"):
            if let enabled = input["debugLogging"] as? Bool {
                UserDefaults.standard.set(enabled, forKey: "USBIPMac.DebugLogging")
                Logger.forceDebugLogging = enabled
                USBIPSetDebugLogging(enabled ? 1 : 0)
            }
            if let port = input["serverPort"] as? Int, (1...65535).contains(port) {
                UserDefaults.standard.set(String(port), forKey: "USBIPMac.ServerPort")
            }
            if let address = input["serverAddress"] as? String, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                UserDefaults.standard.set(address, forKey: "USBIPMac.ServerAddress")
            }
            return settingsResponse()
        case ("POST", "/share"), ("POST", "/unshare"):
            guard let id = input["id"] as? String, !id.isEmpty else { return (400, "application/json", json(["error": "missing device id"])) }
            do {
                if method == "POST", path == "/share" {
                    let devices = try discovery.discoverDevices()
                    guard devices.contains(where: { "\($0.busID)-\($0.deviceID)" == id }) else {
                        return (404, "application/json", json(["error": "local USB device not found", "id": id]))
                    }
                    try setUSBDeviceShared(id, shared: true, store: boundDevices)
                } else {
                    try setUSBDeviceShared(id, shared: false, store: boundDevices)
                }
                return (200, "application/json", json(["id": id, "shared": path == "/share", "devices": boundDevices.boundDevices()]))
            } catch {
                let code = (error as NSError).domain == "USBIPMac.Share" ? 409 : 500
                return (code, "application/json", json(["error": error.localizedDescription]))
            }
        case ("GET", "/server/status"):
            lock.lock(); let running = server != nil; let port = serverPort; lock.unlock()
            return (200, "application/json", json(["running": running, "port": port as Any? ?? NSNull()]))
        case ("POST", "/server/start"):
            guard let port = input["port"] as? Int ?? Int(UserDefaults.standard.string(forKey: "USBIPMac.ServerPort") ?? "3240"), (1...65535).contains(port) else {
                return (400, "application/json", json(["error": "invalid USB/IP port"]))
            }
            do { try startUSBIPServer(port: UInt16(port)); return (200, "application/json", json(["running": true, "port": port])) }
            catch { return (409, "application/json", json(["error": error.localizedDescription])) }
        case ("POST", "/server/stop"):
            stopUSBIPServer()
            return (200, "application/json", json(["running": false]))
        case ("POST", "/server/restart"):
            stopUSBIPServer()
            let port = input["port"] as? Int ?? Int(UserDefaults.standard.string(forKey: "USBIPMac.ServerPort") ?? "3240") ?? 3240
            guard (1...65535).contains(port) else { return (400, "application/json", json(["error": "invalid USB/IP port"])) }
            do { try startUSBIPServer(port: UInt16(port)); return (200, "application/json", json(["running": true, "port": port])) }
            catch { return (409, "application/json", json(["error": error.localizedDescription])) }
        default:
            return (404, "application/json", json(["error": "unknown route", "method": method, "path": path]))
        }
    }

    private func settingsResponse() -> (status: Int, contentType: String, body: Data) {
        let settings: [String: Any] = [
            "debugLogging": UserDefaults.standard.bool(forKey: "USBIPMac.DebugLogging"),
            "serverPort": Int(UserDefaults.standard.string(forKey: "USBIPMac.ServerPort") ?? "3240") ?? 3240,
            "serverAddress": UserDefaults.standard.string(forKey: "USBIPMac.ServerAddress") ?? "127.0.0.1:3240"
        ]
        return (200, "application/json", json(settings))
    }

    private func collectControlLogs() -> String {
        var sections: [String] = []
        if let path = ProcessInfo.processInfo.environment["USBIP_DIAGNOSTIC_LOG_PATH"], !path.isEmpty {
            do {
                let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
                defer { try? handle.close() }
                let size = try handle.seekToEnd()
                let limit: UInt64 = 2_000_000
                try handle.seek(toOffset: size > limit ? size - limit : 0)
                let data = handle.readDataToEndOfFile()
                sections.append("=== USB/IP service stdout/stderr (last 2 MB) ===\n" + String(decoding: data, as: UTF8.self))
            } catch {
                sections.append("=== USB/IP service stdout/stderr ===\nCould not read diagnostic log: \(error.localizedDescription)")
            }
        }
        sections.append("=== macOS unified log (last 30 minutes) ===\n" + Model.collectSystemLog())
        return sections.joined(separator: "\n\n")
    }

    private func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var mismatch: UInt8 = 0
        for index in lhs.indices { mismatch |= lhs[index] ^ rhs[index] }
        return mismatch == 0
    }

    private func json(_ value: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data(#"{"error":"JSON encoding failed"}"#.utf8)
    }

    private func send(_ connection: NWConnection, status: Int, contentType: String, body: Data) {
        let reason = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found", 409: "Conflict", 413: "Payload Too Large", 500: "Internal Server Error"][status] ?? "Error"
        var response = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n".utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}

@_silgen_name("USBIPList") private func USBIPList(_ address: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
@_silgen_name("USBIPInspect") private func USBIPInspect(_ address: UnsafePointer<CChar>, _ busID: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
@_silgen_name("USBIPDiscover") private func USBIPDiscover() -> UnsafeMutablePointer<CChar>?
@_silgen_name("USBIPSetDebugLogging") private func USBIPSetDebugLogging(_ enabled: Int32)
@_silgen_name("USBIPAttach") private func USBIPAttach(_ address: UnsafePointer<CChar>, _ ids: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
@_silgen_name("USBIPDetach") private func USBIPDetach() -> UnsafeMutablePointer<CChar>?
@_silgen_name("USBIPAudioStart") private func USBIPAudioStart(_ address: UnsafePointer<CChar>, _ busID: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
@_silgen_name("USBIPAudioStop") private func USBIPAudioStop() -> UnsafeMutablePointer<CChar>?
@_silgen_name("USBIPAudioStatus") private func USBIPAudioStatus() -> UnsafeMutablePointer<CChar>?
@_silgen_name("USBIPFree") private func USBIPFree(_ value: UnsafeMutablePointer<CChar>)

struct RemoteDevice: Decodable, Identifiable, Hashable {
    let path: String
    let busID: String
    let vendor: UInt16
    let product: UInt16
    let interfaces: [[UInt8]]?
    var id: String { busID }
    var title: String { typeName }
    var identifier: String { String(format: "%04X:%04X", vendor, product) }
    var typeName: String {
        let names = Set((interfaces ?? []).compactMap { interface -> String? in
            guard interface.count >= 3 else { return nil }
            let name = usbDeviceTypeName(interface[0], subclass: interface[1], protocolCode: interface[2])
            return name == "USB-Gerät" ? nil : name
        })
        if names.count == 1 { return names.first! }
        if names.count > 1 { return "Multifunktionsgerät" }
        return "USB-Gerät"
    }
    enum CodingKeys: String, CodingKey { case path = "Path", busID = "BusID", vendor = "Vendor", product = "Product", interfaces = "Interfaces" }
}

private func remoteInterfaceTypes(configurationHex: String?) -> [String] {
    guard let configurationHex, configurationHex.count.isMultiple(of: 2) else { return [] }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(configurationHex.count / 2)
    var cursor = configurationHex.startIndex
    while cursor < configurationHex.endIndex {
        let next = configurationHex.index(cursor, offsetBy: 2)
        guard let byte = UInt8(configurationHex[cursor..<next], radix: 16) else { return [] }
        bytes.append(byte)
        cursor = next
    }
    var types = Set<String>()
    var offset = 0
    while offset + 2 <= bytes.count {
        let length = Int(bytes[offset])
        guard length >= 2, offset + length <= bytes.count else { break }
        if bytes[offset + 1] == 4, length >= 9 {
            let name = usbDeviceTypeName(bytes[offset + 5], subclass: bytes[offset + 6], protocolCode: bytes[offset + 7])
            if name != "USB-Gerät" { types.insert(name) }
        }
        offset += length
    }
    return types.sorted()
}

private struct RemoteDeviceStrings: Decodable {
    let manufacturerName: String?
    let productName: String?
    let configurationDescriptorHex: String?
}

private struct RemoteInspection: Decodable {
    let descriptors: RemoteDeviceStrings?
    let error: String?
}

private func usbDeviceTypeName(_ deviceClass: UInt8, subclass: UInt8 = 0, protocolCode: UInt8 = 0) -> String {
    switch deviceClass {
    case 0x01: return "Audio"
    case 0x02, 0x0A: return "Netzwerk / Kommunikation"
    case 0x03:
        if subclass == 1 && protocolCode == 1 { return "Tastatur" }
        if subclass == 1 && protocolCode == 2 { return "Maus" }
        return "Eingabegerät (HID)"
    case 0x05: return "Gamecontroller"
    case 0x06: return "Kamera / Bildgerät"
    case 0x07: return "Drucker"
    case 0x08: return "Massenspeicher"
    case 0x09: return "USB-Hub"
    case 0x0B: return "Smartcard-Leser"
    case 0x0E: return "Video"
    case 0x0F: return "Gesundheitsgerät"
    case 0x10: return "Audio/Video"
    case 0xE0: return "Drahtlosgerät"
    case 0xFF: return "Herstellerspezifisches Gerät"
    default: return "USB-Gerät"
    }
}

private func localUSBDeviceTypeName(_ device: USBDevice) -> String {
    let descriptorType = usbDeviceTypeName(device.deviceClass, subclass: device.deviceSubClass, protocolCode: device.deviceProtocol)
    if descriptorType != "USB-Gerät" { return descriptorType }

    let description = "\(device.manufacturerString ?? "") \(device.productString ?? "")".lowercased()
    if description.contains("keyboard") || description.contains("tastatur") { return "Tastatur" }
    if description.contains("mouse") || description.contains("maus") { return "Maus" }
    if description.contains("flash") || description.contains("disk") || description.contains("storage") || description.contains("stick") { return "Massenspeicher" }
    if description.contains("camera") || description.contains("kamera") { return "Kamera / Bildgerät" }
    if description.contains("printer") || description.contains("drucker") { return "Drucker" }
    return "USB-Gerät"
}

private func localUSBDeviceTitle(_ device: USBDevice) -> String {
    if let name = combinedUSBName(device.manufacturerString, device.productString) { return name }
    return localUSBDeviceTypeName(device)
}

private func combinedUSBName(_ manufacturer: String?, _ product: String?) -> String? {
    let maker = manufacturer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let model = product?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !maker.isEmpty && !model.isEmpty {
        if model.caseInsensitiveCompare(maker) == .orderedSame || model.lowercased().hasPrefix(maker.lowercased() + " ") {
            return model
        }
        return "\(maker) \(model)"
    }
    return model.isEmpty ? (maker.isEmpty ? nil : maker) : model
}

struct NearbyServer: Decodable, Identifiable {
    let address: String
    let devices: Int
    var id: String { address }
}

private struct EngineReply: Decodable {
    let devices: [RemoteDevice]?
    let servers: [NearbyServer]?
    let scanned: Int?
    let error: String?
}

private struct AudioReply: Decodable {
    let ok: Bool?
    let error: String?
    let direction: String?
    let endpoint: UInt8?
    let sampleRate: Int?
    let channels: Int?
    let halPCMPort: Int?
    let running: Bool?
    let starting: Bool?
}

private enum AdminAudioHAL {
    static let identifier = "com.tarekwasfy.usbip.audio.device"
    private static var priorOutput: AudioDeviceID?
    private static var priorSystemOutput: AudioDeviceID?
    static let destination = URL(fileURLWithPath: "/Library/Audio/Plug-Ins/HAL/MacUSBIPAudio.driver", isDirectory: true)
    private static let installMarker = URL(fileURLWithPath: "/Library/Preferences/com.tarekwasfy.usbip.audio-installed")
    private static let backup = URL(fileURLWithPath: "/Library/Audio/Plug-Ins/HAL/MacUSBIPAudio.driver.macusbip-backup", isDirectory: true)
    private static let previousOutputKey = "USBIPMac.AudioPreviousOutputUID"
    private static let previousSystemOutputKey = "USBIPMac.AudioPreviousSystemOutputUID"

    @discardableResult
    static func installFromBundle() throws -> Bool {
        guard let source = Bundle.main.resourceURL?.appendingPathComponent("MacUSBIPAudio.driver", isDirectory: true),
              FileManager.default.fileExists(atPath: source.appendingPathComponent("Contents/Info.plist").path),
              FileManager.default.fileExists(atPath: source.appendingPathComponent("Contents/MacOS/MacUSBIPAudio").path) else {
            throw NSError(domain: "USBIPAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "The signed virtual audio driver is missing from this app build."])
        }
        // Avoid restarting Core Audio when it already has the exact driver
        // bundled with this app. If an older MacUSBIP version is loaded, replace
        // it before streaming; the old two-channel plugin cannot expose the
        // four-channel M4 input/output layout used by the current relay.
        if isAvailable, bundlesMatch(source, destination) {
            try selectAsDefaultOutput()
            return false
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            guard let existing = NSDictionary(contentsOf: destination.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
                  existing["CFBundleIdentifier"] as? String == "com.tarekwasfy.usbip.audio" else {
                throw NSError(domain: "USBIPAudio", code: 7, userInfo: [NSLocalizedDescriptionKey: "A different HAL driver already occupies the MacUSBIP install path. It was left untouched."])
            }
            if bundlesMatch(source, destination) && isRootOwned(destination) && isReadableByCoreAudio(destination) {
                try runAdministratorCommand("/bin/launchctl kickstart -k system/com.apple.audio.coreaudiod")
                let existingDeadline = Date().addingTimeInterval(15)
                while Date() < existingDeadline {
                    if isAvailable {
                        try selectAsDefaultOutput()
                        return false
                    }
                    Thread.sleep(forTimeInterval: 0.25)
                }
                throw NSError(domain: "USBIPAudio", code: 4, userInfo: [NSLocalizedDescriptionKey: "The installed MacUSBIP HAL bundle is present but Core Audio has not exposed it."])
            }
            // A prior installation may have preserved another HAL bundle as a
            // backup. If our own installed driver and its ownership marker are
            // already present, reuse that working driver rather than entering
            // the replacement path (which must never overwrite the backup).
            if bundlesMatch(source, destination),
               FileManager.default.fileExists(atPath: backup.path),
               isRootOwned(destination), isReadableByCoreAudio(destination) {
                try runAdministratorCommand("/bin/launchctl kickstart -k system/com.apple.audio.coreaudiod")
                let reuseDeadline = Date().addingTimeInterval(15)
                while Date() < reuseDeadline {
                    if isAvailable {
                        try selectAsDefaultOutput()
                        return false
                    }
                    Thread.sleep(forTimeInterval: 0.25)
                }
                throw NSError(domain: "USBIPAudio", code: 4,
                              userInfo: [NSLocalizedDescriptionKey: "The preserved MacUSBIP HAL driver did not appear in Core Audio after restart."])
            }
        }
        if FileManager.default.fileExists(atPath: backup.path) && !wasInstalledByMacUSBIP {
            throw NSError(domain: "USBIPAudio", code: 8, userInfo: [NSLocalizedDescriptionKey: "A previous HAL backup already exists. The installer will not overwrite it."])
        }
        let staging = destination.deletingLastPathComponent().appendingPathComponent("MacUSBIPAudio.installing", isDirectory: true)
        var command = "/bin/rm -rf \(shellQuote(staging.path)) && /usr/bin/ditto \(shellQuote(source.path)) \(shellQuote(staging.path)) && /usr/sbin/chown -R root:wheel \(shellQuote(staging.path)) && /bin/chmod -R u+rwX,go+rX \(shellQuote(staging.path))"
        if FileManager.default.fileExists(atPath: destination.path) && !wasInstalledByMacUSBIP {
            command += " && /bin/mv \(shellQuote(destination.path)) \(shellQuote(backup.path))"
        } else if FileManager.default.fileExists(atPath: destination.path) {
            command += " && /bin/rm -rf \(shellQuote(destination.path))"
        }
        command += " && /bin/mv \(shellQuote(staging.path)) \(shellQuote(destination.path)) && /usr/bin/touch \(shellQuote(installMarker.path)) && /bin/launchctl kickstart -k system/com.apple.audio.coreaudiod"
        try runAdministratorCommand(command)
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if isAvailable {
                try selectAsDefaultOutput()
                return true
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw NSError(domain: "USBIPAudio", code: 4, userInfo: [NSLocalizedDescriptionKey: "The HAL driver was installed, but Core Audio has not exposed the virtual device yet. Check Audio MIDI Setup and restart Core Audio if needed."])
    }

    static func uninstallFromSystem() throws {
        guard FileManager.default.fileExists(atPath: installMarker.path) else { return }
        var command = "/bin/rm -rf \(shellQuote(destination.path))"
        if FileManager.default.fileExists(atPath: backup.path) {
            command += " && /bin/mv \(shellQuote(backup.path)) \(shellQuote(destination.path))"
        }
        command += " && /bin/rm -f \(shellQuote(installMarker.path)) && /bin/launchctl kickstart -k system/com.apple.audio.coreaudiod"
        try runAdministratorCommand(command)
    }

    static var wasInstalledByMacUSBIP: Bool {
        FileManager.default.fileExists(atPath: installMarker.path)
    }

    private static func runAdministratorCommand(_ command: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "do shell script \(appleQuote(command)) with administrator privileges"]
        let errors = Pipe()
        process.standardError = errors
        do { try process.run() }
        catch { throw NSError(domain: "USBIPAudio", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not start the macOS audio driver installer: \(error.localizedDescription)"]) }
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "USBIPAudio", code: 3, userInfo: [NSLocalizedDescriptionKey: message.isEmpty ? "Administrator authorization failed." : message])
        }
    }

    private static func bundlesMatch(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lhsInfo = try? Data(contentsOf: lhs.appendingPathComponent("Contents/Info.plist")),
              let rhsInfo = try? Data(contentsOf: rhs.appendingPathComponent("Contents/Info.plist")),
              lhsInfo == rhsInfo,
              let lhsExecutable = try? Data(contentsOf: lhs.appendingPathComponent("Contents/MacOS/MacUSBIPAudio")),
              let rhsExecutable = try? Data(contentsOf: rhs.appendingPathComponent("Contents/MacOS/MacUSBIPAudio")) else { return false }
        return lhsExecutable == rhsExecutable
    }

    private static func isRootOwned(_ url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let owner = attributes[.ownerAccountID] as? NSNumber else { return false }
        return owner.intValue == 0
    }

    private static func isReadableByCoreAudio(_ bundle: URL) -> Bool {
        let executable = bundle.appendingPathComponent("Contents/MacOS/MacUSBIPAudio")
        let infoPlist = bundle.appendingPathComponent("Contents/Info.plist")
        guard let executableAttributes = try? FileManager.default.attributesOfItem(atPath: executable.path),
              let executablePermissions = executableAttributes[.posixPermissions] as? NSNumber,
              let plistAttributes = try? FileManager.default.attributesOfItem(atPath: infoPlist.path),
              let plistPermissions = plistAttributes[.posixPermissions] as? NSNumber else { return false }
        // CoreAudio runs as a separate system account, not as the installing user
        // or the wheel group. It therefore needs world read/execute on the driver
        // and world read on its metadata before it can load the plug-in.
        return executablePermissions.intValue & 0o005 == 0o005
            && plistPermissions.intValue & 0o004 == 0o004
    }

    static var isAvailable: Bool {
        audioDeviceID != nil
    }

    static func restoreDefaultOutput() {
        // CoreAudio device IDs can change when the HAL plugin is replaced or
        // coreaudiod restarts. Resolve the saved UID against the current device
        // list first; the cached AudioDeviceID may point at the removed plugin.
        let value = UserDefaults.standard.string(forKey: previousOutputKey).flatMap(audioDeviceID(forUID:)) ?? priorOutput
        let systemValue = UserDefaults.standard.string(forKey: previousSystemOutputKey).flatMap(audioDeviceID(forUID:)) ?? priorSystemOutput
        if var value {
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            _ = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &value)
        }
        if var systemValue {
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            _ = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &systemValue)
        }
        self.priorOutput = nil
        self.priorSystemOutput = nil
        UserDefaults.standard.removeObject(forKey: previousOutputKey)
        UserDefaults.standard.removeObject(forKey: previousSystemOutputKey)
    }

    private static func selectAsDefaultOutput() throws {
        guard let device = audioDeviceID else { throw NSError(domain: "USBIPAudio", code: 4, userInfo: [NSLocalizedDescriptionKey: "The MacUSBIP virtual output is not available."]) }
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        func currentDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var value = AudioDeviceID(0)
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            guard AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &value) == noErr else { return nil }
            return value
        }
        guard let previous = currentDevice(kAudioHardwarePropertyDefaultOutputDevice) else {
            throw NSError(domain: "USBIPAudio", code: 5, userInfo: [NSLocalizedDescriptionKey: "Could not read the current macOS audio output."])
        }
        guard let previousSystem = currentDevice(kAudioHardwarePropertyDefaultSystemOutputDevice) else {
            throw NSError(domain: "USBIPAudio", code: 5, userInfo: [NSLocalizedDescriptionKey: "Could not read the current macOS system audio output."])
        }
        priorOutput = previous
        priorSystemOutput = previousSystem
        if let uid = deviceUID(previous) {
            UserDefaults.standard.set(uid, forKey: previousOutputKey)
        }
        if let uid = deviceUID(previousSystem) {
            UserDefaults.standard.set(uid, forKey: previousSystemOutputKey)
        }
        func setDevice(_ value: AudioDeviceID, selector: AudioObjectPropertySelector) -> OSStatus {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var selected = value
            return AudioObjectSetPropertyData(systemObject, &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &selected)
        }
        guard setDevice(device, selector: kAudioHardwarePropertyDefaultOutputDevice) == noErr else {
            throw NSError(domain: "USBIPAudio", code: 6, userInfo: [NSLocalizedDescriptionKey: "Could not select the MacUSBIP virtual audio output."])
        }
        guard setDevice(device, selector: kAudioHardwarePropertyDefaultSystemOutputDevice) == noErr else {
            _ = setDevice(previous, selector: kAudioHardwarePropertyDefaultOutputDevice)
            throw NSError(domain: "USBIPAudio", code: 6, userInfo: [NSLocalizedDescriptionKey: "Could not select the MacUSBIP virtual system audio output."])
        }
    }

    private static func deviceUID(_ device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func audioDeviceID(forUID wantedUID: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioDeviceID>.size) else { return nil }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices) == noErr else { return nil }
        return devices.first { deviceUID($0) == wantedUID }
    }

    private static var audioDeviceID: AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioDeviceID>.size) else { return nil }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices) == noErr else { return nil }
        return devices.first { device in
            var uidAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var uid: Unmanaged<CFString>?
            var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(device, &uidAddress, 0, nil, &uidSize, &uid) == noErr,
                  let value = uid?.takeRetainedValue() as String? else { return false }
            return value == identifier
        }
    }

    private static func shellQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private static func appleQuote(_ value: String) -> String { "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
}

private func usbDeviceShareProblem(_ device: USBDevice, busID: String) -> String? {
    switch DeviceOwnershipInspector().ownership(of: device) {
    case .unbound:
        return nil
    case .kernelDriver, .userspaceProcess, .partiallyClaimed:
        // The authorized root server captures the device only when a remote client
        // actually attaches. The UI can therefore mark an occupied device as shared.
        return nil
    case .noInterfaces:
        return "The required USB interface 0 is unavailable on this Mac."
    }
}

private func setUSBDeviceShared(_ busID: String, shared: Bool, store: BoundDeviceStore) throws {
    if shared {
        guard let device = try IOKitDeviceDiscovery().discoverDevices().first(where: { $0.stableListID == busID }) else {
            throw NSError(domain: "USBIPMac.Share", code: 1, userInfo: [NSLocalizedDescriptionKey: "USB device \(busID) is no longer connected."])
        }
        if let problem = usbDeviceShareProblem(device, busID: busID) {
            throw NSError(domain: "USBIPMac.Share", code: 2, userInfo: [NSLocalizedDescriptionKey: "USB device \(busID) cannot be shared: \(problem)"])
        }
        try store.bind(busID)
    } else {
        try store.unbind(busID)
    }
}

private func makeUSBIPServer(port: UInt16, discovery: IOKitDeviceDiscovery, boundDevices: BoundDeviceStore) -> ServerCoordinator {
	let tcp = TCPServer(maxConnections: 10, connectionTimeout: 45)
	let config = ServerConfig(port: Int(port), logLevel: .warning)
	return ServerCoordinator(networkService: tcp, deviceDiscovery: discovery, config: config, boundDevices: boundDevices)
}

enum Page: String, CaseIterable, Identifiable {
    case connect = "Connect"
    case share = "Share"
    case activity = "Activity"
    var id: String { rawValue }
    var symbol: String {
        switch self { case .connect: "arrow.down.circle"; case .share: "arrow.up.circle"; case .activity: "clock.arrow.circlepath" }
    }
}

@MainActor final class Model: ObservableObject {
    @Published var page: Page = .connect
    @Published var serverAddress = UserDefaults.standard.string(forKey: "USBIPMac.ServerAddress") ?? "127.0.0.1:3240"
    @Published var remoteDevices: [RemoteDevice] = []
    @Published var remoteDeviceNames: [String: String] = [:]
    @Published var remoteDeviceTypes: [String: String] = [:]
    @Published var identifyingRemoteDevices = Set<String>()
    @Published var nearbyServers: [NearbyServer] = []
    @Published var selectedRemote = Set<String>()
    @Published var attached = Set<String>()
    @Published var localDevices: [USBDevice] = []
    @Published var sharedLocal = Set<String>()
    @Published var localShareProblems: [String: String] = [:]
    @Published var serverPort = UserDefaults.standard.string(forKey: "USBIPMac.ServerPort") ?? "3240"
    @Published var isSharing = false
    @Published var audioBusID: String?
    @Published var audioStarting = false
    @Published var audioError: String?
    private var audioMonitor: Timer?
    @Published var isBusy = false
    @Published var isScanningLocal = false
    @Published var status = "Ready"
    @Published var activity: [String] = ["USB/IP Client opened"]
    @Published var debugLogging = UserDefaults.standard.bool(forKey: "USBIPMac.DebugLogging")
    @Published var isExportingDiagnostics = false

    private let discovery = IOKitDeviceDiscovery()
    private let boundDevices = BoundDeviceStore()
    private var server: ServerCoordinator?

    init() {
        Logger.forceDebugLogging = debugLogging
        USBIPSetDebugLogging(debugLogging ? 1 : 0)
        isSharing = AdminUSBIPServer.isRunning(port: UInt16(serverPort) ?? 3240)
        reloadLocalDevices()
    }

    private func record(_ message: String) {
        status = message
        activity.insert(message, at: 0)
        activity = Array(activity.prefix(30))
    }

    private static func userFacingTransferError(_ error: Error) -> String {
        let message = error.localizedDescription
        let status = message.range(of: #"USB transfer status -?[0-9]+"#, options: .regularExpression)
            .flatMap { Int(message[$0].split(separator: " ").last ?? "") }
        if message.contains("GET_DESCRIPTOR type=1") && status == -16 {
            return "The sharing Mac returned EBUSY (-16) while reading the remote USB device descriptor. Attach stopped before macOS USB enumeration; check device access and the sharing Mac's USB/IP log."
        }
        if status == -16 {
            return "The host returned EBUSY (-16) during USB transfer. The host's detailed log can distinguish a failed exclusive open from a busy IOKit transfer."
        }
        if status == -1 {
            return "macOS denied access to the USB device (EPERM -1). The host needs USB device access before it can serve this device."
        }
        if status == -32 {
            return "The host USB device stalled the control request (EPIPE -32). The device or its local driver rejected this request."
        }
        if status == -71 {
            return "The host rejected the USB control request (EPROTO -71). Check that its USB device access path is available."
        }
        return message
    }

    func setDebugLogging(_ enabled: Bool) {
        debugLogging = enabled
        UserDefaults.standard.set(enabled, forKey: "USBIPMac.DebugLogging")
        Logger.forceDebugLogging = enabled
        USBIPSetDebugLogging(enabled ? 1 : 0)
        record(enabled ? "Detailed USB/IP logging enabled" : "Detailed USB/IP logging disabled")
    }

    func exportDiagnostics() {
        let panel = NSSavePanel()
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = "USBIPMac-Debug-\(stamp).log"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isExportingDiagnostics = true
        record("Collecting USB/IP diagnostics…")
        let activitySnapshot = activity
        let serverSnapshot = serverAddress
        let localSnapshot = localDevices.map {
            "\($0.busID)-\($0.deviceID) \(String(format: "%04X:%04X", $0.vendorID, $0.productID)) \($0.productString ?? "")"
        }
        let remoteSnapshot = remoteDevices.map { "\($0.busID) \($0.identifier) \($0.path)" }
        let enabled = debugLogging
        Task.detached(priority: .utility) { [weak self] in
            let systemLog = Self.collectSystemLog()
            let info = Bundle.main.infoDictionary ?? [:]
            let report = [
                "USB/IP macOS diagnostic report",
                "created: \(ISO8601DateFormatter().string(from: Date()))",
                "app version: \(info["CFBundleShortVersionString"] ?? "unknown") (\(info["CFBundleVersion"] ?? "unknown"))",
                "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
                "debug logging enabled: \(enabled)",
                "selected server: \(serverSnapshot)",
                "local USB devices:\n\(localSnapshot.joined(separator: "\n"))",
                "remote USB devices:\n\(remoteSnapshot.joined(separator: "\n"))",
                "recent app activity:\n\(activitySnapshot.reversed().joined(separator: "\n"))",
                "unified system log (last 30 minutes):\n\(systemLog)"
            ].joined(separator: "\n\n")
            do {
                try report.write(to: url, atomically: true, encoding: .utf8)
                await MainActor.run { [weak self] in
                    self?.isExportingDiagnostics = false
                    self?.record("Diagnostic log saved: \(url.lastPathComponent)")
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.isExportingDiagnostics = false
                    self?.record("Could not save diagnostic log: \(error.localizedDescription)")
                }
            }
        }
    }

    nonisolated static func collectSystemLog() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = [
            "show", "--last", "30m", "--style", "compact", "--info", "--debug",
            "--predicate", "subsystem BEGINSWITH[c] \"com.usbipd\" OR process CONTAINS[c] \"USBIPMac\""
        ]
        let output = Pipe()
        let errorOutput = Pipe()
        process.standardOutput = output
        process.standardError = errorOutput
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                let errorData = errorOutput.fileHandleForReading.readDataToEndOfFile()
                let details = String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return "Unable to read macOS unified log (exit \(process.terminationStatus)): \(details)"
            }
            return String(decoding: data, as: UTF8.self)
        } catch {
            return "Unable to read macOS unified log: \(error.localizedDescription)"
        }
    }

    private nonisolated static func call(_ function: (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?, _ value: String) throws -> EngineReply {
        guard let pointer = value.withCString(function) else { throw NSError(domain: "USBIPMac", code: 1, userInfo: [NSLocalizedDescriptionKey: "USB/IP engine did not respond."]) }
        defer { USBIPFree(pointer) }
        let response = try JSONDecoder().decode(EngineReply.self, from: Data(String(cString: pointer).utf8))
        if let error = response.error { throw NSError(domain: "USBIPMac", code: 2, userInfo: [NSLocalizedDescriptionKey: error]) }
        return response
    }

    private nonisolated static func inspectRemote(_ address: String, busID: String) throws -> RemoteInspection {
        guard let pointer = address.withCString({ host in busID.withCString { USBIPInspect(host, $0) } }) else {
            throw NSError(domain: "USBIPMac", code: 1, userInfo: [NSLocalizedDescriptionKey: "USB/IP inspect did not respond."])
        }
        defer { USBIPFree(pointer) }
        let response = try JSONDecoder().decode(RemoteInspection.self, from: Data(String(cString: pointer).utf8))
        if let error = response.error {
            throw NSError(domain: "USBIPMac", code: 2, userInfo: [NSLocalizedDescriptionKey: error])
        }
        return response
    }

    func reloadLocalDevices() {
        guard !isScanningLocal else { return }
        isScanningLocal = true
        record("Scanning USB devices connected to this Mac…")
        let discovery = self.discovery
        Task {
            do {
                let discovered = try await Task.detached(priority: .userInitiated) {
                    try discovery.discoverDevices()
                }.value
                var seen = Set<String>()
                self.localDevices = discovered.filter { seen.insert("\($0.busID)-\($0.deviceID)").inserted }
                self.localShareProblems = Dictionary(uniqueKeysWithValues: self.localDevices.compactMap { device in
                    let id = "\(device.busID)-\(device.deviceID)"
                    return usbDeviceShareProblem(device, busID: id).map { (id, $0) }
                })
                let bound = Set(self.boundDevices.boundDevices())
                let unavailable = bound.intersection(self.localShareProblems.keys)
                var cleared = Set<String>()
                for id in unavailable {
                    do { try self.boundDevices.unbind(id); cleared.insert(id) }
                    catch { self.record("Could not remove unavailable device \(id) from sharing: \(error.localizedDescription)") }
                }
                self.sharedLocal = bound.subtracting(cleared)
                self.isScanningLocal = false
                self.record("Found \(self.localDevices.count) USB device(s) connected to this Mac")
                if !cleared.isEmpty {
                    self.record("Removed \(cleared.count) unavailable device(s) from sharing; check each device's interface status before trying again")
                }
            } catch {
                self.localDevices = []
                self.isScanningLocal = false
                self.record("Could not read local USB devices: \(error.localizedDescription)")
            }
        }
    }

    func setShared(_ device: USBDevice, shared: Bool) {
        let id = "\(device.busID)-\(device.deviceID)"
        do {
            try setUSBDeviceShared(id, shared: shared, store: boundDevices)
            sharedLocal = Set(boundDevices.boundDevices())
            let name = device.productString ?? "USB device"
            record(shared ? "Sharing enabled for \(name)" : "Stopped sharing \(name)")
        } catch { record("Could not update sharing: \(error.localizedDescription)") }
    }

    func startSharing() {
        guard !isSharing else { return }
        guard let port = UInt16(serverPort), port > 0 else { record("Enter a valid port from 1 to 65535"); return }
        isBusy = true
        record("macOS will ask for administrator authorization to access shared USB hardware…")
        Task.detached {
            do {
                try AdminUSBIPServer.start(port: port)
                await MainActor.run {
                    self.isBusy = false
                    self.isSharing = true
                    UserDefaults.standard.set(String(port), forKey: "USBIPMac.ServerPort")
                    self.record("Privileged USB/IP server is listening on port \(port)")
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.record("Could not start the privileged USB/IP server: \(error.localizedDescription)")
                }
            }
        }
    }

    func stopSharing() {
        guard isSharing else { return }
        let port = UInt16(serverPort) ?? 3240
        isBusy = true
        Task.detached {
            do {
                try AdminUSBIPServer.stop(port: port)
                await MainActor.run {
                    self.isBusy = false
                    self.isSharing = false
                    self.record("Sharing server stopped; macOS USB drivers can reclaim captured devices.")
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.record("Could not stop the privileged USB/IP server: \(error.localizedDescription)")
                }
            }
        }
    }

    func refreshRemote() {
        let address = serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { record("Enter a USB/IP server address"); return }
        isBusy = true
        Task.detached { [weak self] in
            do {
                let result = try Self.call(USBIPList, address)
                var names: [String: String] = [:]
                var types = Dictionary(uniqueKeysWithValues: (result.devices ?? []).map { ($0.busID, $0.typeName) })
                // DEVLIST may omit interface classes for composite devices that
                // macOS currently owns. Inspect those descriptors once so audio
                // selects the HAL route instead of timing out in generic attach.
                for device in result.devices ?? [] where types[device.busID] == "USB-Gerät" {
                    if let inspection = try? Self.inspectRemote(address, busID: device.busID),
                       let descriptors = inspection.descriptors {
                        if let name = combinedUSBName(descriptors.manufacturerName, descriptors.productName) {
                            names[device.busID] = name
                        }
                        let interfaceTypes = remoteInterfaceTypes(configurationHex: descriptors.configurationDescriptorHex)
                        if interfaceTypes.contains("Audio") { types[device.busID] = "Audio" }
                        else if interfaceTypes.count == 1 { types[device.busID] = interfaceTypes[0] }
                        else if !interfaceTypes.isEmpty { types[device.busID] = "Multifunktionsgerät" }
                    }
                }
                let resolvedNames = names
                let resolvedTypes = types
                await MainActor.run { [weak self] in
                    self?.remoteDevices = result.devices ?? []
                    self?.remoteDeviceNames = resolvedNames
                    self?.remoteDeviceTypes = resolvedTypes
                    self?.selectedRemote.formIntersection(Set(result.devices?.map(\.busID) ?? []))
                    self?.record("Found \(result.devices?.count ?? 0) remote device(s)")
                    self?.isBusy = false
                }
            } catch { await MainActor.run { [weak self] in self?.record(error.localizedDescription); self?.isBusy = false } }
        }
    }

    func identifyRemote(_ device: RemoteDevice) {
        guard !isBusy, !identifyingRemoteDevices.contains(device.busID) else { return }
        identifyingRemoteDevices.insert(device.busID)
        isBusy = true
        let address = serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        record("Reading the USB name for \(device.busID)…")
        Task.detached { [weak self] in
            do {
                let result = try Self.inspectRemote(address, busID: device.busID)
                let names = result.descriptors
                let discoveredName = combinedUSBName(names?.manufacturerName, names?.productName)
                let discoveredTypes = remoteInterfaceTypes(configurationHex: names?.configurationDescriptorHex)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if let discoveredName { self.remoteDeviceNames[device.busID] = discoveredName }
                    if discoveredTypes.contains("Audio") { self.remoteDeviceTypes[device.busID] = "Audio" }
                    else if discoveredTypes.count == 1 { self.remoteDeviceTypes[device.busID] = discoveredTypes[0] }
                    else if !discoveredTypes.isEmpty { self.remoteDeviceTypes[device.busID] = "Multifunktionsgerät" }
                    self.identifyingRemoteDevices.remove(device.busID)
                    self.record(discoveredName.map { "Read USB name: \($0)" } ?? "No USB manufacturer or product name was provided; showing device type and ID.")
                    self.isBusy = false
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.identifyingRemoteDevices.remove(device.busID)
                    self?.record("Could not read USB name for \(device.busID): \(error.localizedDescription)")
                    self?.isBusy = false
                }
            }
        }
    }

    func findServers() {
        isBusy = true
        record("Searching the local network…")
        Task.detached { [weak self] in
            do {
                guard let pointer = USBIPDiscover() else { throw NSError(domain: "USBIPMac", code: 3, userInfo: [NSLocalizedDescriptionKey: "Network scan did not respond."]) }
                defer { USBIPFree(pointer) }
                let result = try JSONDecoder().decode(EngineReply.self, from: Data(String(cString: pointer).utf8))
                await MainActor.run { [weak self] in
                    var seen = Set<String>()
                    let servers = (result.servers ?? []).filter { seen.insert($0.address).inserted }
                    self?.nearbyServers = servers
                    self?.record("Scanned \(result.scanned ?? 0) addresses; found \(servers.count) server(s)")
                    self?.isBusy = false
                }
            } catch { await MainActor.run { [weak self] in self?.record(error.localizedDescription); self?.isBusy = false } }
        }
    }

    func attachSelected() {
        let ids = selectedRemote.subtracting(attached)
        guard !ids.isEmpty else { record("Choose a remote device first"); return }
        let selectedDevices = remoteDevices.filter { ids.contains($0.busID) }
        let audioDevices = selectedDevices.filter { remoteDeviceTypes[$0.busID] == "Audio" || $0.typeName == "Audio" }
        if !audioDevices.isEmpty {
            guard audioDevices.count == 1, selectedDevices.count == 1, let audioDevice = audioDevices.first else {
                record("Select an audio device by itself; it uses the virtual HAL audio route.")
                return
            }
            selectedRemote.remove(audioDevice.busID)
            startSystemAudio(to: audioDevice)
            return
        }
        let includesMassStorage = selectedDevices.contains { $0.typeName == "Massenspeicher" }
        isBusy = true
        let address = serverAddress
        let list = ids.sorted().joined(separator: ",")
        record("ATTACH_BEGIN server=\(address) busIDs=\(list)")
        Task.detached { [weak self] in
            do {
                let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<EngineReply, Error>) in
                    DispatchQueue.global().async {
                        guard let pointer = address.withCString({ host in list.withCString { USBIPAttach(host, $0) } }) else { continuation.resume(throwing: NSError(domain: "USBIPMac", code: 1)); return }
                        defer { USBIPFree(pointer) }
                        do {
                            let response = try JSONDecoder().decode(EngineReply.self, from: Data(String(cString: pointer).utf8))
                            if let error = response.error { throw NSError(domain: "USBIPMac", code: 2, userInfo: [NSLocalizedDescriptionKey: error]) }
                            continuation.resume(returning: response)
                        } catch { continuation.resume(throwing: error) }
                    }
                }
                await MainActor.run { [weak self] in
                    self?.attached.formUnion(result.devices?.map(\.busID) ?? [])
                    if includesMassStorage {
                        self?.record("USB/IP bridge active for mass storage. macOS has not confirmed a disk or mounted volume yet; Finder visibility requires successful SCSI discovery.")
                    } else {
                        self?.record("Remote USB device attached")
                    }
                    self?.isBusy = false
                }
            } catch { await MainActor.run { [weak self] in self?.record("ATTACH_FAILED server=\(address) busIDs=\(list) error=\(Self.userFacingTransferError(error)) details=\(error.localizedDescription)"); self?.isBusy = false } }
        }
    }

    func detachAll() {
        isBusy = true
        let stoppingAudio = audioBusID != nil
        audioMonitor?.invalidate()
        audioMonitor = nil
        Task.detached { [weak self] in
            let pointer = USBIPDetach()
            var error: String?
            if let pointer { defer { USBIPFree(pointer) }; error = (try? JSONDecoder().decode(EngineReply.self, from: Data(String(cString: pointer).utf8)))?.error }
            if stoppingAudio {
                do { try AdminAudioHAL.uninstallFromSystem() }
                catch let failure { error = "HAL removal failed: \(failure.localizedDescription)" }
                AdminAudioHAL.restoreDefaultOutput()
            }
            let finalError = error
            await MainActor.run { [weak self] in
                self?.attached.removeAll()
                if self?.audioBusID != nil {
                    self?.audioBusID = nil
                    AdminAudioHAL.restoreDefaultOutput()
                }
                self?.record(finalError ?? "All remote devices detached")
                self?.isBusy = false
            }
        }
    }

    func startSystemAudio(to device: RemoteDevice) {
        guard !audioStarting, audioBusID == nil else { return }
        audioStarting = true
        audioError = nil
        let address = serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        record("ATTACH_BEGIN server=\(address) busID=\(device.busID) transport=virtual-audio")
        record("ATTACH_AUDIO_BEGIN busID=\(device.busID); preparing the HAL audio route")
        record("Preparing MacUSBIP virtual output and USB audio stream…")
        Task.detached { [weak self] in
            do {
                try AdminAudioHAL.installFromBundle()
                let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<AudioReply, Error>) in
                    DispatchQueue.global().async {
                        guard let pointer = address.withCString({ host in device.busID.withCString { USBIPAudioStart(host, $0) } }) else {
                            continuation.resume(throwing: NSError(domain: "USBIPAudio", code: 5, userInfo: [NSLocalizedDescriptionKey: "USB/IP audio engine did not respond."]))
                            return
                        }
                        defer { USBIPFree(pointer) }
                        do {
                            let response = try JSONDecoder().decode(AudioReply.self, from: Data(String(cString: pointer).utf8))
                            if let error = response.error { throw NSError(domain: "USBIPAudio", code: 6, userInfo: [NSLocalizedDescriptionKey: error]) }
                            continuation.resume(returning: response)
                        } catch { continuation.resume(throwing: error) }
                    }
                }
                await MainActor.run { [weak self] in
                    self?.audioBusID = device.busID
                    self?.attached.insert(device.busID)
                    self?.audioStarting = false
                    self?.monitorAudioStream()
                    self?.record("ATTACH_READY busID=\(device.busID) transport=virtual-audio; system audio is streaming at 48 kHz.")
                    if let direction = result.direction { self?.record(direction) }
                }
            } catch {
                try? AdminAudioHAL.uninstallFromSystem()
                AdminAudioHAL.restoreDefaultOutput()
                await MainActor.run { [weak self] in
                    self?.audioStarting = false
                    self?.audioError = error.localizedDescription
                    self?.record("USB audio setup failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func stopSystemAudio() {
        guard audioBusID != nil else { return }
        let detachedBusID = audioBusID
        audioStarting = true
        audioMonitor?.invalidate()
        audioMonitor = nil
        Task.detached { [weak self] in
            let pointer = USBIPAudioStop()
            let error: String?
            if let pointer {
                defer { USBIPFree(pointer) }
                error = (try? JSONDecoder().decode(AudioReply.self, from: Data(String(cString: pointer).utf8)))?.error
            } else { error = "USB/IP audio engine did not respond." }
            var removalError: String?
            do { try AdminAudioHAL.uninstallFromSystem() }
            catch { removalError = "HAL removal failed: \(error.localizedDescription)" }
            AdminAudioHAL.restoreDefaultOutput()
            let finalError = error
            let finalRemovalError = removalError
            await MainActor.run { [weak self] in
                self?.audioBusID = nil
                if let detachedBusID { self?.attached.remove(detachedBusID) }
                self?.audioStarting = false
                self?.audioError = finalError ?? finalRemovalError
                self?.record(finalRemovalError ?? finalError ?? "DETACH_READY busID=\(detachedBusID ?? "unknown") transport=virtual-audio; the prior audio outputs were restored.")
            }
        }
    }

    private func monitorAudioStream() {
        audioMonitor?.invalidate()
        audioMonitor = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.audioBusID != nil, let pointer = USBIPAudioStatus() else { return }
                defer { USBIPFree(pointer) }
                guard let reply = try? JSONDecoder().decode(AudioReply.self, from: Data(String(cString: pointer).utf8)),
                      reply.running == false, reply.starting == false,
                      let failure = reply.error, !failure.isEmpty else { return }
                self.record("USB audio stream ended: \(failure). Restoring audio output and cleaning up the temporary HAL driver.")
                self.stopSystemAudio()
            }
        }
    }
}

@main struct USBIPMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = Model()
    @State private var showSystemSetup = false
    @State private var didCheckSystemSetup = false

    init() {
        if let status = Self.runCLIIfRequested() {
            Darwin.exit(status)
        }
    }

    private static func runCLIIfRequested() -> Int32? {
        var args = Array(CommandLine.arguments.dropFirst())
        guard args.first == "--usbip-cli" else { return nil }
        args.removeFirst()
        let debug = args.contains("--debug")
        let controlLoopback = args.contains("--control-loopback")
        args.removeAll { $0 == "--debug" || $0 == "--control-loopback" }
        Logger.forceDebugLogging = debug
        USBIPSetDebugLogging(debug ? 1 : 0)

        func write(_ value: String) {
            FileHandle.standardOutput.write(Data((value + "\n").utf8))
        }
        func diagnosticDescription(_ error: Error) -> String {
            let value = error as NSError
            let reason = value.localizedFailureReason.map { " reason=\($0)" } ?? ""
            let suggestion = value.localizedRecoverySuggestion.map { " suggestion=\($0)" } ?? ""
            let underlying = (value.userInfo[NSUnderlyingErrorKey] as? NSError)
                .map { " underlying=\($0.domain)(\($0.code)) \($0.localizedDescription)" } ?? ""
            return "\(value.domain)(\(value.code)): \(value.localizedDescription)\(reason)\(suggestion)\(underlying)"
        }
        func errorText(_ value: String) -> String? {
            guard let data = value.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return object["error"] as? String
        }
        func take(_ pointer: UnsafeMutablePointer<CChar>?) -> String? {
            guard let pointer else { return nil }
            defer { USBIPFree(pointer) }
            return String(cString: pointer)
        }
        func detach() -> String {
            take(USBIPDetach()) ?? #"{"error":"detach API returned no response"}"#
        }
        func waitForSignal(_ shutdown: @escaping () -> Void, monitor: ((inout UInt64?, inout UInt64?) -> Bool)? = nil) -> Never {
            signal(SIGINT, SIG_IGN)
            signal(SIGTERM, SIG_IGN)
            let lock = NSLock()
            var stopped = false
            let handler = {
                lock.lock()
                let shouldStop = !stopped
                stopped = true
                lock.unlock()
                if shouldStop { shutdown() }
            }
            let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
            let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
            interrupt.setEventHandler(handler: handler)
            terminate.setEventHandler(handler: handler)
            interrupt.resume()
            terminate.resume()
            if let monitor {
                DispatchQueue.global().async {
                    var lastPackets: UInt64?
                    var lastBytes: UInt64?
                    while true {
                        Thread.sleep(forTimeInterval: 1)
                        if monitor(&lastPackets, &lastBytes) {
                            handler()
                            return
                        }
                    }
                }
            }
            dispatchMain()
        }
        func usage() -> String {
            """
            USBIPMac diagnostic CLI
            Usage:
              USBIPMac --usbip-cli local [--debug]
              USBIPMac --usbip-cli shared [--debug]
              USBIPMac --usbip-cli config show|set-address <host:port>|set-port <port>|set-debug on|off
              USBIPMac --usbip-cli share <busID-deviceID> [--debug]
              USBIPMac --usbip-cli unshare <busID-deviceID> [--debug]
              USBIPMac --usbip-cli serve [port] [--debug]
              USBIPMac --usbip-cli daemon-serve
              USBIPMac --usbip-cli admin-server start|stop|status [port]
              USBIPMac --usbip-cli logs
              USBIPMac --usbip-cli control <token-file> [control-port] [usbip-port] [--debug] [--control-loopback]
              USBIPMac --usbip-cli remote <url> <token-file> <action> [arguments...]
              USBIPMac --usbip-cli discover [--debug]
              USBIPMac --usbip-cli list <server:port> [--debug]
              USBIPMac --usbip-cli inspect <server:port> <busID> [--debug]
              USBIPMac --usbip-cli attach <server:port> <busID[,busID...]> [--debug]
              USBIPMac --usbip-cli audio-start <server:port> <busID> [--debug]
              USBIPMac --usbip-cli audio-stop
              USBIPMac --usbip-cli audio-status
            Attach, serve, and control stay active until Ctrl+C; attach then detaches cleanly.
            """
        }

        guard let command = args.first else { write(usage()); return 0 }
        switch command {
        case "help", "--help", "-h":
            write(usage())
            return 0
        case "admin-server":
            guard args.count == 2 || args.count == 3 else { write(usage()); return 2 }
            let port = args.count == 3 ? (UInt16(args[2]) ?? 0) : 3240
            guard port > 0 else { write("INVALID_PORT"); return 2 }
            switch args[1] {
            case "start":
                do { try AdminUSBIPServer.start(port: port); write("ADMIN_SERVER_STARTED port=\(port)"); return 0 }
                catch { write("ADMIN_SERVER_START_FAILED: \(diagnosticDescription(error))"); return 1 }
            case "stop":
                do { try AdminUSBIPServer.stop(port: port); write("ADMIN_SERVER_STOPPED port=\(port)"); return 0 }
                catch { write("ADMIN_SERVER_STOP_FAILED: \(diagnosticDescription(error))"); return 1 }
            case "status":
                let running = AdminUSBIPServer.isRunning(port: port)
                write("{\"running\":\(running),\"port\":\(port),\"authorization\":\"\(AdminUSBIPServer.authorizationState)\"}")
                return 0
            default:
                write(usage())
                return 2
            }
        case "daemon-serve":
            var consoleStatus = Darwin.stat()
            let consoleResult = "/dev/console".withCString { lstat($0, &consoleStatus) }
            guard consoleResult == 0,
                  let account = getpwuid(consoleStatus.st_uid),
                  let homeCString = account.pointee.pw_dir else {
                write("USBIP_SERVER_START_FAILED: Could not identify the active console user's home directory.")
                return 1
            }
            let userHome = String(cString: homeCString)
            setenv("USBIP_USER_HOME", userHome, 1)
            let daemonLogURL = URL(fileURLWithPath: userHome)
                .appendingPathComponent("Library/Application Support/USBIPMac/daemon.log")
            func logDaemon(_ message: String) {
                let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
                guard let data = line.data(using: .utf8) else { return }
                do {
                    try FileManager.default.createDirectory(at: daemonLogURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if FileManager.default.fileExists(atPath: daemonLogURL.path) {
                        let handle = try FileHandle(forWritingTo: daemonLogURL)
                        try handle.seekToEnd()
                        try handle.write(contentsOf: data)
                        try handle.close()
                    } else {
                        try data.write(to: daemonLogURL, options: .atomic)
                    }
                } catch {
                    NSLog("USBIP daemon diagnostic log write failed: %@", error.localizedDescription)
                }
            }
            logDaemon("DAEMON_ENTRY uid=\(getuid()) euid=\(geteuid()) home=\(userHome)")
            let portFile = URL(fileURLWithPath: userHome)
                .appendingPathComponent("Library/Application Support/USBIPMac/server-port")
            guard let port = UInt16((try? String(contentsOf: portFile, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "") else {
                logDaemon("CONFIG_ERROR missing_or_invalid_port_file=\(portFile.path)")
                write("USBIP_SERVER_START_FAILED: Missing or invalid server port configuration at \(portFile.path)")
                return 1
            }
            logDaemon("DISCOVERY_INIT_BEGIN port=\(port)")
            let discovery = IOKitDeviceDiscovery()
            logDaemon("DISCOVERY_INIT_DONE")
            let boundDevices = BoundDeviceStore()
            logDaemon("BOUND_DEVICES \(boundDevices.boundDevices().joined(separator: ","))")
            let coordinator = makeUSBIPServer(port: port, discovery: discovery, boundDevices: boundDevices)
            coordinator.onError = { error in write("USBIP_SERVER_ERROR: \(error.localizedDescription)") }
            do {
                logDaemon("COORDINATOR_START_BEGIN port=\(port)")
                try coordinator.start()
                logDaemon("COORDINATOR_START_OK port=\(port)")
            } catch {
                logDaemon("COORDINATOR_START_ERROR \(diagnosticDescription(error))")
                write("USBIP_SERVER_START_FAILED port=\(port): \(error.localizedDescription)")
                return 1
            }
            logDaemon("SERVER_READY port=\(port)")
            write("USBIP_SERVER_READY port=\(port) uid=\(consoleStatus.st_uid) shared=\(BoundDeviceStore().boundDevices().joined(separator: ","))")
            waitForSignal {
                do {
                    try coordinator.stop()
                    write("USBIP_SERVER_STOPPED")
                    Darwin.exit(0)
                } catch {
                    write("USBIP_SERVER_STOP_FAILED: \(error.localizedDescription)")
                    Darwin.exit(1)
                }
            }
        case "discover":
            guard let value = take(USBIPDiscover()) else { write(#"{"error":"discover API returned no response"}"#); return 1 }
            write(value)
            return errorText(value) == nil ? 0 : 1
        case "local":
            do {
                let store = BoundDeviceStore()
                let devices = try IOKitDeviceDiscovery().discoverDevices().map { device in
                    let id = "\(device.busID)-\(device.deviceID)"
                    let problem = usbDeviceShareProblem(device, busID: id)
                    return [
                        "id": id,
                        "busID": device.busID,
                        "deviceID": device.deviceID,
                        "vendorID": device.vendorID,
                        "productID": device.productID,
                        "manufacturer": device.manufacturerString as Any? ?? NSNull(),
                        "product": device.productString as Any? ?? NSNull(),
                        "shared": store.isBound(id),
                        "shareable": problem == nil,
                        "shareProblem": problem as Any? ?? NSNull()
                    ] as [String: Any]
                }
                let data = try JSONSerialization.data(withJSONObject: devices, options: [.sortedKeys])
                write(String(decoding: data, as: UTF8.self))
                return 0
            } catch {
                write(#"{"error":"LOCAL_DEVICE_SCAN_FAILED: \#(error.localizedDescription)"}"#)
                return 1
            }
        case "shared":
            let devices = BoundDeviceStore().boundDevices()
            guard let data = try? JSONSerialization.data(withJSONObject: devices, options: [.sortedKeys]) else {
                write(#"{"error":"could not encode shared device IDs"}"#)
                return 1
            }
            write(String(decoding: data, as: UTF8.self))
            return 0
        case "config":
            guard args.count >= 2 else { write(usage()); return 2 }
            switch args[1] {
            case "show":
                guard args.count == 2 else { write(usage()); return 2 }
                let values: [String: Any] = [
                    "serverAddress": UserDefaults.standard.string(forKey: "USBIPMac.ServerAddress") ?? "127.0.0.1:3240",
                    "serverPort": Int(UserDefaults.standard.string(forKey: "USBIPMac.ServerPort") ?? "3240") ?? 3240,
                    "debugLogging": UserDefaults.standard.bool(forKey: "USBIPMac.DebugLogging"),
                    "sharedDevices": BoundDeviceStore().boundDevices()
                ]
                write(String(decoding: (try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])) ?? Data("{}".utf8), as: UTF8.self))
                return 0
            case "set-address":
                guard args.count == 3, !args[2].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { write(usage()); return 2 }
                UserDefaults.standard.set(args[2], forKey: "USBIPMac.ServerAddress")
                write("DEFAULT_SERVER_ADDRESS_SET \(args[2])")
                return 0
            case "set-port":
                guard args.count == 3, let port = UInt16(args[2]), port > 0 else { write(usage()); return 2 }
                UserDefaults.standard.set(String(port), forKey: "USBIPMac.ServerPort")
                write("DEFAULT_SERVER_PORT_SET \(port)")
                return 0
            case "set-debug":
                guard args.count == 3, ["on", "off"].contains(args[2]) else { write(usage()); return 2 }
                let enabled = args[2] == "on"
                UserDefaults.standard.set(enabled, forKey: "USBIPMac.DebugLogging")
                Logger.forceDebugLogging = enabled
                USBIPSetDebugLogging(enabled ? 1 : 0)
                write("DEFAULT_DEBUG_LOGGING_SET \(enabled)")
                return 0
            default:
                write(usage())
                return 2
            }
        case "logs":
            write(Model.collectSystemLog())
            return 0
        case "control":
            guard (2...4).contains(args.count) else { write(usage()); return 2 }
            let controlPort = args.count >= 3 ? UInt16(args[2]) : 3241
            let usbipPort = args.count >= 4 ? UInt16(args[3]) : UInt16(UserDefaults.standard.string(forKey: "USBIPMac.ServerPort") ?? "3240")
            guard let controlPort, let usbipPort, controlPort > 0, usbipPort > 0, controlPort != usbipPort else { write(usage()); return 2 }
            do {
                let control = try USBIPControlServer(port: controlPort, tokenFile: args[1], loopbackOnly: controlLoopback)
                try control.start()
                write("USBIP_CONTROL_READY port=\(controlPort)")
                do {
                    try control.startUSBIPServer(port: usbipPort)
                    write("USBIP_SERVER_READY port=\(usbipPort) shared=\(BoundDeviceStore().boundDevices().joined(separator: ","))")
                } catch {
                    write("USBIP_SERVER_START_FAILED: \(error.localizedDescription)")
                }
                waitForSignal {
                    control.stop()
                    write("USBIP_CONTROL_STOPPED")
                    Darwin.exit(0)
                }
            } catch {
                write("USBIP_CONTROL_START_FAILED: \(error.localizedDescription)")
                return 1
            }
        case "remote":
            guard args.count >= 4,
                  let baseURL = URL(string: args[1].trimmingCharacters(in: CharacterSet(charactersIn: "/"))) else { write(usage()); return 2 }
            let token: String
            do { token = try String(contentsOfFile: args[2], encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) }
            catch { write("REMOTE_TOKEN_READ_FAILED: \(error.localizedDescription)"); return 1 }
            let action = args[3]
            let extra = Array(args.dropFirst(4))
            let method: String
            let path: String
            var payload: [String: Any]?
            switch action {
            case "status": method = "GET"; path = "/health"
            case "logs": method = "GET"; path = "/logs"
            case "devices": method = "GET"; path = "/devices"
            case "shared": method = "GET"; path = "/shared"
            case "settings": method = "GET"; path = "/settings"
            case "address":
                guard extra.count == 1, !extra[0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { write(usage()); return 2 }
                method = "POST"; path = "/settings"; payload = ["serverAddress": extra[0]]
            case "server-status": method = "GET"; path = "/server/status"
            case "share", "unshare":
                guard extra.count == 1 else { write(usage()); return 2 }
                method = "POST"; path = action == "share" ? "/share" : "/unshare"; payload = ["id": extra[0]]
            case "debug":
                guard extra.count == 1, ["on", "off"].contains(extra[0]) else { write(usage()); return 2 }
                method = "POST"; path = "/settings"; payload = ["debugLogging": extra[0] == "on"]
            case "port":
                guard extra.count == 1, let port = Int(extra[0]), (1...65535).contains(port) else { write(usage()); return 2 }
                method = "POST"; path = "/settings"; payload = ["serverPort": port]
            case "server-start", "server-restart":
                guard extra.count <= 1 else { write(usage()); return 2 }
                method = "POST"; path = action == "server-start" ? "/server/start" : "/server/restart"
                if let rawPort = extra.first { guard let port = Int(rawPort), (1...65535).contains(port) else { write(usage()); return 2 }; payload = ["port": port] }
            case "server-stop": method = "POST"; path = "/server/stop"
            default: write(usage()); return 2
            }
            guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { write("REMOTE_URL_INVALID"); return 2 }
            components.path = path
            guard let url = components.url else { write("REMOTE_URL_INVALID"); return 2 }
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let payload {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            }
            let semaphore = DispatchSemaphore(value: 0)
            var responseData = Data()
            var responseStatus = 0
            var responseError: Error?
            URLSession.shared.dataTask(with: request) { data, response, error in
                responseData = data ?? Data()
                responseStatus = (response as? HTTPURLResponse)?.statusCode ?? 0
                responseError = error
                semaphore.signal()
            }.resume()
            guard semaphore.wait(timeout: .now() + 30) == .success else { write("REMOTE_REQUEST_TIMEOUT"); return 1 }
            if let responseError { write("REMOTE_REQUEST_FAILED: \(responseError.localizedDescription)"); return 1 }
            write(String(decoding: responseData, as: UTF8.self))
            return (200..<300).contains(responseStatus) ? 0 : 1
        case "share", "unshare":
            guard args.count == 2, !args[1].isEmpty else { write(usage()); return 2 }
            do {
                let enabled = command == "share"
                try setUSBDeviceShared(args[1], shared: enabled, store: BoundDeviceStore())
                write("\(enabled ? "SHARED" : "UNSHARED") \(args[1])")
                return 0
            } catch {
                write("\(command.uppercased())_FAILED \(args[1]): \(error.localizedDescription)")
                return 1
            }
        case "serve":
            let port = args.count == 1 ? UInt16(3240) : (args.count == 2 ? UInt16(args[1]) : nil)
            guard let port, port > 0 else { write(usage()); return 2 }
            let coordinator = makeUSBIPServer(port: port, discovery: IOKitDeviceDiscovery(), boundDevices: BoundDeviceStore())
            coordinator.onError = { error in write("USBIP_SERVER_ERROR: \(error.localizedDescription)") }
            do {
                try coordinator.start()
            } catch {
                write("USBIP_SERVER_START_FAILED port=\(port): \(error.localizedDescription)")
                return 1
            }
            write("USBIP_SERVER_READY port=\(port) shared=\(BoundDeviceStore().boundDevices().joined(separator: ","))")
            waitForSignal {
                do {
                    try coordinator.stop()
                    write("USBIP_SERVER_STOPPED")
                    Darwin.exit(0)
                } catch {
                    write("USBIP_SERVER_STOP_FAILED: \(error.localizedDescription)")
                    Darwin.exit(1)
                }
            }
        case "list":
            guard args.count == 2 else { write(usage()); return 2 }
            let value = args[1].withCString { take(USBIPList($0)) }
            guard let value else { write(#"{"error":"list API returned no response"}"#); return 1 }
            write(value)
            return errorText(value) == nil ? 0 : 1
        case "inspect":
            guard args.count == 3 else { write(usage()); return 2 }
            let value = args[1].withCString { server in args[2].withCString { busID in take(USBIPInspect(server, busID)) } }
            guard let value else { write(#"{"error":"inspect API returned no response"}"#); return 1 }
            write(value)
            return errorText(value) == nil ? 0 : 1
        case "attach":
            guard args.count == 3 else { write(usage()); return 2 }
            let value = args[1].withCString { server in args[2].withCString { busIDs in take(USBIPAttach(server, busIDs)) } }
            guard let value else { write(#"{"error":"attach API returned no response"}"#); return 1 }
            write(value)
            if let error = errorText(value) { write("ATTACH_FAILED: \(error)"); return 1 }
            write("ATTACH_READY: attached devices remain active; press Ctrl+C to detach")
            waitForSignal {
                write("DETACH_BEGIN")
                let result = detach()
                write(result)
                Darwin.exit(errorText(result) == nil ? 0 : 1)
            }
        case "audio-start":
            guard args.count == 3 else { write(usage()); return 2 }
            do { try AdminAudioHAL.installFromBundle() }
            catch {
                try? AdminAudioHAL.uninstallFromSystem()
                AdminAudioHAL.restoreDefaultOutput()
                write("AUDIO_SETUP_FAILED: \(diagnosticDescription(error))")
                return 1
            }
            let response = args[1].withCString { server in args[2].withCString { USBIPAudioStart(server, $0) } }
            guard let value = take(response) else {
                try? AdminAudioHAL.uninstallFromSystem()
                AdminAudioHAL.restoreDefaultOutput()
                write(#"{"error":"audio start API returned no response"}"#)
                return 1
            }
            write(value)
            if let error = errorText(value) {
                write("AUDIO_START_FAILED: \(error)")
                try? AdminAudioHAL.uninstallFromSystem()
                AdminAudioHAL.restoreDefaultOutput()
                return 1
            }
            write("ATTACH_READY: busID=\(args[2]) transport=virtual-audio; system output routes to USB/IP isochronous OUT")
            write("AUDIO_STREAM_READY: press Ctrl+C to detach")
            waitForSignal {
                write("DETACH_BEGIN busID=\(args[2]) transport=virtual-audio")
                let result = take(USBIPAudioStop()) ?? #"{"error":"audio stop API returned no response"}"#
                try? AdminAudioHAL.uninstallFromSystem()
                AdminAudioHAL.restoreDefaultOutput()
                write(result)
                write(errorText(result) == nil ? "DETACH_READY busID=\(args[2]) transport=virtual-audio" : "DETACH_FAILED busID=\(args[2]) transport=virtual-audio")
                Darwin.exit(errorText(result) == nil ? 0 : 1)
            } monitor: { lastPackets, lastBytes in
                guard let statusText = take(USBIPAudioStatus()),
                      let statusData = statusText.data(using: .utf8),
                      let status = try? JSONSerialization.jsonObject(with: statusData) as? [String: Any] else {
                    write("AUDIO_STREAM_STATUS_ERROR: status API returned invalid JSON")
                    return false
                }
                let packets = status["packets"] as? UInt64 ?? 0
                let bytes = status["bytes"] as? UInt64 ?? 0
                if status["running"] as? Bool == true {
                    if packets != lastPackets || bytes != lastBytes {
                        write("AUDIO_STREAM_PROGRESS packets=\(packets) bytes=\(bytes)")
                        lastPackets = packets
                        lastBytes = bytes
                    }
                    return false
                }
                let error = status["error"] as? String ?? "stream stopped without an error message"
                if error.isEmpty { return false }
                write("AUDIO_STREAM_FAILED packets=\(packets) bytes=\(bytes) error=\(error)")
                return true
            }
        case "audio-stop":
            let value = take(USBIPAudioStop()) ?? #"{"error":"audio stop API returned no response"}"#
            try? AdminAudioHAL.uninstallFromSystem()
            AdminAudioHAL.restoreDefaultOutput()
            write(value)
            return errorText(value) == nil ? 0 : 1
        case "audio-status":
            write(take(USBIPAudioStatus()) ?? #"{"error":"audio status API returned no response"}"#)
            return 0
        default:
            write(usage())
            return 2
        }
    }

    var body: some Scene {
        WindowGroup {
            HStack(spacing: 0) {
                sidebar
                VStack(spacing: 0) {
                    topBar
                    Divider()
                    Group {
                        switch model.page {
                        case .connect: connectPage
                        case .share: sharePage
                        case .activity: activityPage
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .background(Color(nsColor: .windowBackgroundColor))
            }
            .frame(minWidth: 940, minHeight: 640)
            .background(Color(nsColor: .windowBackgroundColor))
            .sheet(isPresented: $showSystemSetup) {
                systemSetupPopup
                    .frame(width: 420)
                    .padding(24)
            }
            .onAppear {
                if !didCheckSystemSetup {
                    didCheckSystemSetup = true
                    showSystemSetup = AdminUSBIPServer.authorizationState != "installed"
                }
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1040, height: 720)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Refresh USB devices") { model.reloadLocalDevices() }.keyboardShortcut("r", modifiers: .command)
            }
        }
    }

    private var systemSetupPopup: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("System setup required").font(.title3.weight(.semibold))
                    Text("USB/IP Server: \(AdminUSBIPServer.authorizationState)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("The signed installer places a root helper in the system. Starting or stopping it asks for your Mac administrator password in a macOS dialog.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Not now") { showSystemSetup = false }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Setup System") {
                    do {
                        try AdminUSBIPServer.requestSetup()
                        model.status = "USB/IP system helper is ready. Press Start server to launch it."
                    } catch {
                        model.status = "System setup failed: \(error.localizedDescription)"
                    }
                    showSystemSetup = false
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 10) {
                Image(nsImage: NSImage(named: NSImage.applicationIconName) ?? NSImage(size: NSSize(width: 38, height: 38)))
                    .resizable().aspectRatio(contentMode: .fit).frame(width: 38, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 1) { Text("USB/IP").font(.headline); Text("macOS client").font(.caption).foregroundStyle(.secondary) }
            }.padding(.top, 12).padding(.leading, 14)

            VStack(spacing: 5) {
                ForEach(Page.allCases) { page in
                    Button { model.page = page; if page == .share { model.reloadLocalDevices() } } label: {
                        HStack(spacing: 12) {
                            Image(systemName: page.symbol).frame(width: 20)
                            Text(page.rawValue)
                            Spacer()
                            if page == .share && !model.sharedLocal.isEmpty { Text("\(model.sharedLocal.count)").font(.caption2).padding(.horizontal, 7).padding(.vertical, 3).background(.white.opacity(0.13), in: Capsule()) }
                        }
                        .font(.system(size: 14, weight: model.page == page ? .semibold : .regular))
                        .foregroundStyle(model.page == page ? .primary : .secondary)
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(model.page == page ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 9))
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 10)

            Spacer()
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) { Circle().fill(model.isSharing ? Color.green : Color.secondary.opacity(0.55)).frame(width: 8, height: 8); Text(model.isSharing ? "Sharing on" : "Sharing off").font(.subheadline.weight(.medium)) }
                Text(model.isSharing ? "USB/IP · port \(model.serverPort)" : "No local devices exported").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Button { model.page = .share } label: { Text(model.isSharing ? "Manage sharing" : "Share a device") }.font(.caption).buttonStyle(.plain).foregroundStyle(Color.accentColor)
            }.padding(13).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 12)).padding(12)
        }
        .frame(width: 218)
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Text(model.page.rawValue).font(.title2.bold())
            Spacer()
            if model.page == .share { Button { model.reloadLocalDevices() } label: { Label("Scan USB", systemImage: "arrow.clockwise") }.buttonStyle(.bordered).disabled(model.isScanningLocal) }
            if model.page == .connect { Button { model.findServers() } label: { Label("Find on network", systemImage: "dot.radiowaves.left.and.right") }.buttonStyle(.bordered).disabled(model.isBusy) }
            if model.isBusy { ProgressView().controlSize(.small) }
        }
        .padding(.leading, 26).padding(.trailing, 24).padding(.top, 18).padding(.bottom, 15)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var connectPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            intro("Connect to a USB/IP server", "Find a server nearby or enter its address to browse exported devices.")
            HStack(spacing: 10) {
                Image(systemName: "server.rack").foregroundStyle(.secondary)
                TextField("Server address · host:3240", text: $model.serverAddress).textFieldStyle(.plain).onSubmit { model.refreshRemote() }
                Button("Refresh") { model.refreshRemote() }.buttonStyle(.borderedProminent).disabled(model.isBusy)
            }.padding(12).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 11))
            if !model.nearbyServers.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    sectionHeader("Nearby servers", detail: "\(model.nearbyServers.count) found")
                    ForEach(model.nearbyServers) { server in
                        Button { model.serverAddress = server.address; model.refreshRemote() } label: {
                            HStack { Image(systemName: "network").foregroundStyle(Color.accentColor); Text(server.address).font(.system(.body, design: .monospaced)); Spacer(); Text("\(server.devices) devices").foregroundStyle(.secondary); Image(systemName: "arrow.up.left.and.arrow.down.right").foregroundStyle(.secondary) }
                                .padding(12).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 9))
                        }.buttonStyle(.plain)
                    }
                }
            }
            HStack { sectionHeader("Exported devices", detail: "\(model.remoteDevices.count)"); Spacer(); if model.isBusy { ProgressView().controlSize(.small) } }
            if model.remoteDevices.isEmpty {
                emptyState("No devices loaded", symbol: "cable.connector", hint: "Refresh the server list, or share a device from another Mac.")
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        if let audioBusID = model.audioBusID {
                            HStack(spacing: 12) {
                                Image(systemName: "waveform").foregroundStyle(.green)
                                Text("Attached · \(model.remoteDeviceNames[audioBusID] ?? audioBusID) · System audio via HAL")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Button("Stop audio") { model.stopSystemAudio() }.buttonStyle(.bordered).disabled(model.audioStarting)
                            }.padding(12).background(.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        }
                        ForEach(model.remoteDevices) { device in
                            let deviceType = model.remoteDeviceTypes[device.busID] ?? device.typeName
                            deviceRow(symbol: deviceType == "Audio" ? "waveform" : "externaldrive.connected.to.line.below", title: model.remoteDeviceNames[device.busID] ?? device.title, subtitle: "\(deviceType)  ·  USB \(device.identifier)  ·  \(device.busID)", trailing: {
                                HStack(spacing: 10) {
                                    if deviceType == "Audio" {
                                        Button {
                                            model.startSystemAudio(to: device)
                                        } label: {
                                            if model.audioStarting && model.audioBusID == nil { ProgressView().controlSize(.small) }
                                            else { Label("System audio", systemImage: "waveform") }
                                        }
                                        .buttonStyle(.bordered)
                                        .help("Install the virtual Core Audio output if needed, select it automatically, and stream PCM to this USB device")
                                        .disabled(model.audioStarting || model.audioBusID != nil || model.isBusy)
                                    }
                                    Button {
                                        model.identifyRemote(device)
                                    } label: {
                                        if model.identifyingRemoteDevices.contains(device.busID) {
                                            ProgressView().controlSize(.small)
                                        } else {
                                            Image(systemName: "text.magnifyingglass")
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(Color.accentColor)
                                    .help("Read manufacturer and product name from USB descriptors")
                                    .disabled(model.isBusy || model.remoteDeviceNames[device.busID] != nil)
                                    Toggle("Attach", isOn: Binding(get: { model.attached.contains(device.busID) || model.selectedRemote.contains(device.busID) }, set: { value in if value { model.selectedRemote.insert(device.busID) } else { model.selectedRemote.remove(device.busID) } }))
                                        .labelsHidden().disabled(model.attached.contains(device.busID))
                                }
                            })
                        }
                    }
                }
            }
            HStack {
                Button("Attach selected") { model.attachSelected() }.buttonStyle(.borderedProminent).disabled(model.isBusy || model.selectedRemote.subtracting(model.attached).isEmpty)
                Button("Detach all") { model.detachAll() }.buttonStyle(.bordered).disabled(model.isBusy || (model.attached.isEmpty && model.audioBusID == nil))
                Spacer(); Text("\(model.attached.count) USB bridges active").font(.callout).foregroundStyle(.secondary)
            }
            statusLine
        }.padding(26)
    }

    private var sharePage: some View {
        VStack(alignment: .leading, spacing: 18) {
            intro("Share USB devices from this Mac", "Choose connected devices, then start the USB/IP server so another computer can attach them.")
            Text("Starting the server asks macOS for administrator authorization. While a remote computer uses a device, macOS may temporarily disconnect its local driver; stopping the share releases it.")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 14) {
                Image(systemName: model.isSharing ? "dot.radiowaves.left.and.right" : "network.slash").font(.title2).foregroundStyle(model.isSharing ? .green : .secondary)
                    .frame(width: 48, height: 48).background(.quaternary.opacity(0.7), in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 3) { Text(model.isSharing ? "Server is running" : "Server is stopped").font(.headline); Text(model.isSharing ? "Available devices marked Shared are listed on your local network." : "Sharing is opt-in. Only devices you mark Shared are listed.").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if AdminUSBIPServer.authorizationState != "installed" {
                    Button("Setup System") {
                        do { try AdminUSBIPServer.requestSetup() }
                        catch { model.status = "Setup required: \(error.localizedDescription)" }
                    }.buttonStyle(.bordered)
                }
                if model.isSharing { Button("Stop server") { model.stopSharing() }.buttonStyle(.bordered).disabled(model.isBusy) }
                else { Button("Start server") { model.startSharing() }.buttonStyle(.borderedProminent).disabled(model.isBusy) }
            }.padding(15).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 13))
            HStack(spacing: 12) {
                Text("USB/IP port").font(.subheadline.weight(.medium))
                TextField("3240", text: $model.serverPort).frame(width: 90).textFieldStyle(.roundedBorder).disabled(model.isSharing)
                Text("TCP · allow this port in your firewall if prompted").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            HStack { sectionHeader("Connected USB devices", detail: "\(model.localDevices.count) detected"); Spacer(); Button(model.isScanningLocal ? "Scanning…" : "Scan again") { model.reloadLocalDevices() }.buttonStyle(.plain).foregroundStyle(Color.accentColor).disabled(model.isScanningLocal) }
            if model.localDevices.isEmpty {
                emptyState("No USB devices found", symbol: "cable.connector", hint: "Connect a USB device, then choose Scan USB. Some built-in and Thunderbolt devices are not USB devices.")
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(model.localDevices, id: \.stableListID) { device in
                            let key = "\(device.busID)-\(device.deviceID)"
                            let shareProblem = model.localShareProblems[key]
                            deviceRow(symbol: "cable.connector", title: localUSBDeviceTitle(device), subtitle: "\(localUSBDeviceTypeName(device))  ·  USB \(String(format: "%04X:%04X", device.vendorID, device.productID))  ·  \(device.busID)-\(device.deviceID)\(shareProblem.map { "  ·  \($0)" } ?? "")", trailing: {
                                Toggle("Share", isOn: Binding(get: { model.sharedLocal.contains(key) }, set: { model.setShared(device, shared: $0) }))
                                    .toggleStyle(.switch).labelsHidden()
                                    .disabled(shareProblem != nil && !model.sharedLocal.contains(key))
                            })
                        }
                    }
                }
            }
            statusLine
            Text("Sharing sends raw USB traffic over your network. Share only on networks you trust.").font(.caption).foregroundStyle(.secondary)
        }.padding(26)
    }

    private var activityPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            intro("Activity", "Recent USB/IP actions from this session.")
            HStack(spacing: 14) {
                Toggle("Detailed USB/IP logging", isOn: Binding(
                    get: { model.debugLogging },
                    set: { model.setDebugLogging($0) }
                ))
                .toggleStyle(.switch)
                Spacer()
                Button(model.isExportingDiagnostics ? "Exporting…" : "Export debug log") {
                    model.exportDiagnostics()
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isExportingDiagnostics)
            }
            Text("Enable this on the sharing Mac, reproduce Attach, then export its log. It includes USB IDs and the last 30 minutes of USB/IP system records.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.activity.enumerated()), id: \.offset) { index, item in
                        HStack(alignment: .top, spacing: 13) {
                            Circle().fill(index == 0 ? Color.accentColor : Color.secondary.opacity(0.35)).frame(width: 8, height: 8).padding(.top, 5)
                            Text(item).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                            Text(index == 0 ? "Now" : "Recent").font(.caption).foregroundStyle(.tertiary)
                        }.padding(.vertical, 12)
                        if index < model.activity.count - 1 { Divider().padding(.leading, 21) }
                    }
                }
            }.padding(.horizontal, 15).background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 12))
            statusLine
        }.padding(26)
    }

    private var statusLine: some View {
        HStack(spacing: 8) { Circle().fill(model.isBusy ? Color.orange : Color.green).frame(width: 7, height: 7); Text(model.status).font(.caption).foregroundStyle(.secondary).lineLimit(1); Spacer() }
            .padding(.top, 5)
    }

    private func intro(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) { Text(title).font(.title3.bold()); Text(detail).font(.callout).foregroundStyle(.secondary) }
    }

    private func sectionHeader(_ title: String, detail: String) -> some View {
        HStack { Text(title).font(.headline); Spacer(); Text(detail).font(.caption).foregroundStyle(.secondary) }
    }

    private func emptyState(_ title: String, symbol: String, hint: String) -> some View {
        VStack(spacing: 10) { Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(.tertiary); Text(title).font(.headline); Text(hint).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420) }
            .frame(maxWidth: .infinity, minHeight: 180).background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
    }

    private func deviceRow<Trailing: View>(symbol: String, title: String, subtitle: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 13) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Color.accentColor).frame(width: 38, height: 38).background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) { Text(title).font(.subheadline.weight(.semibold)).lineLimit(1); Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength: 10)
            trailing()
        }.padding(11).background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10))
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            NSApp.windows.forEach { window in
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.isMovableByWindowBackground = true
            }
        }
    }
}
