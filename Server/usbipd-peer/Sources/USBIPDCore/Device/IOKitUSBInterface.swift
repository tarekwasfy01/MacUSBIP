// IOKitUSBInterface.swift
// IOKit USB interface wrapper with all transfer types

import Foundation
import IOKit
import IOKit.usb
import IOUSBHost
import Common
import Darwin

@_silgen_name("usbip_host_interface_create")
private func usbipHostInterfaceCreate(_ service: UInt32, _ status: UnsafeMutablePointer<Int32>) -> UnsafeMutableRawPointer?
@_silgen_name("usbip_host_pipe_create")
private func usbipHostPipeCreate(_ interface: UnsafeMutableRawPointer, _ address: UInt8, _ status: UnsafeMutablePointer<Int32>) -> UnsafeMutableRawPointer?
@_silgen_name("usbip_host_device_configure")
private func usbipHostDeviceConfigure(_ device: UnsafeMutableRawPointer, _ configurationValue: UInt16) -> Int32
@_silgen_name("usbip_host_interface_set_alternate")
private func usbipHostInterfaceSetAlternate(_ interface: UnsafeMutableRawPointer, _ alternateSetting: UInt16) -> Int32
@_silgen_name("usbip_host_pipe_transfer_type")
private func usbipHostPipeTransferType(_ pipe: UnsafeMutableRawPointer) -> Int32
@_silgen_name("usbip_host_pipe_max_packet_size")
private func usbipHostPipeMaxPacketSize(_ pipe: UnsafeMutableRawPointer) -> Int32
@_silgen_name("usbip_host_interface_endpoint_type")
private func usbipHostInterfaceEndpointType(_ interface: UnsafeMutableRawPointer, _ address: UInt8) -> Int32
@_silgen_name("usbip_host_pipe_abort")
private func usbipHostPipeAbort(_ pipe: UnsafeMutableRawPointer) -> Int32
@_silgen_name("usbip_host_device_control")
private func usbipHostDeviceControl(_ device: UnsafeMutableRawPointer, _ requestType: UInt8, _ request: UInt8, _ value: UInt16, _ index: UInt16, _ length: UInt16, _ buffer: UnsafeMutableRawPointer?, _ timeout: UInt32, _ transferred: UnsafeMutablePointer<UInt32>) -> Int32
@_silgen_name("usbip_host_pipe_transfer")
private func usbipHostPipeTransfer(_ pipe: UnsafeMutableRawPointer, _ buffer: UnsafeMutableRawPointer?, _ length: UInt32, _ timeout: UInt32, _ isInterrupt: UInt8, _ isIn: UInt8, _ transferred: UnsafeMutablePointer<UInt32>) -> Int32
@_silgen_name("usbip_host_pipe_iso_transfer")
private func usbipHostPipeIsoTransfer(_ pipe: UnsafeMutableRawPointer, _ buffer: UnsafeMutableRawPointer, _ packetLengths: UnsafePointer<UInt32>, _ packetCount: UInt32, _ bufferLength: UInt32, _ frameNumber: UInt64, _ actualLengths: UnsafeMutablePointer<UInt32>, _ packetStatuses: UnsafeMutablePointer<Int32>) -> Int32
@_silgen_name("usbip_host_pipe_iso_transfer")
private func usbipHostPipeIsoTransfer(_ pipe: UnsafeMutableRawPointer, _ buffer: UnsafeMutableRawPointer, _ packetLengths: UnsafePointer<UInt32>, _ packetCount: UInt32, _ frameNumber: UInt64, _ actualLengths: UnsafeMutablePointer<UInt32>, _ packetStatuses: UnsafeMutablePointer<Int32>) -> Int32
@_silgen_name("usbip_host_object_destroy")
private func usbipHostObjectDestroy(_ object: UnsafeMutableRawPointer?)

private enum USBIPDeviceDiagnostic {
    private static let lock = NSLock()

    static func write(_ message: String) {
        guard let path = ProcessInfo.processInfo.environment["USBIP_DIAGNOSTIC_LOG"], !path.isEmpty,
              let data = "\(ISO8601DateFormatter().string(from: Date())) USBIO \(message)\n".data(using: .utf8) else { return }
        lock.lock()
        defer { lock.unlock() }
        do {
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: path) {
                let handle = try FileHandle(forWritingTo: url)
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                try handle.close()
            } else {
                try data.write(to: url, options: .atomic)
            }
        } catch { /* OS logging remains the fallback. */ }
    }
}

/// A USB device can have several simultaneously open interfaces, but macOS only
/// grants one exclusive IOUSBHostDevice capture for the physical device. Keep one
/// captured object per device and let interface wrappers retain it independently.
private enum SharedUSBHostDeviceCapture {
    private final class Entry {
        let device: IOUSBHostDevice
        var references: Int

        init(device: IOUSBHostDevice) {
            self.device = device
            self.references = 1
        }
    }

    private static let lock = NSLock()
    private static var entries: [String: Entry] = [:]

    static func acquire(deviceKey: String, service: io_service_t) throws -> (device: IOUSBHostDevice, reused: Bool) {
        lock.lock()
        defer { lock.unlock() }

        if let entry = entries[deviceKey] {
            entry.references += 1
            return (entry.device, true)
        }

        let device = try IOUSBHostDevice(
            __ioService: service,
            options: [.deviceCapture],
            queue: nil,
            interestHandler: nil
        )
        entries[deviceKey] = Entry(device: device)
        return (device, false)
    }

    static func release(deviceKey: String) {
        var deviceToDestroy: IOUSBHostDevice?
        lock.lock()
        if let entry = entries[deviceKey] {
            entry.references -= 1
            if entry.references == 0 {
                entries.removeValue(forKey: deviceKey)
                deviceToDestroy = entry.device
            }
        }
        lock.unlock()
        deviceToDestroy?.destroy()
    }
}

// IOKit constants manually defined since macros are unavailable
private let kIOUSBDeviceUserClientTypeID = CFUUIDGetConstantUUIDWithBytes(nil,
    0x9d, 0xc7, 0xb7, 0x80, 0x9e, 0xc0, 0x11, 0xd4,
    0xa5, 0x4f, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61)

private let kIOCFPlugInInterfaceID = CFUUIDGetConstantUUIDWithBytes(nil,
    0xc2, 0x44, 0xe8, 0x58, 0x10, 0x9c, 0x11, 0xd4,
    0x91, 0xd4, 0x00, 0x50, 0xe4, 0xc6, 0x42, 0x6f)

private let kIOUSBDeviceInterfaceID300 = CFUUIDGetConstantUUIDWithBytes(nil,
    0x39, 0x61, 0x04, 0xf7, 0x94, 0x3d, 0x48, 0x93,
    0x90, 0xf1, 0x69, 0xbd, 0x6c, 0xf5, 0xc2, 0xeb)

private let kIOUSBInterfaceUserClientTypeID = CFUUIDGetConstantUUIDWithBytes(nil,
    0x2d, 0x97, 0x86, 0xc6, 0x9e, 0xf3, 0x11, 0xd4,
    0xad, 0x51, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61)

private let kIOUSBInterfaceInterfaceID300 = CFUUIDGetConstantUUIDWithBytes(nil,
    0xbc, 0xea, 0xad, 0xdc, 0x88, 0x4d, 0x4f, 0x27,
    0x83, 0x40, 0x36, 0xd6, 0x9f, 0xab, 0x90, 0xf6)

/// IOKit's IOUSBLib interfaces are COM-style. QueryInterface hands back a pointer TO
/// a pointer to the interface struct, and every method takes that handle as its own
/// first argument — the C idiom is `(*handle)->Method(handle)`.
///
/// Binding the QueryInterface result one level too shallow (as the struct rather than
/// as a pointer to it) reads every function pointer from the wrong offset, so the first
/// call jumps to a garbage address. The symptom is SIGBUS / EXC_ARM_DA_ALIGN with a
/// destroyed stack, on first contact with real hardware.
typealias USBDeviceHandle = UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface300>?>
typealias USBInterfaceHandle = UnsafeMutablePointer<UnsafeMutablePointer<IOUSBInterfaceInterface300>?>

extension UnsafeMutablePointer where Pointee == UnsafeMutablePointer<IOUSBDeviceInterface300>? {
    /// The vtable behind the handle. Non-nil for any handle this file constructs:
    /// handles are only ever built from a QueryInterface that returned S_OK with a
    /// non-nil result, and are discarded on release.
    var vtable: IOUSBDeviceInterface300 { return pointee!.pointee }
}

extension UnsafeMutablePointer where Pointee == UnsafeMutablePointer<IOUSBInterfaceInterface300>? {
    /// See the device-handle counterpart above.
    var vtable: IOUSBInterfaceInterface300 { return pointee!.pointee }
}

/// IOKit wrapper for USB interface communication
public final class IOKitUSBInterface: @unchecked Sendable {

    // MARK: - Properties

    private let device: USBDevice
    private let interfaceNumber: UInt8
    private let logger: Logger

    /// IOKit USB device interface reference
    private var deviceInterface: USBDeviceHandle?

    /// IOKit USB interface references keyed by endpoint
    private var interfaceRefs: [UInt8: USBInterfaceHandle] = [:]

    /// Endpoint address -> (IOKit pipe reference, USB transfer type).
    ///
    /// IOKit addresses pipes by a 1-based index into the interface, which is not the
    /// endpoint number. The two coincide on simple devices and diverge as soon as an
    /// interface has gaps or more than a couple of endpoints, so deriving one from the
    /// other was only ever going to work by accident.
    private var pipesByEndpoint: [UInt8: (pipeRef: UInt8, transferType: UInt8)] = [:]

    /// Track interface open state
    private var isOpen: Bool = false

    /// IOKit device reference for the USB device
    private var deviceRef: io_service_t = 0

    /// Root-only capture terminates the current macOS drivers while this interface is
    /// shared. Keeping this object alive keeps the device captured; destroying it lets
    /// macOS reset the device and match its normal drivers again.
    private var capturedHostDevice: IOUSBHostDevice?
    private var capturedHostDeviceKey: String?
    private var capturedHostInterface: UnsafeMutableRawPointer?
    private var capturedHostPipes: [UInt8: UnsafeMutableRawPointer] = [:]
    private var capturedHostPipeTypes: [UInt8: UInt8] = [:]
    private var capturedInterfaceClass: UInt8?

