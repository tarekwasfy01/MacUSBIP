import SwiftUI

@_silgen_name("USBIPList") private func USBIPList(_ address: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
@_silgen_name("USBIPAttach") private func USBIPAttach(_ address: UnsafePointer<CChar>, _ ids: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
@_silgen_name("USBIPDetach") private func USBIPDetach() -> UnsafeMutablePointer<CChar>?
@_silgen_name("USBIPFree") private func USBIPFree(_ value: UnsafeMutablePointer<CChar>)

struct Device: Decodable, Identifiable, Hashable {
    let path: String
    let busID: String
    let vendor: UInt16
    let product: UInt16
    var id: String { busID }
    var label: String { "\(path)  ·  \(String(format: "%04X:%04X", vendor, product))" }
    enum CodingKeys: String, CodingKey { case path = "Path", busID = "BusID", vendor = "Vendor", product = "Product" }
}
struct Reply: Decodable { let devices: [Device]?; let error: String? }

@MainActor final class Model: ObservableObject {
    @Published var server = "127.0.0.1:3244"
    @Published var devices: [Device] = []
    @Published var selected: Set<String> = []
    @Published var attached: Set<String> = []
    @Published var status = "Enter a USB/IP server address and refresh the device list."
    @Published var busy = false

    private func call(_ function: (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?, _ value: String) throws -> Reply {
        guard let pointer = value.withCString(function) else { throw NSError(domain: "USBIPMac", code: 1, userInfo: [NSLocalizedDescriptionKey: "The USB/IP engine did not respond."]) }
        defer { USBIPFree(pointer) }
        let response = try JSONDecoder().decode(Reply.self, from: Data(String(cString: pointer).utf8))
        if let error = response.error { throw NSError(domain: "USBIPMac", code: 2, userInfo: [NSLocalizedDescriptionKey: error]) }
        return response
    }
    func refresh() { busy = true; Task.detached { [weak self] in
        do { let response = try await MainActor.run { try self?.call(USBIPList, self?.server ?? "") }; await MainActor.run { self?.devices = response?.devices ?? []; self?.status = "Found \(self?.devices.count ?? 0) device(s)."; self?.busy = false } }
        catch { await MainActor.run { self?.status = error.localizedDescription; self?.busy = false } }
    } }
    func attach() { let ids = selected.subtracting(attached); guard !ids.isEmpty else { status = "Select a device first."; return }; busy = true
        let server = self.server, idList = ids.sorted().joined(separator: ",")
        Task.detached { [weak self] in
            do {
                let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Reply, Error>) in
                    DispatchQueue.global().async {
                        guard let pointer = server.withCString({ address in idList.withCString { USBIPAttach(address, $0) } }) else { continuation.resume(throwing: NSError(domain: "USBIPMac", code: 1)); return }
                        defer { USBIPFree(pointer) }
                        do { let response = try JSONDecoder().decode(Reply.self, from: Data(String(cString: pointer).utf8)); if let error = response.error { throw NSError(domain: "USBIPMac", code: 2, userInfo: [NSLocalizedDescriptionKey:error]) }; continuation.resume(returning: response) }
                        catch { continuation.resume(throwing: error) }
                    }
                }
                await MainActor.run { self?.attached.formUnion(result.devices?.map(\.busID) ?? []); self?.status = "Device attached. Check System Information or /dev/cu.* for supported class devices."; self?.busy = false }
            } catch { await MainActor.run { self?.status = error.localizedDescription; self?.busy = false } }
        }
    }
    func detach() { busy = true; Task.detached {
        let pointer = USBIPDetach()
        var error: String?
        if let pointer {
            defer { USBIPFree(pointer) }
            error = (try? JSONDecoder().decode(Reply.self, from: Data(String(cString: pointer).utf8)))?.error
        }
        await MainActor.run { self.attached.removeAll(); self.status = error ?? "Devices detached."; self.busy = false }
    } }
}

@main struct USBIPMacApp: App {
    @StateObject private var model = Model()
    var body: some Scene {
        WindowGroup {
            VStack(alignment: .leading, spacing: 16) {
                Text("USB/IP Client").font(.largeTitle.bold())
                HStack { TextField("Server address", text: $model.server).textFieldStyle(.roundedBorder); Button("Refresh") { model.refresh() }.disabled(model.busy) }
                List(model.devices) { device in
                    Toggle(isOn: Binding(get: { model.selected.contains(device.busID) }, set: { selected in
                        if selected { model.selected.insert(device.busID) } else { model.selected.remove(device.busID) }
                    })) {
                        VStack(alignment: .leading) { Text(device.path); Text(device.label).font(.caption).foregroundStyle(.secondary) }
                    }.disabled(model.attached.contains(device.busID))
                }.frame(minHeight: 230)
                HStack { Button("Attach selected") { model.attach() }.disabled(model.busy); Button("Detach all") { model.detach() }.disabled(model.busy || model.attached.isEmpty); if model.busy { ProgressView() } }
                Text(model.status).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                Text("Apple’s USB host-controller entitlement is required to attach devices.").font(.caption).foregroundStyle(.secondary)
            }.padding(24).frame(minWidth: 620, minHeight: 430)
        }.commands { CommandGroup(replacing: .newItem) {} }
    }
}
