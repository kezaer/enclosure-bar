import Foundation
import Darwin

enum ControlFiles {
    static let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Enclosure Bar", isDirectory: true)
    static let socketURL = directory.appendingPathComponent("control.sock")

    static func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFDIR,
              chmod(directory.path, 0o700) == 0 else { throw BarError("Cannot secure the control directory.") }
    }
}

final class JSONLines {
    let fd: Int32
    private var buffer = Data()
    init(_ fd: Int32) { self.fd = fd }

    func next() throws -> Data? {
        let limit = 1024 * 1024
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            if let end = buffer.firstIndex(of: 10) {
                guard buffer.distance(from: buffer.startIndex, to: end) <= limit else { throw BarError("JSON message exceeds 1 MiB.") }
                let line = Data(buffer[..<end])
                buffer.removeSubrange(...end)
                return line
            }
            guard buffer.count <= limit else { throw BarError("JSON message exceeds 1 MiB.") }
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n == 0 {
                guard buffer.isEmpty else { throw BarError("Incomplete JSON message.") }
                return nil
            }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw BarError("Connection closed: \(String(cString: strerror(errno)))") }
            buffer.append(contentsOf: chunk.prefix(n))
        }
    }

    static func send(_ object: JSONObject, to fd: Int32) throws {
        var data = try AgentRPC.encode(object)
        data.append(10)
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw BarError("Connection closed while writing.") }
                offset += n
            }
        }
    }
}

private func unixAddress<T>(_ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
    var addr = sockaddr_un()
    let path = ControlFiles.socketURL.path.utf8CString
    guard path.count <= MemoryLayout.size(ofValue: addr.sun_path) else { throw BarError("The control socket path is too long.") }
    addr.sun_family = sa_family_t(AF_UNIX)
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path.map { UInt8(bitPattern: $0) }) }
    let size = socklen_t(addr.sun_len)
    return withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, size) } }
}

enum ControlSocket {
    static func sameUser(_ fd: Int32, expected: uid_t = geteuid()) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == expected
    }

    static func configure(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on)))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }

    static func connect() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        do {
            guard fd >= 0, try unixAddress({ Darwin.connect(fd, $0, $1) }) == 0, sameUser(fd) else { throw BarError("Cannot connect to Enclosure Bar.") }
            configure(fd)
            return fd
        } catch { if fd >= 0 { close(fd) }; throw error }
    }
}

enum ControlServerError: Error { case alreadyRunning }

final class ControlServer {
    typealias Handler = @MainActor (String, JSONObject, UUID) async throws -> JSONObject
    private let listener: Int32
    // Keep an exclusive lock until process exit, including during crash recovery.
    private let lockFD: Int32

    init() throws {
        try ControlFiles.prepare()
        lockFD = open(ControlFiles.directory.appendingPathComponent("control.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lockFD >= 0 else { throw BarError("Cannot open the control lock.") }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            close(lockFD)
            throw ControlServerError.alreadyRunning
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        do {
            unlink(ControlFiles.socketURL.path)
            guard fd >= 0, try unixAddress({ Darwin.bind(fd, $0, $1) }) == 0,
                  chmod(ControlFiles.socketURL.path, 0o600) == 0, listen(fd, 16) == 0 else {
                throw BarError("Cannot listen on the Enclosure Bar control socket.")
            }
        } catch { close(lockFD); if fd >= 0 { close(fd) }; throw error }
        ControlSocket.configure(fd)
        listener = fd
    }

    func serve(handler: @escaping Handler, disconnect: @escaping @MainActor (UUID) async -> Void) {
        DispatchQueue.global(qos: .utility).async { [self] in
            let capacity = DispatchSemaphore(value: 32)
            while true {
                let fd = accept(listener, nil, nil)
                if fd < 0 && errno == EINTR { continue }
                guard fd >= 0 else { return }
                guard ControlSocket.sameUser(fd), capacity.wait(timeout: .now()) == .success else { close(fd); continue }
                ControlSocket.configure(fd)
                DispatchQueue.global(qos: .userInitiated).async {
                    let owner = UUID()
                    defer {
                        close(fd)
                        capacity.signal()
                        Task { await disconnect(owner) }
                    }
                    let lines = JSONLines(fd)
                    do {
                        while let line = try lines.next() {
                            let response = AgentRPC.respond(line, mcp: false) { name, args in
                                let done = DispatchSemaphore(value: 0)
                                var result: Result<JSONObject, Error>!
                                Task { @MainActor in
                                    do { result = .success(try await handler(name, args, owner)) }
                                    catch { result = .failure(error) }
                                    done.signal()
                                }
                                done.wait()
                                return try result.get()
                            }
                            if let response { try JSONLines.send(response, to: fd) }
                        }
                    } catch { return }
                }
            }
        }
    }
}

final class ControlClient {
    private var connection: JSONLines?
    private var sequence = 0
    deinit { if let connection { close(connection.fd) } }

    func call(_ name: String, _ args: JSONObject) throws -> JSONObject {
        if connection == nil {
            if let fd = try? ControlSocket.connect() { connection = JSONLines(fd) }
            else {
                let launch = Process()
                launch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                launch.arguments = ["-g", "-b", "io.github.kezaer.enclosure-bar"]
                launch.standardOutput = FileHandle.standardError
                try launch.run()
                let deadline = ProcessInfo.processInfo.systemUptime + 10
                repeat {
                    if let fd = try? ControlSocket.connect() { connection = JSONLines(fd); break }
                    if !launch.isRunning && launch.terminationStatus != 0 { break }
                    Thread.sleep(forTimeInterval: 0.1)
                } while ProcessInfo.processInfo.systemUptime < deadline
            }
        }
        guard let lines = connection else { throw BarError("Enclosure Bar is unavailable. Open /Applications/EnclosureBar.app and check Settings → Agents.") }
        sequence += 1
        let response: JSONObject
        do {
            try JSONLines.send(["jsonrpc": "2.0", "id": sequence, "method": name, "params": args], to: lines.fd)
            guard let data = try lines.next(), let reply = try JSONSerialization.jsonObject(with: data) as? JSONObject,
                  reply["id"] as? Int == sequence else { throw BarError("Missing or invalid response from Enclosure Bar.") }
            response = reply
        } catch {
            close(lines.fd)
            connection = nil
            throw error
        }
        if let result = response["result"] as? JSONObject { return result }
        throw BarError((response["error"] as? JSONObject)?["message"] as? String ?? "Enclosure Bar returned an error.")
    }
}