    /// IOKit interface wrapper for testing
    private let ioKit: IOKitInterface

    /// One serial queue per endpoint, so that a blocking transfer on one endpoint does
    /// not hold up transfers on another. See `EndpointQueues` for why that matters.
    private let endpointQueues = EndpointQueues()

    // MARK: - Initialization

    public init(device: USBDevice, interfaceNumber: UInt8, ioKit: IOKitInterface = RealIOKitInterface()) throws {
        self.device = device
        self.interfaceNumber = interfaceNumber
        self.ioKit = ioKit
        self.logger = Logger(subsystem: "com.usbipd.core", category: "IOKitUSBInterface")
        // Endpoint queues are created lazily; the set of endpoints is not known until
        // the interface is open and its pipes discovered.

        try initializeIOKitReferences()
    }

    deinit {
        do {
            try close()
        } catch {
            logger.error("Failed to close USB interface during deinitialization: \(error)")
        }

        // A failed open leaves the device plugin reference for deinit to release.
        releaseCapturedHostDevice()

        if let deviceInterface {
            _ = deviceInterface.vtable.Release(deviceInterface)
        }

        if deviceRef != 0 {
            IOObjectRelease(deviceRef)
        }
    }

    // MARK: - Interface Lifecycle

    /// Open the USB interface for communication
    public func open() throws {
        guard !isOpen else {
            logger.debug("USB interface \(interfaceNumber) already open")
            return
        }

        return try executeIOKitOperation(operation: "open interface") {
            if geteuid() == 0 {
                try self.findAndOpenUSBInterface()
                self.isOpen = true
                self.logger.info("Opened captured IOUSBHost interface \(self.interfaceNumber)")
                return
            }

            // Open the device interface
            guard let deviceInterface = self.deviceInterface else {
                throw USBRequestError.deviceNotAvailable
            }

            // Open the parent and selected interface through IOUSBLib.
            self.logger.info("USBIP_DEVICE_OPEN_BEGIN", context: self.diagnosticDeviceContext)
            let openResult = deviceInterface.vtable.USBDeviceOpen(deviceInterface)
            self.logger.info("USBIP_DEVICE_OPEN_RESULT", context: self.diagnosticDeviceContext.merging([
                "iokitResult": Int32(openResult),
                "iokitResultHex": String(format: "0x%08x", UInt32(bitPattern: openResult)),
                "succeeded": openResult == kIOReturnSuccess
            ]) { _, new in new })
            USBIPDeviceDiagnostic.write("DEVICE_OPEN_RESULT device=\(self.device.busID)-\(self.device.deviceID) result=\(openResult) hex=\(String(format: "0x%08x", UInt32(bitPattern: openResult)))")
            guard openResult == kIOReturnSuccess else {
                self.logger.error("Failed to open USB device for sharing: \(openResult)")
                throw IOKitError.operationFailed("USBDeviceOpen", openResult)
            }

            // Find and open the specific USB interface
            do {
                try self.findAndOpenUSBInterface()
            } catch {
                // Release the open device if interface setup fails.
                _ = deviceInterface.vtable.USBDeviceClose(deviceInterface)
                throw error
            }

            self.isOpen = true
            self.logger.info("Successfully opened USB interface \(self.interfaceNumber)")
        }
    }

    /// Close the USB interface
    public func close() throws {
        guard isOpen else {
            if geteuid() == 0 { releaseCapturedHostResources() }
            releaseCapturedHostDevice()
            logger.debug("USB interface \(interfaceNumber) already closed")
            return
        }

        return try executeIOKitOperation(operation: "close interface") {
            if geteuid() == 0 {
                self.releaseCapturedHostResources()
                self.isOpen = false
                self.releaseCapturedHostDevice()
                self.logger.info("Closed captured IOUSBHost interface \(self.interfaceNumber)")
                return
            }

            // Close all interface references
            for (endpoint, interface) in self.interfaceRefs {
                let result = interface.vtable.USBInterfaceClose(interface)
                if result != kIOReturnSuccess {
                    self.logger.warning("Failed to close interface endpoint \(endpoint): \(result)")
                }
                // Release the interface
                _ = interface.vtable.Release(interface)
            }
            self.interfaceRefs.removeAll()

            // Close device interface
            if let deviceInterface = self.deviceInterface {
                let result = deviceInterface.vtable.USBDeviceClose(deviceInterface)
                if result != kIOReturnSuccess {
                    self.logger.warning("Failed to close device interface: \(result)")
                }
                // Release the device interface
                _ = deviceInterface.vtable.Release(deviceInterface)
                self.deviceInterface = nil
            }

            self.isOpen = false
            self.logger.info("Successfully closed USB interface \(self.interfaceNumber)")
            self.releaseCapturedHostDevice()
        }
    }

    // MARK: - Transfer Methods

