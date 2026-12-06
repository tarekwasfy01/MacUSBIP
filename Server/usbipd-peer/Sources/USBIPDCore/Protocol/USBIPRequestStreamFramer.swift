// USBIPRequestStreamFramer.swift
// Reassembles USB/IP messages from arbitrary TCP receive chunks.

import Foundation

/// TCP is a byte stream: one receive callback is not guaranteed to contain one
/// USB/IP message. In particular, Go's `net.Conn.Write` can send a SUBMIT header
/// and its OUT payload separately. Keep incomplete requests until all bytes arrive.
public final class USBIPRequestStreamFramer {
    private static let commonHeaderSize = 8
    private static let importRequestSize = 40
    private static let basicHeaderSize = 20
    private static let submitPrefixSize = 48
    private static let maximumTransferSize = 16 << 20
    private static let isochronousDescriptorSize = 16

    private let lock = NSLock()
    private var pending = Data()

    public init() {}

    /// Append a TCP chunk and return each complete request currently buffered.
    /// Incomplete headers, bodies, and OUT payloads remain buffered for the next
    /// receive callback. Once an import request is emitted, parsing pauses until
    /// the caller observes the connection's new attached phase.
    public func append(_ bytes: Data, phase: USBIPConnectionState.Phase) throws -> [Data] {
        lock.lock()
        defer { lock.unlock() }

        if !bytes.isEmpty { pending.append(bytes) }
        var frames: [Data] = []

        while true {
            var messageLength: Int?
            var pausesForImport = false

            switch phase {
            case .handshake:
                guard pending.count >= Self.commonHeaderSize else { break }
                let version = Self.uint16(pending, at: 0)
                let command = Self.uint16(pending, at: 2)
                guard version == USBIPProtocol.version else {
                    throw USBIPProtocolError.invalidHeader
                }
                switch command {
                case USBIPProtocol.Command.requestDeviceList.rawValue:
                    messageLength = Self.commonHeaderSize
                case USBIPProtocol.Command.requestDeviceImport.rawValue:
                    messageLength = Self.importRequestSize
                    pausesForImport = true
                default:
                    throw USBIPProtocolError.invalidHeader
                }

            case .attached:
                guard pending.count >= Self.basicHeaderSize else { break }
                let command = Self.uint32(pending, at: 0)
                switch command {
                case USBIPProtocol.BasicCommand.submit.rawValue:
                    guard pending.count >= Self.submitPrefixSize else { break }
                    let direction = Self.uint32(pending, at: 12)
                    let transferLength = Self.uint32(pending, at: 24)
                    let packetCount = Self.uint32(pending, at: 32)
                    guard direction <= 1,
                          transferLength <= Self.maximumTransferSize,
                          packetCount <= UInt32(Self.maximumTransferSize / Self.isochronousDescriptorSize) else {
                        throw USBIPProtocolError.invalidDataLength
                    }
                    let descriptorBytes = Int(packetCount) * Self.isochronousDescriptorSize
                    let payloadBytes = direction == 0 ? Int(transferLength) : 0
                    let totalLength = Self.submitPrefixSize + descriptorBytes + payloadBytes
                    guard totalLength <= Self.submitPrefixSize + Self.maximumTransferSize + Self.maximumTransferSize else {
                        throw USBIPProtocolError.invalidDataLength
                    }
                    messageLength = totalLength
                case USBIPProtocol.BasicCommand.unlink.rawValue:
                    messageLength = Self.submitPrefixSize
                default:
                    throw USBIPProtocolError.invalidHeader
                }
            }

            guard let messageLength, pending.count >= messageLength else { break }
            frames.append(Data(pending.prefix(messageLength)))
            pending.removeSubrange(0..<messageLength)
            if pausesForImport { break }
        }

        let pendingLimit = Self.submitPrefixSize + 2 * Self.maximumTransferSize
        guard pending.count <= pendingLimit else { throw USBIPProtocolError.invalidDataLength }
        return frames
    }

    private static func uint16(_ data: Data, at offset: Int) -> UInt16 {
        (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
    }

    private static func uint32(_ data: Data, at offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24) | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8) | UInt32(data[offset + 3])
    }
}
