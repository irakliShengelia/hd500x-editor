import Darwin
import Foundation

/// Where the editor app listens for AI agents. A Unix socket in a folder only this user can open,
/// so nothing else on the network (or in a web browser) can reach it.
public enum AgentEndpoint {
    public static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HD500X Editor", isDirectory: true)
    }

    public static var socketPath: String { directory.appendingPathComponent("agent.sock").path }

    /// The app's bundle identifier, for starting it when an agent connects.
    public static let appBundleID = "local.hd500x-editor"
}

public enum LocalSocketError: Error, Equatable, CustomStringConvertible {
    case pathTooLong(String)
    case alreadyInUse(String)
    case system(String, Int32)

    public var description: String {
        switch self {
        case .pathTooLong(let path): return "the socket path is too long: \(path)"
        case .alreadyInUse(let path): return "another copy of the editor is already listening at \(path)"
        case let .system(call, code): return "\(call) failed: \(String(cString: strerror(code)))"
        }
    }
}

public enum LocalSocket {
    /// Connects to a listening socket. Throws if nothing is listening there.
    public static func connect(to path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LocalSocketError.system("socket", errno) }
        noSigPipe(fd)
        do {
            try withAddress(path) { address, length in
                guard Darwin.connect(fd, address, length) == 0 else { throw LocalSocketError.system("connect", errno) }
            }
        } catch {
            close(fd)
            throw error
        }
        return fd
    }

    /// Writes all of `data`. Returns false if the other end has gone.
    @discardableResult
    public static func write(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard var pointer = raw.baseAddress else { return true }
            var remaining = raw.count
            while remaining > 0 {
                let n = Darwin.write(fd, pointer, remaining)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                pointer += n
                remaining -= n
            }
            return true
        }
    }

    static func noSigPipe(_ fd: Int32) {
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw LocalSocketError.pathTooLong(path) }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return try withUnsafePointer(to: &address) {
            try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }
}

/// Reads newline-separated messages from a socket, keeping partial lines between reads.
public struct LineReader {
    let fd: Int32
    private var buffer = Data()

    public init(fd: Int32) { self.fd = fd }

    /// The next line without its newline, or nil once the other end closes.
    public mutating func next() -> String? {
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer = Data(buffer[(newline + 1)...])
                return String(decoding: line, as: UTF8.self)
            }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = read(fd, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return nil }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }
}

/// Serves newline-separated messages on a Unix socket: each client gets a thread, and its lines
/// are handled one at a time, in order.
public final class LocalSocketServer: @unchecked Sendable {
    public typealias Handler = @Sendable (String) async -> String?

    public let path: String
    private let handler: Handler
    private let lock = NSLock()
    private var listener: Int32 = -1
    private var clients: Set<Int32> = []
    /// Called (on a background thread) whenever a client connects or disconnects.
    public var onClientCountChange: (@Sendable (Int) -> Void)?

    public init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    public var clientCount: Int { lock.withLock { clients.count } }

    public func start() throws {
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        if FileManager.default.fileExists(atPath: path) {
            if let fd = try? LocalSocket.connect(to: path) {
                close(fd)
                throw LocalSocketError.alreadyInUse(path)
            }
            unlink(path) // left behind by a copy of the app that didn't quit cleanly
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LocalSocketError.system("socket", errno) }
        do {
            try LocalSocket.withAddress(path) { address, length in
                guard bind(fd, address, length) == 0 else { throw LocalSocketError.system("bind", errno) }
            }
            chmod(path, 0o600)
            guard listen(fd, 8) == 0 else { throw LocalSocketError.system("listen", errno) }
        } catch {
            close(fd)
            throw error
        }
        lock.withLock { listener = fd }
        let thread = Thread { [weak self] in self?.acceptLoop(fd) }
        thread.name = "hd500x.agent.accept"
        thread.start()
    }

    public func stop() {
        let (fd, open) = lock.withLock { () -> (Int32, Set<Int32>) in
            defer { listener = -1 }
            return (listener, clients)
        }
        guard fd >= 0 else { return }
        unlink(path)
        Darwin.shutdown(fd, SHUT_RDWR)
        close(fd)
        for client in open { Darwin.shutdown(client, SHUT_RDWR) }
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                if errno == EINTR || errno == ECONNABORTED { continue }
                return // the listener was closed by stop()
            }
            LocalSocket.noSigPipe(client)
            let count = lock.withLock { () -> Int in clients.insert(client); return clients.count }
            onClientCountChange?(count)
            let thread = Thread { [weak self] in self?.serve(client) }
            thread.name = "hd500x.agent.client"
            thread.start()
        }
    }

    private func serve(_ fd: Int32) {
        var reader = LineReader(fd: fd)
        while let line = reader.next() {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            guard let reply = Self.wait(for: handler, line) else { continue }
            guard LocalSocket.write(fd, Data((reply + "\n").utf8)) else { break }
        }
        let count = lock.withLock { () -> Int in clients.remove(fd); return clients.count }
        close(fd)
        onClientCountChange?(count)
    }

    /// Runs the async handler and waits for it on this (dedicated, non-pool) thread.
    private static func wait(for handler: @escaping Handler, _ line: String) -> String? {
        final class Box: @unchecked Sendable { var value: String? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            box.value = await handler(line)
            done.signal()
        }
        done.wait()
        return box.value
    }
}
