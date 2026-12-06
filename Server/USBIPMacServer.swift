import Common
import Darwin
import Foundation
import USBIPDCore

private enum ServerLog {
    static let lock = NSLock()
    static var url: URL?

    static func write(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let url else {
            FileHandle.standardError.write(data)
            return
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                try handle.close()
            } else {
                try data.write(to: url, options: .atomic)
            }
        } catch {
            FileHandle.standardError.write(Data("USBIP daemon log error: \(error.localizedDescription)\n".utf8))
        }
    }
}

@main
enum USBIPMacServer {
    static func main() {
        var console = stat()
        guard "/dev/console".withCString({ lstat($0, &console) }) == 0,
              let account = getpwuid(console.st_uid),
              let home = account.pointee.pw_dir else {
            ServerLog.write("START_ERROR unable to identify console user")
            exit(1)
        }

        let userHome = String(cString: home)
        setenv("USBIP_USER_HOME", userHome, 1)
        ServerLog.url = URL(fileURLWithPath: userHome)
            .appendingPathComponent("Library/Application Support/USBIPMac/daemon.log")
        setenv("USBIP_DIAGNOSTIC_LOG", ServerLog.url?.path, 1)
        ServerLog.write("DAEMON_ENTRY uid=\(getuid()) euid=\(geteuid()) console_uid=\(console.st_uid) home=\(userHome)")

        let portURL = URL(fileURLWithPath: userHome)
            .appendingPathComponent("Library/Application Support/USBIPMac/server-port")
        guard let port = UInt16((try? String(contentsOf: portURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""), port > 0 else {
            ServerLog.write("CONFIG_ERROR invalid port file at \(portURL.path)")
            exit(2)
        }

        do {
            ServerLog.write("DISCOVERY_INIT_BEGIN port=\(port)")
            let discovery = IOKitDeviceDiscovery()
            let store = BoundDeviceStore()
            ServerLog.write("DISCOVERY_INIT_OK bound=\(store.boundDevices().joined(separator: ",")) path=\(store.filePath)")
            let config = ServerConfig(port: Int(port), logLevel: .info, debugMode: true,
                                      logFilePath: ServerLog.url?.path)
            let server = ServerCoordinator(networkService: TCPServer(maxConnections: 10, connectionTimeout: 45),
                                           deviceDiscovery: discovery, config: config, boundDevices: store)
            ServerLog.write("COORDINATOR_START_BEGIN port=\(port)")
            try server.start()
            ServerLog.write("SERVER_READY port=\(port)")

            signal(SIGINT, SIG_IGN)
            signal(SIGTERM, SIG_IGN)
            let signals = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
            let interrupts = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
            let shutdown = {
                ServerLog.write("SERVER_STOP_BEGIN")
                do {
                    try server.stop()
                    ServerLog.write("SERVER_STOP_OK")
                    exit(0)
                } catch {
                    ServerLog.write("SERVER_STOP_ERROR \(error)")
                    exit(1)
                }
            }
            signals.setEventHandler(handler: shutdown)
            interrupts.setEventHandler(handler: shutdown)
            signals.resume()
            interrupts.resume()
            dispatchMain()
        } catch {
            ServerLog.write("SERVER_START_ERROR \(String(reflecting: error))")
            exit(3)
        }
    }
}