    /// Execute a control transfer
    public func executeControlTransfer(
        endpoint: UInt8,
        setupPacket: Data,
        transferBuffer: Data?,
        timeout: UInt32
    ) async throws -> USBTransferResult {
        guard isOpen else {
            throw USBRequestError.deviceNotAvailable
        }

        guard setupPacket.count == 8 else {
            throw USBRequestError.setupPacketInvalid
        }

        return try await withCheckedThrowingContinuation { continuation in
            transferQueue(for: endpoint).async {
                do {
                    let result = try self.performControlTransfer(
                        endpoint: endpoint,
                        setupPacket: setupPacket,
                        transferBuffer: transferBuffer,
                        timeout: timeout
                    )
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// The serial queue owning transfers on one endpoint.
    private func transferQueue(for endpoint: UInt8) -> DispatchQueue {
        return endpointQueues.queue(for: endpoint)
    }

    /// Execute a bulk transfer
    public func executeBulkTransfer(
        endpoint: UInt8,
        data: Data?,
        bufferLength: UInt32,
        timeout: UInt32
    ) async throws -> USBTransferResult {
        guard isOpen else {
            throw USBRequestError.deviceNotAvailable
        }

        return try await withCheckedThrowingContinuation { continuation in
            transferQueue(for: endpoint).async {
                do {
                    let result = try self.performBulkTransfer(
                        endpoint: endpoint,
                        data: data,
                        bufferLength: bufferLength,
                        timeout: timeout
                    )
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Execute an interrupt transfer
    public func executeInterruptTransfer(
        endpoint: UInt8,
        data: Data?,
        bufferLength: UInt32,
        timeout: UInt32
    ) async throws -> USBTransferResult {
        guard isOpen else {
            throw USBRequestError.deviceNotAvailable
        }

        return try await withCheckedThrowingContinuation { continuation in
            transferQueue(for: endpoint).async {
                do {
                    let result = try self.performInterruptTransfer(
                        endpoint: endpoint,
                        data: data,
                        bufferLength: bufferLength,
                        timeout: timeout
                    )
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Execute an isochronous transfer
    public func executeIsochronousTransfer(
        endpoint: UInt8,
        data: Data?,
        bufferLength: UInt32,
        startFrame: UInt32,
        numberOfPackets: UInt32,
        packetLengths: [UInt32]
    ) async throws -> USBTransferResult {
        guard isOpen else {
            throw USBRequestError.deviceNotAvailable
        }

        return try await withCheckedThrowingContinuation { continuation in
            transferQueue(for: endpoint).async {
                do {
                    let result = try self.performIsochronousTransfer(
                        endpoint: endpoint,
                        data: data,
                        bufferLength: bufferLength,
                        startFrame: startFrame,
                        numberOfPackets: numberOfPackets,
                        packetLengths: packetLengths
                    )
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Private Implementation Methods

    private func initializeIOKitReferences() throws {
        // Find the IOKit service for this USB device
        deviceRef = try findIOKitServiceForDevice()

        // Apple permits deviceCapture to callers with root privileges even when the
        // app lacks com.apple.vm.device-access. The GUI never runs as root; only its
        // separately authorized USB/IP server reaches this branch.
        if geteuid() == 0 {
            logger.info("USBIP_DEVICE_CAPTURE_BEGIN", context: diagnosticDeviceContext)
            let captureKey = "\(device.busID)-\(device.deviceID)"
            USBIPDeviceDiagnostic.write("CAPTURE_BEGIN device=\(captureKey) uid=\(getuid()) euid=\(geteuid())")
            do {
                let capture = try SharedUSBHostDeviceCapture.acquire(deviceKey: captureKey, service: deviceRef)
                capturedHostDevice = capture.device
                capturedHostDeviceKey = captureKey
                USBIPDeviceDiagnostic.write("CAPTURE_\(capture.reused ? "SHARED" : "OK") device=\(captureKey)")
            } catch {
                USBIPDeviceDiagnostic.write("CAPTURE_ERROR device=\(captureKey) error=\(String(reflecting: error))")
                throw error
            }
            logger.info("USBIP_DEVICE_CAPTURE_OK", context: diagnosticDeviceContext)
        }

        // A captured IOUSBHostDevice owns the device's host-controller user client.
        // Opening a second legacy IOUSBLib user client for that device always fails
        // with kIOReturnExclusiveAccess. The root path uses IOUSBHost APIs throughout.
        if geteuid() != 0 {
            deviceInterface = try createDevicePluginInterface()
        }

        logger.info("Successfully initialized IOKit references for device \(device.busID)")
    }

    private func releaseCapturedHostDevice() {
        guard let capturedHostDevice else { return }
        self.capturedHostDevice = nil
        if let captureKey = capturedHostDeviceKey {
            capturedHostDeviceKey = nil
            SharedUSBHostDeviceCapture.release(deviceKey: captureKey)
        } else {
            capturedHostDevice.destroy()
        }
        logger.info("USBIP_DEVICE_CAPTURE_RELEASED", context: diagnosticDeviceContext)
    }

    private func findIOKitServiceForDevice() throws -> io_service_t {
        guard let wantedLocation = USBIPDeviceIdentity.locationID(for: device) else {
            throw IOKitError.serviceNotFound("Invalid USB port path \(device.busID)-\(device.deviceID)")
        }

        // Matching only VID/PID and returning the first result can open a different
        // identical device (or an old compatibility node). The transfer then goes to
        // the wrong physical USB port and descriptor inspection fails with EPROTO.
        // Discovery uses IOUSBHostDevice on current macOS, so resolve by its unique
        // locationID and verify VID/PID before returning the service.
        for serviceClass in ["IOUSBHostDevice", kIOUSBDeviceClassName] {
            guard let matchingDict = ioKit.serviceMatching(serviceClass) else { continue }
            var iterator: io_iterator_t = 0
            let result = ioKit.serviceGetMatchingServices(kIOMainPortDefault, matchingDict, &iterator)
            guard result == KERN_SUCCESS else {
                logger.error("Failed to enumerate \(serviceClass) USB services: \(result)")
                continue
            }
            defer { _ = ioKit.objectRelease(iterator) }

            while true {
                let serviceRef = ioKit.iteratorNext(iterator)
                guard serviceRef != 0 else { break }
                let location = ioKit.registryEntryCreateCFProperty(serviceRef, "locationID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
                let vendor = ioKit.registryEntryCreateCFProperty(serviceRef, kUSBVendorID as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
                let product = ioKit.registryEntryCreateCFProperty(serviceRef, kUSBProductID as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber

                if location?.uint32Value == wantedLocation,
                   vendor?.uint16Value == device.vendorID,
                   product?.uint16Value == device.productID {
                    logger.info("Resolved USB device at locationID 0x\(String(wantedLocation, radix: 16))")
                    return serviceRef
                }
                _ = ioKit.objectRelease(serviceRef)
            }
        }

        let identifier = String(format: "%04X:%04X", device.vendorID, device.productID)
        let message = "No matching USB service at locationID 0x\(String(wantedLocation, radix: 16)) for \(device.busID)-\(device.deviceID) (\(identifier))"
        logger.error("\(message)")
        throw IOKitError.serviceNotFound(message)
    }

    private func createDevicePluginInterface() throws -> USBDeviceHandle? {
        guard deviceRef != 0 else {
            throw IOKitError.invalidReference("Invalid device reference")
        }

        // Create plugin interface
        var pluginInterface: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0

        let result = IOCreatePlugInInterfaceForService(
            deviceRef,
            kIOUSBDeviceUserClientTypeID,
            kIOCFPlugInInterfaceID,
            &pluginInterface,
            &score
        )

        guard result == kIOReturnSuccess, let plugin = pluginInterface else {
            logger.error("Failed to create plugin interface: \(result)")
            throw IOKitError.pluginCreationFailed("IOCreatePlugInInterfaceForService", result)
        }

        defer {
            // Release the plugin interface after we're done with it
            _ = plugin.pointee?.pointee.Release(plugin)
        }

        // Query for the device interface
        var deviceInterface: UnsafeMutableRawPointer?
        let queryResult = plugin.pointee?.pointee.QueryInterface(
            plugin,
            CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID300),
            &deviceInterface
        )

        guard queryResult == S_OK, let deviceInterfacePtr = deviceInterface else {
            logger.error("Failed to query device interface: \(String(describing: queryResult))")
            throw IOKitError.interfaceCreationFailed("QueryInterface for device", IOReturn(queryResult ?? -2147483640))
        }

        let usbDeviceInterface = deviceInterfacePtr.assumingMemoryBound(
            to: UnsafeMutablePointer<IOUSBDeviceInterface300>?.self)
        logger.debug("Successfully created device plugin interface")

        return usbDeviceInterface
    }

    private func findCapturedHostInterfaceService(under entry: io_registry_entry_t, depth: Int = 0) -> io_service_t? {
        guard depth < 5 else { return nil }
        var iterator: io_iterator_t = 0
        guard ioKit.registryEntryGetChildIterator(entry, kIOServicePlane, &iterator) == KERN_SUCCESS else { return nil }
        defer { _ = ioKit.objectRelease(iterator) }
        while true {
            let child = ioKit.iteratorNext(iterator)
            guard child != 0 else { return nil }
            let className = ioKit.objectCopyClass(child) ?? ""
            if className == "IOUSBHostInterface" {
                let number = ioKit.registryEntryCreateCFProperty(child, "bInterfaceNumber" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
                if number?.intValue == Int(interfaceNumber) { return child }
            }
            if let nested = findCapturedHostInterfaceService(under: child, depth: depth + 1) {
                _ = ioKit.objectRelease(child)
                return nested
            }
            _ = ioKit.objectRelease(child)
        }
    }

    private func findAndOpenUSBInterface() throws {
        if geteuid() == 0 {
            guard let service = findCapturedHostInterfaceService(under: deviceRef) else {
                throw IOKitError.interfaceCreationFailed("IOUSBHostInterface \(interfaceNumber) not found after device capture", kIOReturnNotFound)
            }
            defer { _ = ioKit.objectRelease(service) }
            try openSpecificInterface(service)
            return
        }

        guard let deviceInterface = self.deviceInterface else {
            throw USBRequestError.deviceNotAvailable
        }

        // Create interface iterator with interface request
        var interfaceRequest = IOUSBFindInterfaceRequest()
        interfaceRequest.bInterfaceClass = UInt16(kIOUSBFindInterfaceDontCare)
        interfaceRequest.bInterfaceSubClass = UInt16(kIOUSBFindInterfaceDontCare)
        interfaceRequest.bInterfaceProtocol = UInt16(kIOUSBFindInterfaceDontCare)
        interfaceRequest.bAlternateSetting = UInt16(kIOUSBFindInterfaceDontCare)

        var interfaceIterator: io_iterator_t = 0
        let iteratorResult = deviceInterface.vtable.CreateInterfaceIterator(deviceInterface, &interfaceRequest, &interfaceIterator)

        guard iteratorResult == kIOReturnSuccess else {
            logger.error("Failed to create interface iterator: \(iteratorResult)")
            throw IOKitError.operationFailed("CreateInterfaceIterator", iteratorResult)
        }

        defer {
            _ = ioKit.objectRelease(interfaceIterator)
        }

        while true {
            let service = ioKit.iteratorNext(interfaceIterator)
            guard service != 0 else { break }
            defer { _ = ioKit.objectRelease(service) }

            let number = ioKit.registryEntryCreateCFProperty(
                service, "bInterfaceNumber" as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? NSNumber
            if number?.intValue == Int(interfaceNumber) {
                try openSpecificInterface(service)
                return
            }
        }

        throw IOKitError.interfaceCreationFailed("Interface \(interfaceNumber) not found", kIOReturnNotFound)
    }

    private func openSpecificInterface(_ interfaceService: io_service_t) throws {
        if geteuid() == 0 {
            let interfaceClass = ioKit.registryEntryCreateCFProperty(
                interfaceService, "bInterfaceClass" as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? NSNumber
            capturedInterfaceClass = interfaceClass.map { $0.uint8Value }
            var status: Int32 = 0
            guard let hostInterface = usbipHostInterfaceCreate(UInt32(interfaceService), &status) else {
                USBIPDeviceDiagnostic.write("HOST_INTERFACE_OPEN_ERROR device=\(device.busID)-\(device.deviceID) interface=\(interfaceNumber) result=\(status) hex=\(String(format: "0x%08x", UInt32(bitPattern: status)))")
                throw IOKitError.operationFailed("IOUSBHostInterface init", IOReturn(status))
            }
            capturedHostInterface = hostInterface
            USBIPDeviceDiagnostic.write("HOST_INTERFACE_OPEN_OK device=\(device.busID)-\(device.deviceID) interface=\(interfaceNumber)")
            return
        }

        // Create plugin interface for this specific interface
        var pluginInterface: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0

        let pluginResult = IOCreatePlugInInterfaceForService(
            interfaceService,
            kIOUSBInterfaceUserClientTypeID,
            kIOCFPlugInInterfaceID,
            &pluginInterface,
            &score
        )

        guard pluginResult == kIOReturnSuccess, let plugin = pluginInterface else {
            logger.error("Failed to create interface plugin: \(pluginResult)")
            throw IOKitError.pluginCreationFailed("Interface plugin creation", pluginResult)
        }

        defer {
            _ = plugin.pointee?.pointee.Release(plugin)
        }

        // Query for the interface
        var usbInterface: UnsafeMutableRawPointer?
        let queryResult = plugin.pointee?.pointee.QueryInterface(
            plugin,
            CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID300),
            &usbInterface
        )

        guard queryResult == S_OK, let interfacePtr = usbInterface else {
            logger.error("Failed to query interface: \(String(describing: queryResult))")
            throw IOKitError.interfaceCreationFailed("QueryInterface for interface", IOReturn(queryResult ?? -2147483640))
        }

        let interface = interfacePtr.assumingMemoryBound(
            to: UnsafeMutablePointer<IOUSBInterfaceInterface300>?.self)

        // USBInterfaceOpenSeize cannot evict macOS kernel/DriverKit owners. Probe
        // ownership before binding the device and use the normal interface open here.
        // This matches the supported IOUSBLib path used by the companion VSPC peer.
        logger.info("USBIP_INTERFACE_OPEN_BEGIN", context: diagnosticDeviceContext.merging([
            "interface": interfaceNumber
        ]) { _, new in new })
        let openResult = interface.vtable.USBInterfaceOpen(interface)
        logger.info("USBIP_INTERFACE_OPEN_RESULT", context: diagnosticDeviceContext.merging([
            "interface": interfaceNumber,
            "iokitResult": Int32(openResult),
            "iokitResultHex": String(format: "0x%08x", UInt32(bitPattern: openResult)),
            "succeeded": openResult == kIOReturnSuccess
        ]) { _, new in new })
        guard openResult == kIOReturnSuccess else {
            logger.error("Failed to open USB interface for sharing: \(openResult)")
            _ = interface.vtable.Release(interface)
            throw IOKitError.operationFailed("USBInterfaceOpen", openResult)
        }

        interfaceRefs[0] = interface
        logger.debug("Successfully opened USB interface \(interfaceNumber)")

        discoverPipes(on: interface)
    }

    /// Ask IOKit what pipes this interface actually has.
    ///
    /// USB/IP does not carry a transfer type on the wire — CMD_SUBMIT has no field for
    /// it — so the server is expected to know each endpoint's type from the device.
    /// Guessing it from the request's interval field misclassified every bulk endpoint
    /// with a non-zero bInterval, which is common: a J-Link reports bInterval 1 on both
    /// of its bulk pipes.
    private func discoverPipes(on interface: USBInterfaceHandle) {
        pipesByEndpoint.removeAll()

        var endpointCount: UInt8 = 0
        let countResult = interface.vtable.GetNumEndpoints(interface, &endpointCount)
        guard countResult == kIOReturnSuccess else {
            logger.warning("Could not read endpoint count: \(countResult)")
            return
        }

        // Pipe 0 is the default control pipe and is not reported by GetNumEndpoints.
        guard endpointCount > 0 else { return }

        for pipeRef in 1...endpointCount {
            var direction: UInt8 = 0
            var number: UInt8 = 0
            var transferType: UInt8 = 0
            var maxPacketSize: UInt16 = 0
            var interval: UInt8 = 0

            let result = interface.vtable.GetPipeProperties(
                interface, pipeRef, &direction, &number, &transferType, &maxPacketSize, &interval)
            guard result == kIOReturnSuccess else {
                logger.warning("Could not read properties for pipe \(pipeRef): \(result)")
                continue
            }

            // Direction 1 is IN, which USB encodes as bit 7 of the endpoint address.
            let address = direction == 1 ? (number | 0x80) : number
            pipesByEndpoint[address] = (pipeRef: pipeRef, transferType: transferType)

            logger.debug("""
                Pipe \(pipeRef): endpoint 0x\(String(address, radix: 16)), \
                type \(transferType), maxPacket \(maxPacketSize), interval \(interval)
                """)
        }
    }

    /// IOKit pipe reference for an endpoint address, or nil if the interface has no
    /// such endpoint.
    func pipeReference(for endpoint: UInt8) -> UInt8? {
        return pipesByEndpoint[endpoint]?.pipeRef
    }

    /// The endpoint's transfer type as the device reports it: 0 control, 1 isochronous,
    /// 2 bulk, 3 interrupt.
    public func transferType(for endpoint: UInt8) -> UInt8? {
        if geteuid() == 0 {
            if endpoint & 0x7f == 0 { return 0 }
            return capturedHostPipeType(for: endpoint)
        }
        return pipesByEndpoint[endpoint]?.transferType
    }

    private func capturedHostPipe(for endpoint: UInt8) -> UnsafeMutableRawPointer? {
        if let pipe = capturedHostPipes[endpoint] { return pipe }
        guard let interface = capturedHostInterface else { return nil }
        var status: Int32 = 0
        guard let pipe = usbipHostPipeCreate(interface, endpoint, &status) else {
            USBIPDeviceDiagnostic.write("HOST_PIPE_CREATE_ERROR device=\(device.busID)-\(device.deviceID) endpoint=0x\(String(endpoint, radix: 16)) result=\(status)")
            return nil
        }
        capturedHostPipes[endpoint] = pipe
        let rawType = usbipHostPipeTransferType(pipe)
        if rawType >= 0 { capturedHostPipeTypes[endpoint] = UInt8(rawType) }
        USBIPDeviceDiagnostic.write("HOST_PIPE_CREATE_OK device=\(device.busID)-\(device.deviceID) endpoint=0x\(String(endpoint, radix: 16)) type=\(rawType)")
        return pipe
    }

    private func capturedHostPipeType(for endpoint: UInt8) -> UInt8? {
        if let type = capturedHostPipeTypes[endpoint] { return type }
        guard let interface = capturedHostInterface else { return nil }
        let rawType = usbipHostInterfaceEndpointType(interface, endpoint)
        guard rawType >= 0 else { return nil }
        let type = UInt8(rawType)
        capturedHostPipeTypes[endpoint] = type
        return type
    }

    private func releaseCapturedHostResources() {
        releaseCapturedHostPipes()
        if let interface = capturedHostInterface { usbipHostObjectDestroy(interface) }
        capturedHostInterface = nil
    }

    private func releaseCapturedHostPipes() {
        for pipe in capturedHostPipes.values { usbipHostObjectDestroy(pipe) }
        capturedHostPipes.removeAll()
        capturedHostPipeTypes.removeAll()
    }

    private func performCapturedHostPipeTransfer(endpoint: UInt8, data: Data?, bufferLength: UInt32,
                                                 timeout: UInt32, isInterrupt: Bool) throws -> USBTransferResult {
        guard let pipe = capturedHostPipe(for: endpoint) else {
            throw USBRequestError.endpointNotFound(endpoint)
        }
        let isIn = (endpoint & 0x80) != 0
        let requestedLength = isIn ? bufferLength : UInt32(data?.count ?? 0)
        if capturedInterfaceClass == 0x08, !isIn, let data,
           let command = massStorageBOTCommand(data) {
            let range = command.lba.map { " lba=\($0) blocks=\(command.blocks ?? 0)" } ?? ""
            USBIPDeviceDiagnostic.write("HOST_MSC_BOT_CBW device=\(device.busID)-\(device.deviceID) endpoint=0x\(String(endpoint, radix: 16)) tag=\(command.tag) opcode=0x\(String(format: "%02x", command.opcode)) lun=\(command.lun) expected=\(command.expectedLength) directionIn=\(command.directionIn)\(range)")
        }
        let pipeMaxPacket = usbipHostPipeMaxPacketSize(pipe)
        // Keep writes (including BOT/SCSI payloads) as one physical pipe
        // request. Splitting a bulk-OUT write into packet-sized host requests
        // regressed the working 0.1.56 path: the stick accepted data but could
        // stop returning the following CSW. Packet splitting remains limited
        // to bulk-IN reads, where the 2 KiB chunk workaround was verified.
        if capturedInterfaceClass == 0x08, !isInterrupt, isIn, pipeMaxPacket > 0,
           requestedLength > UInt32(pipeMaxPacket) {
            let transfer = performMassStorageBulkTransfer(pipe: pipe, data: data,
                                                          length: requestedLength, timeout: timeout,
                                                          isIn: isIn, maxPacket: UInt32(pipeMaxPacket))
            USBIPDeviceDiagnostic.write("HOST_MSC_CHUNKED_TRANSFER device=\(device.busID)-\(device.deviceID) endpoint=0x\(String(endpoint, radix: 16)) in=\(isIn) requested=\(requestedLength) maxPacket=\(pipeMaxPacket) chunks=\(transfer.chunks) actual=\(transfer.actualLength) result=\(transfer.result) hex=\(String(format: "0x%08x", UInt32(bitPattern: transfer.result)))")
            if capturedInterfaceClass == 0x08, isIn, transfer.result == kIOReturnSuccess,
               let status = massStorageBOTStatus(transfer.data ?? Data()) {
                USBIPDeviceDiagnostic.write("HOST_MSC_BOT_CSW device=\(device.busID)-\(device.deviceID) endpoint=0x\(String(endpoint, radix: 16)) tag=\(status.tag) status=\(status.status) residue=\(status.residue)")
            }
            return USBTransferResult(status: USBStatus(rawValue: USBErrorMapping.mapIOKitError(transfer.result)) ?? .requestFailed,
                                     actualLength: transfer.actualLength, data: transfer.data,
                                     completionTime: Date().timeIntervalSince1970)
        }
        var actualLength: UInt32 = 0
        let result: IOReturn
        var receivedData: Data?
        if isIn {
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, Int(bufferLength)))
            defer { buffer.deallocate() }
            result = IOReturn(usbipHostPipeTransfer(pipe, UnsafeMutableRawPointer(buffer), bufferLength,
                                                    timeout, isInterrupt ? 1 : 0, 1, &actualLength))
            if result == kIOReturnSuccess && actualLength > 0 {
                receivedData = Data(bytes: buffer, count: Int(actualLength))
            }
        } else if let data, !data.isEmpty {
            result = data.withUnsafeBytes { bytes in
                IOReturn(usbipHostPipeTransfer(pipe, UnsafeMutableRawPointer(mutating: bytes.baseAddress!),
                                               UInt32(data.count), timeout, isInterrupt ? 1 : 0, 0,
                                               &actualLength))
            }
        } else {
            result = IOReturn(usbipHostPipeTransfer(pipe, nil, 0, timeout, isInterrupt ? 1 : 0, 0,
                                                    &actualLength))
        }
        USBIPDeviceDiagnostic.write("HOST_PIPE_TRANSFER device=\(device.busID)-\(device.deviceID) endpoint=0x\(String(endpoint, radix: 16)) interrupt=\(isInterrupt) in=\(isIn) requested=\(requestedLength) actual=\(actualLength) result=\(result) hex=\(String(format: "0x%08x", UInt32(bitPattern: result)))")
        if capturedInterfaceClass == 0x08, isIn, result == kIOReturnSuccess,
           let receivedData, let status = massStorageBOTStatus(receivedData) {
            USBIPDeviceDiagnostic.write("HOST_MSC_BOT_CSW device=\(device.busID)-\(device.deviceID) endpoint=0x\(String(endpoint, radix: 16)) tag=\(status.tag) status=\(status.status) residue=\(status.residue)")
        }
        return USBTransferResult(status: USBStatus(rawValue: USBErrorMapping.mapIOKitError(result)) ?? .requestFailed,
                                 actualLength: actualLength, data: receivedData,
                                 completionTime: Date().timeIntervalSince1970)
    }

    /// Keep a SCSI/BOT data phase intact while issuing physical host-pipe requests
    /// no larger than one endpoint packet in either direction. Some flash
    /// controllers wedge when a single IOUSBHostPipe request spans multiple
    /// packets. The USB/IP URB still completes as one transfer with the combined
    /// data and actual length.
    private func performMassStorageBulkTransfer(pipe: UnsafeMutableRawPointer, data: Data?,
                                                length: UInt32, timeout: UInt32, isIn: Bool,
                                                maxPacket: UInt32) -> (result: IOReturn, actualLength: UInt32, data: Data?, chunks: UInt32) {
        guard length > 0, maxPacket > 0, isIn || (data?.count == Int(length)) else {
            return (kIOReturnBadArgument, 0, nil, 0)
        }
        var offset: UInt32 = 0
        var chunks: UInt32 = 0
        var received = Data()
        while offset < length {
            let chunkLength = min(maxPacket, length - offset)
            var chunkActual: UInt32 = 0
            let result: IOReturn
            if isIn {
                let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: Int(chunkLength))
                result = IOReturn(usbipHostPipeTransfer(pipe, UnsafeMutableRawPointer(buffer), chunkLength,
                                                        timeout, 0, 1, &chunkActual))
                if result == kIOReturnSuccess, chunkActual > 0 {
                    received.append(contentsOf: UnsafeBufferPointer(start: buffer, count: Int(min(chunkActual, chunkLength))))
                }
                buffer.deallocate()
            } else {
                guard let data else { return (kIOReturnBadArgument, offset, nil, chunks) }
                result = data.withUnsafeBytes { bytes in
                    guard let base = bytes.baseAddress else { return kIOReturnBadArgument }
                    return IOReturn(usbipHostPipeTransfer(pipe,
                                                          UnsafeMutableRawPointer(mutating: base.advanced(by: Int(offset))),
                                                          chunkLength, timeout, 0, 0, &chunkActual))
                }
            }
            chunks += 1
            guard result == kIOReturnSuccess else {
                return (result, offset + min(chunkActual, chunkLength), isIn ? received : nil, chunks)
            }
            offset += min(chunkActual, chunkLength)
            // A short packet terminates the current bulk transfer. Do not issue
            // another physical read; report the combined short completion as-is.
            if chunkActual < chunkLength { break }
        }
        return (kIOReturnSuccess, offset, isIn ? received : nil, chunks)
    }

    private func massStorageBOTCommand(_ data: Data) -> (tag: UInt32, opcode: UInt8, lun: UInt8, expectedLength: UInt32, directionIn: Bool, lba: UInt64?, blocks: UInt32?)? {
        guard data.count >= 31,
              data[0] == 0x55, data[1] == 0x53, data[2] == 0x42, data[3] == 0x43,
              data[14] > 0, data[14] <= 16 else { return nil }
        let tag = UInt32(data[4]) | UInt32(data[5]) << 8 | UInt32(data[6]) << 16 | UInt32(data[7]) << 24
        let length = UInt32(data[8]) | UInt32(data[9]) << 8 | UInt32(data[10]) << 16 | UInt32(data[11]) << 24
        let opcode = data[15]
        let cdbLength = Int(data[14])
        let lba: UInt64?
        let blocks: UInt32?
        if (opcode == 0x28 || opcode == 0x2a), cdbLength >= 10 {
            lba = UInt64(data[17]) << 24 | UInt64(data[18]) << 16 | UInt64(data[19]) << 8 | UInt64(data[20])
            blocks = UInt32(data[22]) << 8 | UInt32(data[23])
        } else if (opcode == 0x88 || opcode == 0x8a), cdbLength >= 16 {
            lba = UInt64(data[17]) << 56 | UInt64(data[18]) << 48 | UInt64(data[19]) << 40 | UInt64(data[20]) << 32
                | UInt64(data[21]) << 24 | UInt64(data[22]) << 16 | UInt64(data[23]) << 8 | UInt64(data[24])
            blocks = UInt32(data[25]) << 24 | UInt32(data[26]) << 16 | UInt32(data[27]) << 8 | UInt32(data[28])
        } else {
            lba = nil
            blocks = nil
        }
        return (tag, opcode, data[13], length, data[12] & 0x80 != 0, lba, blocks)
    }

    private func massStorageBOTStatus(_ data: Data) -> (tag: UInt32, status: UInt8, residue: UInt32)? {
        guard data.count >= 13,
              data[0] == 0x55, data[1] == 0x53, data[2] == 0x42, data[3] == 0x53 else { return nil }
        let tag = UInt32(data[4]) | UInt32(data[5]) << 8 | UInt32(data[6]) << 16 | UInt32(data[7]) << 24
        let residue = UInt32(data[8]) | UInt32(data[9]) << 8 | UInt32(data[10]) << 16 | UInt32(data[11]) << 24
        return (tag, data[12], residue)
    }

    // Note: openSpecificInterface method removed - will be implemented in task 4 when we add transfer execution

    private func performControlTransfer(
        endpoint: UInt8,
        setupPacket: Data,
        transferBuffer: Data?,
        timeout: UInt32
    ) throws -> USBTransferResult {

        guard self.deviceInterface != nil || self.capturedHostDevice != nil else {
            throw USBRequestError.deviceNotAvailable
        }

        // Validate transfer parameters
        guard timeout > 0 && timeout <= 60000 else {
            throw USBRequestError.timeoutInvalid(timeout)
        }

        guard setupPacket.count == 8 else {
            throw USBRequestError.setupPacketInvalid
        }

        // Extract setup packet components.
        //
        // This used to return `bytes.bindMemory(to:)` out of `setupPacket.withUnsafeBytes`.
        // That pointer is only valid inside the closure, so every read below was of freed
        // memory. Debug builds happened to leave the bytes intact and worked; optimised
        // builds did not, so bmRequestType, bRequest, wValue, wIndex and wLength became
        // garbage, the device received a malformed request and stalled the pipe —
        // kIOUSBPipeStalled, surfacing to clients as EPROTO. Copying is cheap: eight bytes.
        let setupBytes = [UInt8](setupPacket)

        let bmRequestType = setupBytes[0]
        let bRequest = setupBytes[1]
        let wValue = UInt16(setupBytes[2]) | (UInt16(setupBytes[3]) << 8)
        let wIndex = UInt16(setupBytes[4]) | (UInt16(setupBytes[5]) << 8)
        let wLength = UInt16(setupBytes[6]) | (UInt16(setupBytes[7]) << 8)

        // Validate buffer size for OUT transfers (host to device)
        if (bmRequestType & 0x80) == 0 {  // OUT transfer
            if let transferBuffer = transferBuffer {
                guard transferBuffer.count == Int(wLength) else {
                    throw USBRequestError.bufferSizeMismatch(expected: UInt32(wLength), actual: UInt32(transferBuffer.count))
                }
            } else if wLength > 0 {
                throw USBRequestError.setupPacketInvalid
            }
        }

        logger.debug("Control transfer: bmRequestType=0x\(String(bmRequestType, radix: 16)), bRequest=0x\(String(bRequest, radix: 16)), wValue=0x\(String(wValue, radix: 16)), wIndex=0x\(String(wIndex, radix: 16)), wLength=\(wLength)")

        // Prepare data buffer
        var dataBuffer: UnsafeMutablePointer<UInt8>? = nil
        var actualLength: UInt32 = 0

        if let transferBuffer = transferBuffer, !transferBuffer.isEmpty {
            dataBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: transferBuffer.count)
            _ = transferBuffer.copyBytes(to: UnsafeMutableBufferPointer(start: dataBuffer!, count: transferBuffer.count))
        } else if wLength > 0 {
            dataBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: Int(wLength))
        }

        defer {
            dataBuffer?.deallocate()
        }

        // Create IOKit request structure
        var request = IOUSBDevRequest()
        request.bmRequestType = bmRequestType
        request.bRequest = bRequest
        request.wValue = wValue
        request.wIndex = wIndex
        request.wLength = wLength
        request.pData = UnsafeMutableRawPointer(dataBuffer)
        request.wLenDone = 0

        // Execute the control transfer
        let startTime = Date().timeIntervalSince1970
        var result: IOReturn

        if let hostDevice = self.capturedHostDevice {
            var transferred: UInt32 = 0
            let hostPointer = Unmanaged.passUnretained(hostDevice).toOpaque()
            let hostResult: Int32
            // IOUSBHostDevice rejects SET_CONFIGURATION when sent as a raw control
            // request (kIOReturnNotPermitted). Use the host-framework operation that
            // also tears down and rematches interface services.
            if bmRequestType == 0x00 && bRequest == 9 && wLength == 0 {
                releaseCapturedHostResources()
                hostResult = usbipHostDeviceConfigure(hostPointer, wValue)
                USBIPDeviceDiagnostic.write("HOST_DEVICE_CONFIGURE device=\(device.busID)-\(device.deviceID) value=\(wValue) result=\(hostResult) hex=\(String(format: "0x%08x", UInt32(bitPattern: hostResult)))")
                if hostResult == kIOReturnSuccess {
                    do { try findAndOpenUSBInterface() }
                    catch {
                        USBIPDeviceDiagnostic.write("HOST_INTERFACE_REOPEN_ERROR device=\(device.busID)-\(device.deviceID) error=\(String(reflecting: error))")
                    }
                }
            } else if bmRequestType == 0x01 && bRequest == 11 && wLength == 0 && wIndex == UInt16(interfaceNumber) {
                releaseCapturedHostPipes()
                guard let hostInterface = capturedHostInterface else {
                    throw USBRequestError.deviceNotAvailable
                }
                hostResult = usbipHostInterfaceSetAlternate(hostInterface, wValue)
                USBIPDeviceDiagnostic.write("HOST_INTERFACE_SET_ALTERNATE device=\(device.busID)-\(device.deviceID) interface=\(wIndex) value=\(wValue) result=\(hostResult) hex=\(String(format: "0x%08x", UInt32(bitPattern: hostResult)))")
            } else {
                if capturedHostInterface == nil { try findAndOpenUSBInterface() }
                hostResult = usbipHostDeviceControl(
                    hostPointer, bmRequestType, bRequest, wValue, wIndex, wLength,
                    dataBuffer.map(UnsafeMutableRawPointer.init), timeout, &transferred)
            }
            if (bmRequestType == 0x00 && bRequest == 9) || (bmRequestType == 0x01 && bRequest == 11) {
                transferred = 0
            }
            result = IOReturn(hostResult)
            actualLength = transferred
            request.wLenDone = transferred
            USBIPDeviceDiagnostic.write("HOST_DEVICE_REQUEST_RESULT device=\(device.busID)-\(device.deviceID) result=\(hostResult) hex=\(String(format: "0x%08x", UInt32(bitPattern: hostResult))) request=\(String(format: "%02x %02x %04x %04x %04x", bmRequestType, bRequest, wValue, wIndex, wLength)) transferred=\(transferred)")
        } else if let deviceInterface = self.deviceInterface {
            // Perform the actual IOKit device request
            result = deviceInterface.vtable.DeviceRequest(deviceInterface, &request)
            USBIPDeviceDiagnostic.write("DEVICE_REQUEST_RESULT device=\(device.busID)-\(device.deviceID) result=\(result) hex=\(String(format: "%08x", UInt32(bitPattern: result))) request=\(String(format: "%02x %02x %04x %04x %04x", bmRequestType, bRequest, wValue, wIndex, wLength)) transferred=\(request.wLenDone)")
            actualLength = UInt32(request.wLenDone)

            if result == kIOReturnSuccess {
                logger.debug("Control transfer completed successfully: \(request.wLenDone) bytes transferred")
            } else {
                logger.warning("Control transfer failed with IOKit result: \(result)")
            }
        } else {
            logger.error("Device interface not available for control transfer")
            result = kIOReturnNoDevice
        }

        let completionTime = Date().timeIntervalSince1970
        logger.debug("Control transfer took \((completionTime - startTime) * 1000)ms")

        // Process result
        // BOT allows a single-LUN mass-storage interface to STALL GET_MAX_LUN.
        // IOUSBHostDevice reports that STALL as kIOReturnNotResponding. On the
        // importing Mac, forwarding the STALL through IOUSBHostControllerInterface
        // can make IOUSBMassStorageDriver retry GET_MAX_LUN/GET_STATUS and submit a
        // CBW for a bogus LUN. A successful one-byte response containing zero has
        // the same meaning for this specified single-LUN fallback and avoids the
        // virtual-HCI STALL handling bug. Never apply this to other requests or
        // errors: only the exact BOT GET_MAX_LUN request and a no-response result.
        let isSingleLUNFallback = capturedInterfaceClass == 0x08
            && bmRequestType == 0xA1
            && bRequest == 0xFE
            && wValue == 0
            && wIndex == UInt16(interfaceNumber)
            && wLength == 1
            && result == kIOReturnNotResponding
        if isSingleLUNFallback {
            dataBuffer?.pointee = 0
            actualLength = 1
            request.wLenDone = 1
            USBIPDeviceDiagnostic.write("BOT_GET_MAX_LUN_FALLBACK device=\(device.busID)-\(device.deviceID) interface=\(interfaceNumber) result=maxLUN0 synthetic=true")
            result = kIOReturnSuccess
        }
        let status = USBErrorMapping.mapIOKitError(result)
        if self.capturedHostDevice == nil { actualLength = UInt32(request.wLenDone) }
        if result != kIOReturnSuccess {
            logTransferFailure(
                operation: "DeviceRequest",
                endpoint: endpoint,
                direction: (bmRequestType & 0x80) != 0 ? "IN" : "OUT",
                requestedBytes: UInt32(wLength),
                result: result,
                details: [
                    "bmRequestType": String(format: "0x%02x", bmRequestType),
                    "bRequest": String(format: "0x%02x", bRequest),
                    "wValue": String(format: "0x%04x", wValue),
                    "wIndex": String(format: "0x%04x", wIndex)
                ]
            )
        }

        // Copy received data for IN transfers
        var receivedData: Data? = nil
        if result == kIOReturnSuccess && actualLength > 0 && (bmRequestType & 0x80) != 0 {
            receivedData = Data(bytes: dataBuffer!, count: Int(actualLength))
        }

        return USBTransferResult(
            status: USBStatus(rawValue: status) ?? .requestFailed,
            actualLength: actualLength,
            data: receivedData,
            completionTime: completionTime
        )
    }

    private func performBulkTransfer(
        endpoint: UInt8,
        data: Data?,
        bufferLength: UInt32,
        timeout: UInt32
    ) throws -> USBTransferResult {

        // Validate parameters
        guard timeout > 0 && timeout <= 60000 else {
            throw USBRequestError.timeoutInvalid(timeout)
        }

        guard bufferLength > 0 else {
            throw USBRequestError.invalidParameters
        }

        // Check if this is an IN or OUT transfer based on endpoint direction
        let isInTransfer = (endpoint & 0x80) != 0
        if capturedHostDevice != nil {
            return try performCapturedHostPipeTransfer(endpoint: endpoint, data: data,
                                                       bufferLength: bufferLength, timeout: timeout,
                                                       isInterrupt: false)
        }
        guard let pipeRef = pipeReference(for: endpoint) else {
            logger.error("No pipe for endpoint 0x\(String(endpoint, radix: 16))")
            throw USBRequestError.invalidParameters
        }

        logger.debug("Bulk transfer: endpoint=0x\(String(endpoint, radix: 16)), direction=\(isInTransfer ? "IN" : "OUT"), bufferLength=\(bufferLength)")

        // Get interface reference (using endpoint 0 for now, will be enhanced with proper endpoint discovery)
        guard let interface = interfaceRefs[0] else {
            logger.error("No interface reference available for bulk transfer")
            throw USBRequestError.deviceNotAvailable
        }

        let startTime = Date().timeIntervalSince1970
        var actualLength: UInt32 = 0
        var transferData: Data?
        let result: IOReturn

        if isInTransfer {
            // IN transfer (device to host) - ReadPipeTO.
            //
            // This used ReadPipe, which has no timeout and blocks until the device
            // sends something. A bulk IN request on an endpoint with nothing to say
            // therefore hung forever: the URB timeout was set but never reached IOKit,
            // and the client waited on a reply the server would not produce until the
            // device happened to speak. The timeout arguments are noData and
            // completion, matching the interrupt path.
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: Int(bufferLength))
            defer { buffer.deallocate() }

            // ReadPipeTO's size argument is in/out: on entry it is the capacity of the
            // buffer, on return the number of bytes actually read. Leaving it at 0 told
            // IOKit the buffer could hold nothing, so any packet the device sent
            // overran it — kIOReturnOverrun, reported to the client as EMSGSIZE. Every
            // IN transfer on this path failed that way.
            actualLength = bufferLength
            result = interface.vtable.ReadPipeTO(interface, pipeRef, buffer, &actualLength, timeout, timeout)

            if result == kIOReturnSuccess && actualLength > 0 {
                transferData = Data(bytes: buffer, count: Int(actualLength))
                logger.debug("Bulk IN transfer completed: \(actualLength) bytes read")
            } else if result == kIOReturnTimeout {
                // actualLength was primed with the buffer capacity for IOKit's in/out
                // contract, and IOKit does not reset it when nothing was read. Left
                // as-is, RET_SUBMIT reported a full buffer alongside a failure status
                // and no payload, so a client reading that many bytes desynchronised.
                actualLength = 0
                logger.debug("Bulk IN transfer timed out after \(timeout)ms")
            } else {
                actualLength = 0
                logger.warning("Bulk IN transfer failed with result: \(result)")
            }
        } else {
            // OUT transfer (host to device) - WritePipe
            if let data = data {
                guard data.count <= Int(bufferLength) else {
                    throw USBRequestError.bufferSizeMismatch(expected: bufferLength, actual: UInt32(data.count))
                }

                actualLength = UInt32(data.count)
                result = data.withUnsafeBytes { bytes in
                    let buffer = UnsafeMutableRawPointer(mutating: bytes.baseAddress!)
                    return interface.vtable.WritePipeTO(interface, pipeRef, buffer, actualLength, timeout, timeout)
                }

                if result == kIOReturnSuccess {
                    logger.debug("Bulk OUT transfer completed: \(actualLength) bytes written")
                } else if result == kIOReturnTimeout {
                    logger.debug("Bulk OUT transfer timed out after \(timeout)ms")
                } else {
                    logger.warning("Bulk OUT transfer failed with result: \(result)")
                }
            } else {
                logger.error("No data provided for bulk OUT transfer")
                result = kIOReturnBadArgument
            }
        }

        let completionTime = Date().timeIntervalSince1970
        logger.debug("Bulk transfer took \((completionTime - startTime) * 1000)ms")

        // Map result and return
        let status = USBErrorMapping.mapIOKitError(result)
        if result != kIOReturnSuccess {
            logTransferFailure(operation: "PipeTransfer", endpoint: endpoint,
                               direction: (endpoint & 0x80) != 0 ? "IN" : "OUT",
                               requestedBytes: bufferLength, result: result,
                               details: ["transferType": "bulk", "pipe": pipeRef])
        }

        return USBTransferResult(
            status: USBStatus(rawValue: status) ?? .requestFailed,
            actualLength: actualLength,
            data: transferData,
            completionTime: completionTime
        )
    }

    private func performInterruptTransfer(
        endpoint: UInt8,
        data: Data?,
        bufferLength: UInt32,
        timeout: UInt32
    ) throws -> USBTransferResult {

        // Validate parameters
        guard timeout > 0 && timeout <= 60000 else {
            throw USBRequestError.timeoutInvalid(timeout)
        }

        guard bufferLength > 0 && bufferLength <= 8192 else {  // Interrupt transfers typically have smaller payloads
            throw USBRequestError.invalidParameters
        }

        // Check if this is an IN or OUT transfer based on endpoint direction
        let isInTransfer = (endpoint & 0x80) != 0
        if capturedHostDevice != nil {
            return try performCapturedHostPipeTransfer(endpoint: endpoint, data: data,
                                                       bufferLength: bufferLength, timeout: timeout,
                                                       isInterrupt: true)
        }
        guard let pipeRef = pipeReference(for: endpoint) else {
            logger.error("No pipe for endpoint 0x\(String(endpoint, radix: 16))")
            throw USBRequestError.invalidParameters
        }

        logger.debug("Interrupt transfer: endpoint=0x\(String(endpoint, radix: 16)), direction=\(isInTransfer ? "IN" : "OUT"), bufferLength=\(bufferLength)")

        // Get interface reference (using endpoint 0 for now, will be enhanced with proper endpoint discovery)
        guard let interface = interfaceRefs[0] else {
            logger.error("No interface reference available for interrupt transfer")
            throw USBRequestError.deviceNotAvailable
        }

        let startTime = Date().timeIntervalSince1970
        var actualLength: UInt32 = 0
        var transferData: Data?
        let result: IOReturn

        if isInTransfer {
            // IN transfer (device to host) - ReadPipeTO with timeout for interrupt handling
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: Int(bufferLength))
            defer { buffer.deallocate() }

            // Use timeout-based read for interrupt transfers to handle periodic polling
            // ReadPipeTO's size argument is in/out: on entry it is the capacity of the
            // buffer, on return the number of bytes actually read. Leaving it at 0 told
            // IOKit the buffer could hold nothing, so any packet the device sent
            // overran it — kIOReturnOverrun, reported to the client as EMSGSIZE. Every
            // IN transfer on this path failed that way.
            actualLength = bufferLength
            result = interface.vtable.ReadPipeTO(interface, pipeRef, buffer, &actualLength, timeout, timeout)

            if result == kIOReturnSuccess && actualLength > 0 {
                transferData = Data(bytes: buffer, count: Int(actualLength))
                logger.debug("Interrupt IN transfer completed: \(actualLength) bytes read")
            } else if result == kIOReturnTimeout {
                // actualLength was primed with the buffer capacity for IOKit's in/out
                // contract, and IOKit does not reset it when nothing was read. Left
                // as-is, RET_SUBMIT reported a full buffer alongside a failure status
                // and no payload, so a client reading that many bytes desynchronised.
                actualLength = 0
                logger.debug("Interrupt IN transfer timed out (normal for polling)")
            } else {
                actualLength = 0
                logger.warning("Interrupt IN transfer failed with result: \(result)")
            }
        } else {
            // OUT transfer (host to device) - WritePipeTO with timeout
            if let data = data {
                guard data.count <= Int(bufferLength) else {
                    throw USBRequestError.bufferSizeMismatch(expected: bufferLength, actual: UInt32(data.count))
                }

                actualLength = UInt32(data.count)
                result = data.withUnsafeBytes { bytes in
                    let buffer = UnsafeMutableRawPointer(mutating: bytes.baseAddress!)
                    return interface.vtable.WritePipeTO(interface, pipeRef, buffer, actualLength, timeout, timeout)
                }

                if result == kIOReturnSuccess {
                    logger.debug("Interrupt OUT transfer completed: \(actualLength) bytes written")
                } else {
                    logger.warning("Interrupt OUT transfer failed with result: \(result)")
                }
            } else {
                logger.error("No data provided for interrupt OUT transfer")
                result = kIOReturnBadArgument
            }
        }

        let completionTime = Date().timeIntervalSince1970
        logger.debug("Interrupt transfer took \((completionTime - startTime) * 1000)ms")

        // Map result and return
        let status = USBErrorMapping.mapIOKitError(result)
        if result != kIOReturnSuccess {
            logTransferFailure(operation: "PipeTransfer", endpoint: endpoint,
                               direction: (endpoint & 0x80) != 0 ? "IN" : "OUT",
                               requestedBytes: bufferLength, result: result,
                               details: ["transferType": "interrupt", "pipe": pipeRef])
        }

        return USBTransferResult(
            status: USBStatus(rawValue: status) ?? .requestFailed,
            actualLength: actualLength,
            data: transferData,
            completionTime: completionTime
        )
    }

    private func performIsochronousTransfer(
        endpoint: UInt8,
        data: Data?,
        bufferLength: UInt32,
        startFrame: UInt32,
        numberOfPackets: UInt32,
        packetLengths: [UInt32]
    ) throws -> USBTransferResult {

        // Validate parameters for isochronous transfers
        guard numberOfPackets > 0 && numberOfPackets <= 1024 &&
              packetLengths.count == Int(numberOfPackets) else {  // Reasonable limit for frame packets
            throw USBRequestError.invalidParameters
        }

        guard bufferLength > 0 else {
            throw USBRequestError.invalidParameters
        }

        // USB/IP descriptors preserve each service interval's packet size.
        // Do not divide the total length evenly: high-speed audio may alternate
        // packet sizes, and the IOKit frame list needs the exact per-packet size.
        let totalPacketBytes = packetLengths.reduce(UInt64(0)) { $0 + UInt64($1) }
        guard packetLengths.allSatisfy({ $0 > 0 && $0 <= UInt32(UInt16.max) }),
              totalPacketBytes == UInt64(bufferLength) else {
            throw USBRequestError.invalidParameters
        }

        // The authorized root export path captures the device through
        // IOUSBHostInterface. Use IOUSBHostPipe's synchronous isochronous API:
        // the generic sendIORequestWithData path only handles bulk/interrupt,
        // and the legacy IOUSBLib async calls cannot safely return before their
        // completion callback has populated the frame list.
        if geteuid() == 0 {
            guard let pipe = capturedHostPipe(for: endpoint) else {
                throw USBRequestError.invalidParameters
            }
            let mutableData: NSMutableData
            if let data {
                guard data.count == Int(bufferLength) else { throw USBRequestError.invalidParameters }
                mutableData = NSMutableData(data: data)
            } else {
                guard endpoint & 0x80 != 0 else { throw USBRequestError.invalidParameters }
                mutableData = NSMutableData(length: Int(bufferLength))!
            }
            var actualLengths = [UInt32](repeating: 0, count: Int(numberOfPackets))
            var packetStatuses = [Int32](repeating: Int32(kIOReturnInvalid), count: Int(numberOfPackets))
            let iokitResult = packetLengths.withUnsafeBufferPointer { lengths in
                actualLengths.withUnsafeMutableBufferPointer { actual in
                    packetStatuses.withUnsafeMutableBufferPointer { statuses in
                        usbipHostPipeIsoTransfer(pipe, mutableData.mutableBytes.assumingMemoryBound(to: UInt8.self),
                                                 lengths.baseAddress!, numberOfPackets, bufferLength,
                                                 UInt64(startFrame), actual.baseAddress!, statuses.baseAddress!)
                    }
                }
            }
            let actualLength = actualLengths.reduce(UInt32(0), +)
            let errorCount = UInt32(packetStatuses.filter { $0 != kIOReturnSuccess }.count)
            let status = USBErrorMapping.mapIOKitError(IOReturn(iokitResult))
            let output = endpoint & 0x80 == 0 ? nil : Data(bytes: mutableData.bytes, count: Int(actualLength))
            USBIPDeviceDiagnostic.write("ISOCH_COMPLETE device=\(device.busID)-\(device.deviceID) endpoint=0x\(String(endpoint, radix: 16)) packets=\(numberOfPackets) bytes=\(actualLength) errors=\(errorCount) iokit=\(iokitResult)")
            return USBTransferResult(status: USBStatus(rawValue: status) ?? .requestFailed,
                                     actualLength: actualLength, errorCount: errorCount, data: output,
                                     completionTime: Date().timeIntervalSince1970, startFrame: startFrame)
        }

        // Check if this is an IN or OUT transfer based on endpoint direction
        let isInTransfer = (endpoint & 0x80) != 0
        guard let pipeRef = pipeReference(for: endpoint) else {
            logger.error("No pipe for endpoint 0x\(String(endpoint, radix: 16))")
            throw USBRequestError.invalidParameters
        }

        logger.debug("Isochronous transfer: endpoint=0x\(String(endpoint, radix: 16)), direction=\(isInTransfer ? "IN" : "OUT"), bufferLength=\(bufferLength), startFrame=\(startFrame), packets=\(numberOfPackets)")

        // Get interface reference (using endpoint 0 for now, will be enhanced with proper endpoint discovery)
        guard let interface = interfaceRefs[0] else {
            logger.error("No interface reference available for isochronous transfer")
            throw USBRequestError.deviceNotAvailable
        }

        let startTime = Date().timeIntervalSince1970
        var actualLength: UInt32 = 0
        var transferData: Data?
        var errorCount: UInt32 = 0
        let result: IOReturn
        var actualStartFrame = UInt64(startFrame)

        if isInTransfer {
            // IN transfer (device to host) - ReadIsochPipeAsync for frame-based reading
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: Int(bufferLength))
            defer { buffer.deallocate() }

            // Allocate frame list for isochronous transfer tracking
            let frameList = UnsafeMutablePointer<IOUSBIsocFrame>.allocate(capacity: Int(numberOfPackets))
            defer { frameList.deallocate() }

            // Initialize frame list with packet sizes
            for i in 0..<Int(numberOfPackets) {
                frameList[i].frStatus = kIOReturnInvalid  // Initialize status
                frameList[i].frReqCount = UInt16(packetLengths[i])
                frameList[i].frActCount = 0
            }

            // If startFrame is 0, get current frame and schedule for near future
            if actualStartFrame == 0 {
                var currentFrame: UInt64 = 0
                let frameResult = interface.vtable.GetBusFrameNumber(interface, &currentFrame, nil)
                if frameResult == kIOReturnSuccess {
                    actualStartFrame = currentFrame + 10  // Schedule 10 frames in future
                } else {
                    actualStartFrame = 100  // Fallback value
                }
            }

            // Perform isochronous read
            result = interface.vtable.ReadIsochPipeAsync(
                interface,
                pipeRef,
                buffer,
                actualStartFrame,
                numberOfPackets,
                frameList,
                nil,  // No async callback for synchronous operation
                nil   // No refCon
            )

            if result == kIOReturnSuccess {
                // Calculate total transferred data and error count
                actualLength = 0
                errorCount = 0
                for i in 0..<Int(numberOfPackets) {
                    actualLength += UInt32(frameList[i].frActCount)
                    if frameList[i].frStatus != kIOReturnSuccess {
                        errorCount += 1
                    }
                }

                if actualLength > 0 {
                    transferData = Data(bytes: buffer, count: Int(actualLength))
                }

                logger.debug("Isochronous IN transfer completed: \(actualLength) bytes read, \(errorCount) packet errors")
            } else {
                logger.warning("Isochronous IN transfer failed with result: \(result)")
            }
        } else {
            // OUT transfer (host to device) - WriteIsochPipeAsync for frame-based writing
            if let data = data {
                guard data.count <= Int(bufferLength) else {
                    throw USBRequestError.bufferSizeMismatch(expected: bufferLength, actual: UInt32(data.count))
                }

                // Allocate frame list for isochronous transfer tracking
                let frameList = UnsafeMutablePointer<IOUSBIsocFrame>.allocate(capacity: Int(numberOfPackets))
                defer { frameList.deallocate() }

                // Initialize frame list with packet sizes
                for i in 0..<Int(numberOfPackets) {
                    frameList[i].frStatus = kIOReturnInvalid
                    frameList[i].frReqCount = UInt16(packetLengths[i])
                    frameList[i].frActCount = 0
                }

                // If startFrame is 0, get current frame and schedule for near future
                if actualStartFrame == 0 {
                    var currentFrame: UInt64 = 0
                    let frameResult = interface.vtable.GetBusFrameNumber(interface, &currentFrame, nil)
                    if frameResult == kIOReturnSuccess {
                        actualStartFrame = currentFrame + 10  // Schedule 10 frames in future
                    } else {
                        actualStartFrame = 100  // Fallback value
                    }
                }

                actualLength = UInt32(data.count)
                result = data.withUnsafeBytes { bytes in
                    let buffer = UnsafeMutableRawPointer(mutating: bytes.baseAddress!)
                    return interface.vtable.WriteIsochPipeAsync(
                        interface,
                        pipeRef,
                        buffer,
                        actualStartFrame,
                        numberOfPackets,
                        frameList,
                        nil,  // No async callback for synchronous operation
                        nil   // No refCon
                    )
                }

                if result == kIOReturnSuccess {
                    // Calculate error count from frame results
                    errorCount = 0
                    for i in 0..<Int(numberOfPackets) where frameList[i].frStatus != kIOReturnSuccess {
                        errorCount += 1
                    }
                    logger.debug("Isochronous OUT transfer completed: \(actualLength) bytes written, \(errorCount) packet errors")
                } else {
                    logger.warning("Isochronous OUT transfer failed with result: \(result)")
                }
            } else {
                logger.error("No data provided for isochronous OUT transfer")
                result = kIOReturnBadArgument
            }
        }

        let completionTime = Date().timeIntervalSince1970
        logger.debug("Isochronous transfer took \((completionTime - startTime) * 1000)ms")

        // Map result and return
        let status = USBErrorMapping.mapIOKitError(result)
        if result != kIOReturnSuccess {
            logTransferFailure(operation: "IsochronousPipeTransfer", endpoint: endpoint,
                               direction: (endpoint & 0x80) != 0 ? "IN" : "OUT",
                               requestedBytes: bufferLength, result: result,
                               details: ["transferType": "isochronous", "pipe": pipeRef,
                                         "startFrame": actualStartFrame, "packetCount": numberOfPackets])
        }

        return USBTransferResult(
            status: USBStatus(rawValue: status) ?? .requestFailed,
            actualLength: actualLength,
            errorCount: errorCount,
            data: transferData,
            completionTime: completionTime,
            startFrame: UInt32(actualStartFrame)
        )
    }

    // MARK: - Transfer Cancellation

    /// Cancel all pending transfers on all pipes
    /// This attempts to abort any ongoing USB transfers on the interface
    public func cancelAllTransfers() throws {
        logger.debug("Cancelling all pending transfers on interface \(interfaceNumber)")

        guard isOpen else {
            logger.warning("Cannot cancel transfers - interface not open")
            return
        }

        // Cancel transfers on all active interface references
        for (endpoint, interface) in interfaceRefs {
            do {
                try cancelTransfersOnInterface(interface, endpoint: endpoint)
            } catch {
                logger.warning("Failed to cancel transfers on endpoint \(endpoint): \(error)")
                // Continue attempting to cancel other endpoints
            }
        }

        logger.info("Transfer cancellation completed for interface \(interfaceNumber)")
    }

    /// Cancel transfers on a specific endpoint
    /// - Parameter endpoint: The endpoint address to cancel transfers on
    public func cancelTransfers(endpoint: UInt8) throws {
        logger.debug("Cancelling transfers on endpoint 0x\(String(endpoint, radix: 16))")

        guard isOpen else {
            logger.warning("Cannot cancel transfers - interface not open")
            return
        }

        // The root capture path owns IOUSBHostPipe objects, not IOUSBLib
        // USBInterfaceInterface handles. AbortPipe below belongs to the latter
        // API and cannot cancel sendIORequestWithData on a captured host pipe.
        // Use IOUSBHostPipe.abortWithOption for the active endpoint instead.
        if geteuid() == 0 {
            guard let pipe = capturedHostPipe(for: endpoint) else {
                logger.warning("No captured IOUSBHostPipe for endpoint 0x\(String(endpoint, radix: 16)); nothing to abort")
                return
            }
            let result = usbipHostPipeAbort(pipe)
            USBIPDeviceDiagnostic.write("HOST_PIPE_ABORT endpoint=0x\(String(endpoint, radix: 16)) result=\(result)")
            if result != kIOReturnSuccess {
                logger.warning("IOUSBHostPipe abort failed for endpoint 0x\(String(endpoint, radix: 16)): \(result)")
            } else {
                logger.info("Aborted captured IOUSBHostPipe for endpoint 0x\(String(endpoint, radix: 16))")
            }
            return
        }

        // Find the interface reference for this endpoint
        // For now, use endpoint 0 as the default interface reference
        // In production, this would map to proper interface/endpoint relationships
        let interfaceKey: UInt8 = 0

        guard let interface = interfaceRefs[interfaceKey] else {
            logger.warning("No interface reference available for endpoint 0x\(String(endpoint, radix: 16))")
            return
        }

        try cancelTransfersOnInterface(interface, endpoint: endpoint)
        logger.info("Transfer cancellation completed for endpoint 0x\(String(endpoint, radix: 16))")
    }

    /// Internal method to cancel transfers on a specific interface reference
    private func cancelTransfersOnInterface(_ interface: USBInterfaceHandle, endpoint: UInt8) throws {
        // IOKit addresses a pipe by a 1-based index into the interface, not by endpoint
        // number. Masking the direction bit off the address produced the endpoint number
        // and passed that, so AbortPipe either aborted an unrelated pipe or failed —
        // which is why a cancelled transfer kept running and later delivered data for a
        // request the client had already given up on. The same mistake was fixed for the
        // transfer path when pipe discovery was introduced; this call was missed.
        guard let pipeRef = pipeReference(for: endpoint) else {
            logger.warning("No pipe discovered for endpoint 0x\(String(endpoint, radix: 16)); nothing to abort")
            return
        }

        // Abort transfers on the specific pipe
        let result = interface.vtable.AbortPipe(interface, pipeRef)

        if result != kIOReturnSuccess {
            logger.warning("AbortPipe failed for endpoint 0x\(String(endpoint, radix: 16)): \(result)")
            // Don't throw error as this might be expected if no transfers are pending
        } else {
            logger.debug("Successfully aborted transfers on pipe \(pipeRef)")
        }

        // Clear any stall condition that might have been caused by the abort
        let clearResult = interface.vtable.ClearPipeStall(interface, pipeRef)
        if clearResult != kIOReturnSuccess {
            logger.warning("ClearPipeStall failed for endpoint 0x\(String(endpoint, radix: 16)): \(clearResult)")
        }
    }

    // MARK: - Helper Methods

    private func executeIOKitOperation<T>(operation: String, block: () throws -> T) throws -> T {
        do {
            logger.debug("Executing IOKit operation: \(operation)")
            return try block()
        } catch let error as IOKitError {
            logger.error("IOKit operation '\(operation)' failed: \(error)")
            throw error
        } catch {
            logger.error("IOKit operation '\(operation)' failed with unexpected error: \(error)")
            throw USBRequestError.requestFailed
        }
    }

    private var diagnosticDeviceContext: [String: Any] {
        [
            "busID": "\(device.busID)-\(device.deviceID)",
            "vendorID": String(format: "%04x", device.vendorID),
            "productID": String(format: "%04x", device.productID),
            "interface": interfaceNumber
        ]
    }

    private func logTransferFailure(
        operation: String,
        endpoint: UInt8,
        direction: String,
        requestedBytes: UInt32,
        result: IOReturn,
        details: [String: Any] = [:]
    ) {
        let cause: String
        switch result {
        case kIOReturnExclusiveAccess: cause = "exclusive-access"
        case kIOReturnBusy: cause = "busy"
        default: cause = "other"
        }
        var context = diagnosticDeviceContext
        context.merge(details) { _, new in new }
        context["operation"] = operation
        context["endpoint"] = String(format: "0x%02x", endpoint)
        context["direction"] = direction
        context["requestedBytes"] = requestedBytes
        context["iokitResult"] = Int32(result)
        context["iokitResultHex"] = String(format: "0x%08x", UInt32(bitPattern: result))
        context["iokitCause"] = cause
        context["usbipStatus"] = USBErrorMapping.mapIOKitError(result)
        logger.error("USBIP_IOKIT_TRANSFER_FAILURE", context: context)
    }
}

// MARK: - IOKit Error Handling

/// IOKit-specific errors for USB interface operations
public enum IOKitError: Error {
    case serviceNotFound(String)
    case pluginCreationFailed(String, IOReturn)
    case interfaceCreationFailed(String, IOReturn)
    case operationFailed(String, IOReturn)
    case invalidReference(String)
}

extension IOKitError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .serviceNotFound(let device):
            return "IOKit service not found for device: \(device)"
        case .pluginCreationFailed(let operation, let result):
            return "IOKit plugin creation failed for \(operation): \(result)"
        case .interfaceCreationFailed(let interface, let result):
            return "IOKit interface creation failed for \(interface): \(result)"
        case .operationFailed(let operation, let result):
            return "IOKit operation failed: \(operation) (result: \(result))"
        case .invalidReference(let reference):
            return "Invalid IOKit reference: \(reference)"
        }
    }
}
