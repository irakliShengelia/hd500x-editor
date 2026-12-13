import Foundation
import IOKit
import IOUSBHost

/// POD models that speak this protocol.
public enum PODModel: Int, CaseIterable, Sendable, CustomStringConvertible {
    case hd500x = 0x4159
    case hd500 = 0x414D

    public var description: String {
        switch self {
        case .hd500x: return "POD HD500X"
        case .hd500: return "POD HD500"
        }
    }
}

public enum TransportError: Error, CustomStringConvertible {
    case noDevice
    case interfaceNotFound
    case exclusiveAccess(String)
    case usb(String, code: Int32)
    case timeout(String)
    case closed

    public var description: String {
        switch self {
        case .noDevice:
            return "No POD HD500X/HD500 found on USB. Connect it with a USB cable and switch it on."
        case .interfaceNotFound:
            return "The POD's control interface (USB interface 1) did not appear after configuring the device."
        case .exclusiveAccess(let what):
            return "\(what): the POD is in use by another program or driver. Quit POD HD500X Edit "
                + "(and any other editor), then try again. If the Line 6 kernel driver is enabled, it "
                + "owns the USB interface; `hd500x-probe list` shows which driver is attached."
        case .usb(let what, let code):
            return "\(what) failed: IOReturn 0x\(String(UInt32(bitPattern: code), radix: 16))"
        case .timeout(let what):
            return "No reply from the POD (\(what))."
        case .closed:
            return "The connection to the POD is closed."
        }
    }
}

/// What `scan()` reports about a connected POD.
public struct DeviceSummary: Sendable {
    public struct Interface: Sendable {
        public let number: Int
        public let interfaceClass: Int
        /// Kernel drivers attached to this interface (e.g. a Line 6 kext). Empty means it's free.
        public let drivers: [String]
    }

    public let model: PODModel
    public let productName: String?
    public let serialNumber: String?
    public let locationID: UInt32?
    /// Interfaces exist only once the device is configured.
    public let interfaces: [Interface]
    /// Kernel drivers attached to the device itself.
    public let deviceDrivers: [String]
}

/// USB transport for the editor protocol: interface 1, bulk OUT 0x01 / IN 0x81.
///
/// No Line 6 kernel driver is needed. On macOS nothing configures this vendor-specific device, so on
/// first use it is configured here and interface 1 is opened from user space through IOUSBHost.
public final class USBTransport: @unchecked Sendable {
    public static let vendorID = 0x0E41
    public static let controlInterface = 1
    public static let outEndpoint = 0x01
    public static let inEndpoint = 0x81

    public let model: PODModel
    /// Packet size announced by the IN endpoint (64 on the HD500; the HD500X may announce more).
    public let inPacketSize: Int
    /// Prints every message in hex to stderr. Defaults to on when `HD500X_TRACE` is set.
    public var trace = ProcessInfo.processInfo.environment["HD500X_TRACE"] != nil

    private let interface: IOUSBHostInterface
    private let outPipe: IOUSBHostPipe
    private let inPipe: IOUSBHostPipe

    // Threading: the IOUSBHost connection serves one call at a time, so nothing here ever blocks
    // inside IOUSBHost. Reads and writes are enqueued; completions run on `ioQueue`.
    private static let ioQueueKey = DispatchSpecificKey<Void>()
    private static let pendingReads = 4
    private let ioQueue: DispatchQueue = {
        let queue = DispatchQueue(label: "hd500x.usb.io")
        queue.setSpecific(key: USBTransport.ioQueueKey, value: ())
        return queue
    }()
    private let lock = NSLock()           // guards waiters, closed, unsolicitedHandler
    private let sendLock = NSLock()       // one outgoing message at a time; guards outBuffers
    private let requestLock = NSLock()    // one request/reply exchange at a time
    private var waiters: [Waiter] = []
    private var closed = false
    private var unsolicitedHandler: ((Message) -> Void)?
    private let eventQueue = DispatchQueue(label: "hd500x.transport.events")
    private var outBuffers: [Int: NSMutableData] = [:]
    // Only touched on ioQueue:
    private var reassembler = Reassembler()
    private var lastData = Date()
    private var consecutiveReadErrors = 0

    // MARK: Discovery

