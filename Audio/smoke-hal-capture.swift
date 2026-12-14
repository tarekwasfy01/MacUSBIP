import CoreAudio
import Foundation
import Darwin

private let macUSBIPUID = "com.tarekwasfy.usbip.audio.device"
private let pcmPort: UInt16 = 38761

private func propertyString(_ device: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr,
          let value else { return nil }
    return value.takeRetainedValue() as String
}

private func devices() throws -> [AudioDeviceID] {
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else {
        throw NSError(domain: "MacUSBIPHALSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not query CoreAudio devices"])
    }
    var values = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &values) == noErr else {
        throw NSError(domain: "MacUSBIPHALSmoke", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not read CoreAudio devices"])
    }
    return values
}

private func outputDevice() throws -> AudioDeviceID {
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var result = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &result) == noErr else {
        throw NSError(domain: "MacUSBIPHALSmoke", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not read default CoreAudio output"])
    }
    return result
}

private func setOutput(_ device: AudioDeviceID) throws {
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var value = device
    guard AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &value) == noErr else {
        throw NSError(domain: "MacUSBIPHALSmoke", code: 4, userInfo: [NSLocalizedDescriptionKey: "Could not change default audio output"])
    }
}

private func makeTone(at url: URL) throws {
    let rate = 48_000
    let frames = rate * 2
    var data = Data()
    func fourCC(_ value: String) { data.append(contentsOf: value.utf8) }
    func le16(_ value: UInt16) { data.append(UInt8(truncatingIfNeeded: value)); data.append(UInt8(truncatingIfNeeded: value >> 8)) }
    func le32(_ value: UInt32) { le16(UInt16(truncatingIfNeeded: value)); le16(UInt16(truncatingIfNeeded: value >> 16)) }
    fourCC("RIFF"); le32(UInt32(36 + frames * 4)); fourCC("WAVE")
    fourCC("fmt "); le32(16); le16(1); le16(2); le32(UInt32(rate)); le32(UInt32(rate * 4)); le16(4); le16(16)
    fourCC("data"); le32(UInt32(frames * 4))
    for frame in 0..<frames {
        let value = Int16(sin(2 * Double.pi * 440 * Double(frame) / Double(rate)) * 6000)
        let sample = UInt16(bitPattern: value)
        le16(sample); le16(sample)
    }
    try data.write(to: url, options: .atomic)
}

do {
    let audioDevices = try devices()
    guard let virtual = audioDevices.first(where: { propertyString($0, selector: kAudioDevicePropertyDeviceUID) == macUSBIPUID }) else {
        throw NSError(domain: "MacUSBIPHALSmoke", code: 5, userInfo: [NSLocalizedDescriptionKey: "MacUSBIP HAL device is not registered in CoreAudio"])
    }
    let previous = try outputDevice()
    let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    guard socket >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    defer { Darwin.close(socket) }
    var local = sockaddr_in()
    local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    local.sin_family = sa_family_t(AF_INET)
    local.sin_port = in_port_t(pcmPort).bigEndian
    local.sin_addr = in_addr(s_addr: in_addr_t(INADDR_LOOPBACK).bigEndian)
    let bindResult = withUnsafePointer(to: &local) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard bindResult == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    let flags = fcntl(socket, F_GETFL, 0)
    guard flags >= 0, fcntl(socket, F_SETFL, flags | O_NONBLOCK) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    let wav = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("macusbip-hal-smoke.wav")
    try makeTone(at: wav)
    defer { try? FileManager.default.removeItem(at: wav); try? setOutput(previous) }
    try setOutput(virtual)

    let player = Process()
    player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
    player.arguments = [wav.path]
    try player.run()
    var bytes = 0
    var packets = 0
    var nonzero = false
    var buffer = [UInt8](repeating: 0, count: 65536)
    let deadline = Date().addingTimeInterval(6)
    while Date() < deadline && (player.isRunning || Date().timeIntervalSince1970 < deadline.timeIntervalSince1970 - 4) {
        let count = recv(socket, &buffer, buffer.count, 0)
        if count > 0 {
            packets += 1
            bytes += count
            if !nonzero && buffer[..<count].contains(where: { $0 != 0 }) { nonzero = true }
        } else if errno != EAGAIN && errno != EWOULDBLOCK {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        usleep(2_000)
    }
    player.waitUntilExit()
    guard player.terminationStatus == 0 else { throw NSError(domain: "MacUSBIPHALSmoke", code: 6, userInfo: [NSLocalizedDescriptionKey: "afplay failed with status \(player.terminationStatus)"]) }
    guard packets > 0 && bytes > 0 && nonzero else {
        throw NSError(domain: "MacUSBIPHALSmoke", code: 7, userInfo: [NSLocalizedDescriptionKey: "No nonzero PCM reached UDP port \(pcmPort): packets=\(packets) bytes=\(bytes)"])
    }
    print("HAL_CAPTURE_OK packets=\(packets) bytes=\(bytes) nonzero_pcm=true sampleRate=48000 toneHz=440")
} catch {
    fputs("HAL_CAPTURE_FAILED: \(error.localizedDescription)\n", stderr)
    exit(1)
}
