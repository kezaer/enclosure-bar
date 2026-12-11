import Foundation
import Darwin

/// Short, read-only status queries. Callers supply fixed executable paths and arguments.
/// Don't wait for EOF: the command can exit while a helper still holds its stdout open.
enum StatusCommand {
    static func output(_ path: String, _ arguments: [String], timeout: Duration = .milliseconds(650)) async -> Data? {
        guard !Task.isCancelled else { return nil }
        let deadline = ContinuousClock.now + timeout
        let pipe = Pipe()
        let reader = pipe.fileHandleForReading.fileDescriptor
        let writer = pipe.fileHandleForWriting
        guard fcntl(reader, F_SETFL, O_NONBLOCK) != -1,
              let pid = spawn(path, arguments, stdout: writer.fileDescriptor) else { return nil }
        try? writer.close()
        defer { try? pipe.fileHandleForReading.close() }

        // Only this task waits or signals, and only until waitpid reaps our own child.
        var reaped = false
        defer {
            if !reaped {
                kill(pid, SIGKILL)
                DispatchQueue.global(qos: .utility).async {
                    while waitpid(pid, nil, 0) == -1 && errno == EINTR {}
                }
            }
        }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            var status: Int32 = 0
            let result = waitpid(pid, &status, WNOHANG)
            if result == -1 && errno == EINTR { continue }
            reaped = result != 0
            guard result >= 0, status == 0 else { return nil }
            while true {
                let count = buffer.withUnsafeMutableBytes { Darwin.read(reader, $0.baseAddress, $0.count) }
                if count == -1 && errno == EINTR { continue }
                if count == 0 || (count == -1 && errno == EAGAIN) { break }
                guard count > 0, output.count + count <= 64 * 1024 else { return nil }
                output.append(contentsOf: buffer.prefix(count))
            }
            if reaped { return Task.isCancelled ? nil : output }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    private static func spawn(_ path: String, _ arguments: [String], stdout: Int32) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }
        guard stdout > STDERR_FILENO,
              posix_spawn_file_actions_adddup2(&actions, stdout, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else { return nil }

        var args = ([path] + arguments).map { strdup($0) } + [nil]
        // Never forward arbitrary environment variables from the app to a third party.
        var env = [strdup("HOME=" + NSHomeDirectory()), strdup("PATH=/usr/bin:/bin:/usr/sbin:/sbin"), nil]
        defer { args.forEach { free($0) }; env.forEach { free($0) } }
        guard args.dropLast().allSatisfy({ $0 != nil }), env.dropLast().allSatisfy({ $0 != nil }) else { return nil }
        var pid: pid_t = 0
        guard posix_spawn(&pid, path, &actions, &attributes, &args, &env) == 0 else { return nil }
        return pid
    }
}