    /// Lists connected PODs and which kernel drivers, if any, own them. Opens nothing.
    public static func scan() -> [DeviceSummary] {
        var result: [DeviceSummary] = []
        for model in PODModel.allCases {
            for service in deviceServices(productID: model.rawValue) {
                defer { IOObjectRelease(service) }
                let interfaces = childServices(of: service, conformingTo: "IOUSBHostInterface").map { itf in
                    defer { IOObjectRelease(itf) }
                    return DeviceSummary.Interface(
                        number: (property(itf, "bInterfaceNumber") as NSNumber?)?.intValue ?? -1,
                        interfaceClass: (property(itf, "bInterfaceClass") as NSNumber?)?.intValue ?? -1,
                        drivers: driverNames(of: itf)
                    )
                }.sorted { $0.number < $1.number }
                let deviceDrivers = childServices(of: service, conformingTo: nil)
                    .compactMap { child -> String? in
                        defer { IOObjectRelease(child) }
                        return IOObjectConformsTo(child, "IOUSBHostInterface") != 0 ? nil : className(child)
                    }
                result.append(DeviceSummary(
                    model: model,
                    productName: property(service, "USB Product Name"),
                    serialNumber: property(service, "USB Serial Number"),
                    locationID: (property(service, "locationID") as NSNumber?)?.uint32Value,
                    interfaces: interfaces,
                    deviceDrivers: deviceDrivers
                ))
            }
        }
        return result
    }

    // MARK: Lifecycle

    /// Opens the first connected POD HD500X (or HD500).
    public init() throws {
        guard let (deviceService, model) = Self.firstDevice() else { throw TransportError.noDevice }
        defer { IOObjectRelease(deviceService) }
        self.model = model

        var interfaceService = Self.interfaceService(of: deviceService, number: Self.controlInterface)
        if interfaceService == nil {
            // Normal on macOS: the device arrives unconfigured, so interface 1 doesn't exist yet.
            try Self.configure(deviceService)
            let deadline = Date().addingTimeInterval(3)
            while interfaceService == nil, Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
                interfaceService = Self.interfaceService(of: deviceService, number: Self.controlInterface)
            }
        }
        guard let interfaceService else { throw TransportError.interfaceNotFound }
        defer { IOObjectRelease(interfaceService) }

        do {
            interface = try IOUSBHostInterface(__ioService: interfaceService, options: [], queue: ioQueue, interestHandler: nil)
        } catch {
            throw Self.mapError(error, "Opening USB interface 1")
        }
        let readBuffers: [NSMutableData]
        do {
            outPipe = try interface.copyPipe(withAddress: Self.outEndpoint)
            inPipe = try interface.copyPipe(withAddress: Self.inEndpoint)
            let announced = Int(UInt16(littleEndian: inPipe.descriptors.pointee.descriptor.wMaxPacketSize) & 0x7FF)
            inPacketSize = max(64, announced)
            // One USB packet per read, so each completion holds exactly one framed packet.
            readBuffers = try (0..<Self.pendingReads).map { _ in try interface.ioData(withCapacity: inPacketSize) }
        } catch {
            interface.destroy()
            throw Self.mapError(error, "Opening bulk endpoints 0x01/0x81")
        }
        readBuffers.forEach(enqueueRead)
    }

    deinit { close() }

    /// Cancels pending transfers, fails pending requests and releases the interface. Safe to call twice.
    public func close() {
        lock.lock()
        if closed { lock.unlock(); return }
        closed = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        pending.forEach { $0.fulfil(nil) }

        // A synchronous abort waits for completions that run on ioQueue, so it can't be used from there.
        let onIOQueue = DispatchQueue.getSpecific(key: Self.ioQueueKey) != nil
        try? inPipe.__abort(with: onIOQueue ? .asynchronous : .synchronous)
        try? outPipe.__abort(with: onIOQueue ? .asynchronous : .synchronous)
        interface.destroy()
    }

    public var isClosed: Bool {
        lock.lock(); defer { lock.unlock() }
        return closed
    }

    // MARK: Messaging

    /// Called (on a private serial queue) for every message that isn't the reply to a request,
    /// e.g. changes made on the pedal's own panel.
    public func setUnsolicitedHandler(_ handler: ((Message) -> Void)?) {
        lock.lock(); unsolicitedHandler = handler; lock.unlock()
    }

    /// Sends one message, split into 60-byte packets. Must not be called on the transport's IO queue.
    public func send(_ message: Message) throws {
        if isClosed { throw TransportError.closed }
        sendLock.lock(); defer { sendLock.unlock() }
        log("→ \(message)")
        let what = "Sending \(message.command.map { "\($0)" } ?? "message")"
        for packet in Framing.packets(for: message) {
            let buffer: NSMutableData
            do {
                buffer = try outBuffer(size: packet.count)
            } catch {
                throw Self.mapError(error, what)
            }
            packet.withUnsafeBytes { buffer.mutableBytes.copyMemory(from: $0.baseAddress!, byteCount: packet.count) }
            let done = DispatchSemaphore(value: 0)
            let status = StatusBox()
            do {
                try outPipe.enqueueIORequest(with: buffer, completionTimeout: 2) { result, _ in
                    status.value = result
                    done.signal()
                }
            } catch {
                throw Self.mapError(error, what)
            }
            if done.wait(timeout: .now() + 3) == .timedOut {
                throw TransportError.timeout(what)
            }
            guard status.value == kIOReturnSuccess else { throw TransportError.usb(what, code: status.value) }
        }
    }

    /// IO buffers have a fixed length, so keep one per packet size. Call with `sendLock` held.
    private func outBuffer(size: Int) throws -> NSMutableData {
        if let buffer = outBuffers[size] { return buffer }
        let buffer = try interface.ioData(withCapacity: size)
        outBuffers[size] = buffer
        return buffer
    }

    private final class StatusBox: @unchecked Sendable {
        var value: IOReturn = kIOReturnSuccess
    }

    /// Sends `message` and waits for the first incoming message that `matches`.
    public func request(_ message: Message, timeout: TimeInterval = 2.5,
                        until matches: @escaping (Message) -> Bool) throws -> Message {
        requestLock.lock(); defer { requestLock.unlock() }
        let waiter = Waiter(matches)
        lock.lock()
        if closed { lock.unlock(); throw TransportError.closed }
        waiters.append(waiter)
        lock.unlock()

        do {
            try send(message)
        } catch {
            remove(waiter)
            throw error
        }
        if waiter.semaphore.wait(timeout: .now() + timeout) == .timedOut {
            remove(waiter)
            throw TransportError.timeout("\(message.command.map { "\($0)" } ?? "request") after \(timeout) s")
        }
        guard let reply = waiter.result else { throw TransportError.closed }
        return reply
    }

    // MARK: Reader

    /// Keeps `buffer` queued on the IN pipe. The pedal only talks after a request, so reads may wait
    /// indefinitely; being queued (not a blocking call) they don't hold up anything else.
    private func enqueueRead(_ buffer: NSMutableData) {
        guard !isClosed else { return }
        do {
            try inPipe.enqueueIORequest(with: buffer, completionTimeout: 0) { [weak self] status, transferred in
                self?.readCompleted(buffer, status: status, transferred: transferred)
            }
        } catch {
            log("cannot queue a read: \(Self.mapError(error, "Reading"))")
            closeLater()
        }
    }

    /// Runs on ioQueue, in the order the reads were queued.
    private func readCompleted(_ buffer: NSMutableData, status: IOReturn, transferred: Int) {
        if isClosed || status == kIOReturnAborted { return }
        guard status == kIOReturnSuccess else {
            consecutiveReadErrors += 1
            log("read error: IOReturn 0x\(String(UInt32(bitPattern: status), radix: 16))")
            if consecutiveReadErrors >= 5 {
                closeLater() // most likely unplugged or switched off
            } else {
                ioQueue.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.enqueueRead(buffer) }
            }
            return
        }
        consecutiveReadErrors = 0
        if transferred > 0 {
            // A half-received message followed by a long silence will never complete.
            if reassembler.isMidMessage, Date().timeIntervalSince(lastData) > 0.4 { reassembler.reset() }
            lastData = Date()
            let bytes = [UInt8](UnsafeRawBufferPointer(start: buffer.bytes, count: transferred))
            for message in reassembler.feed(bytes) { deliver(message) }
        }
        enqueueRead(buffer)
    }

    private func closeLater() {
        DispatchQueue.global().async { [weak self] in self?.close() }
    }

    private func deliver(_ message: Message) {
        log("← \(message)")
        lock.lock()
        // Only replies (client byte 1) can answer a request. Pushed messages (client 0) never do, so a
        // preset the pedal pushes after a front-panel change can't be mistaken for a requested one.
        if message.isReply, let index = waiters.firstIndex(where: { $0.matches(message) }) {
            let waiter = waiters.remove(at: index)
            lock.unlock()
            waiter.fulfil(message)
            return
        }
        let handler = unsolicitedHandler
        lock.unlock()
        // A preset we asked for that nobody waits for any more (its request timed out, or a retry was
        // answered by the first try) isn't the sound playing now: don't report it as one.
        if message.isReply, message.command == .presetLoad {
            log("dropped a late preset reply")
            return
        }
        if let handler { eventQueue.async { handler(message) } }
    }

    private func remove(_ waiter: Waiter) {
        lock.lock()
        waiters.removeAll { $0 === waiter }
        lock.unlock()
    }

    private func log(_ text: @autoclosure () -> String) {
        guard trace else { return }
        FileHandle.standardError.write(Data("[usb] \(text())\n".utf8))
    }

    private final class Waiter {
        let matches: (Message) -> Bool
        let semaphore = DispatchSemaphore(value: 0)
        private(set) var result: Message?

        init(_ matches: @escaping (Message) -> Bool) { self.matches = matches }

        func fulfil(_ message: Message?) {
            result = message
            semaphore.signal()
        }
    }

    // MARK: IOKit helpers

    private static func firstDevice() -> (io_service_t, PODModel)? {
        for model in PODModel.allCases {
            var services = deviceServices(productID: model.rawValue)
            if !services.isEmpty {
                let first = services.removeFirst()
                services.forEach { IOObjectRelease($0) }
                return (first, model)
            }
        }
        return nil
    }

    private static func deviceServices(productID: Int) -> [io_service_t] {
        guard let matching = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? else { return [] }
        matching["idVendor"] = vendorID
        matching["idProduct"] = productID
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        return drain(iterator)
    }

    private static func interfaceService(of device: io_service_t, number: Int) -> io_service_t? {
        var found: io_service_t?
        for itf in childServices(of: device, conformingTo: "IOUSBHostInterface") {
            if found == nil, (property(itf, "bInterfaceNumber") as NSNumber?)?.intValue == number {
                found = itf
            } else {
                IOObjectRelease(itf)
            }
        }
        return found
    }

    private static func configure(_ device: io_service_t) throws {
        let host: IOUSBHostDevice
        do {
            host = try IOUSBHostDevice(__ioService: device, options: [], queue: nil, interestHandler: nil)
        } catch {
            throw mapError(error, "Opening the USB device")
        }
        defer { host.destroy() }
        guard host.configurationDescriptor == nil else { return }
        let value = (try? host.configurationDescriptor(with: 0).pointee.bConfigurationValue).map(Int.init) ?? 1
        do {
            try host.__configure(withValue: value, matchInterfaces: true)
        } catch {
            throw mapError(error, "Selecting USB configuration \(value)")
        }
    }

    private static func childServices(of entry: io_registry_entry_t, conformingTo className: String?) -> [io_service_t] {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(entry, kIOServicePlane, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        return drain(iterator).filter { child in
            guard let className else { return true }
            if IOObjectConformsTo(child, className) != 0 { return true }
            IOObjectRelease(child)
            return false
        }
    }

    private static func driverNames(of entry: io_registry_entry_t) -> [String] {
        childServices(of: entry, conformingTo: nil).map { child in
            defer { IOObjectRelease(child) }
            return className(child)
        }
    }

    private static func drain(_ iterator: io_iterator_t) -> [io_service_t] {
        var services: [io_service_t] = []
        while case let service = IOIteratorNext(iterator), service != 0 { services.append(service) }
        return services
    }

    private static func className(_ object: io_object_t) -> String {
        (IOObjectCopyClass(object)?.takeRetainedValue() as String?) ?? "?"
    }

    private static func property<T>(_ entry: io_registry_entry_t, _ key: String) -> T? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? T
    }

    private static let exclusiveAccess = Int32(bitPattern: 0xE000_02C5)  // kIOReturnExclusiveAccess
    private static let notPermitted = Int32(bitPattern: 0xE000_02E2)     // kIOReturnNotPermitted

    private static func mapError(_ error: Error, _ what: String) -> Error {
        if error is TransportError { return error }
        let code = Int32(truncatingIfNeeded: (error as NSError).code)
        if code == exclusiveAccess || code == notPermitted { return TransportError.exclusiveAccess(what) }
        return TransportError.usb(what, code: code)
    }
}
