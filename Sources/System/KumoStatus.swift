import AppKit
import Darwin
import Darwin.crt_externs
import Darwin.libproc

enum KumoStatus {
    private static let bundlePath = "/Applications/Kumo.app"
    private static let executablePath = bundlePath + "/Contents/MacOS/Kumo"

    static func matchesInstallation(bundle: String?, executable: String?) -> Bool {
        bundle == bundlePath && executable == executablePath
    }

    static func read() async -> LivePillIcon? {
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(650)
        guard !Task.isCancelled,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: LivePillItem.kumo.rawValue).only,
              !app.isTerminated,
              matchesInstallation(bundle: app.bundleURL?.path, executable: app.executableURL?.path),
              app.executableURL?.resolvingSymlinksInPath().path == executablePath,
              runningExecutable(app.processIdentifier) == executablePath else { return nil }

        let child = Child()
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil }
            var pipeFDs: [Int32] = [-1, -1]
            guard pipe(&pipeFDs) == 0 else { return nil }
            let (reader, writer) = (pipeFDs[0], pipeFDs[1])
            defer { close(reader) }
            let pid: pid_t? = {
                defer { close(writer) }
                guard writer > STDERR_FILENO, reader > STDERR_FILENO,
                      fcntl(reader, F_SETFD, FD_CLOEXEC) != -1, fcntl(writer, F_SETFD, FD_CLOEXEC) != -1,
                      fcntl(reader, F_SETFL, O_NONBLOCK) != -1,
                      !Task.isCancelled, clock.now < deadline else { return nil }
                return spawn(writer: writer)
            }()
            guard let pid else { return nil }
            child.started(pid)
            defer { child.reapIfNeeded() }

            var output = Data()
            while !Task.isCancelled, clock.now < deadline {
                switch child.poll() {
                case .failed: return nil
                case .exited:
                    guard drain(reader, into: &output), !Task.isCancelled, !app.isTerminated else { return nil }
                    return LivePillIcon.kumo(output)
                case .running:
                    guard drain(reader, into: &output) else { return nil }
                    try? await Task.sleep(for: .milliseconds(25))
                }
            }
            return nil
        } onCancel: { child.cancel() }
    }

    private static func runningExecutable(_ pid: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let size = UInt32(path.count)
        guard proc_pidpath(pid, &path, size) > 0 else { return nil }
        return String(cString: path)
    }

    private static func spawn(writer: Int32) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawn_file_actions_adddup2(&actions, writer, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else { return nil }

        var args = [strdup(executablePath), strdup("status"), strdup("--json"), nil]
        defer { args.forEach { free($0) } }
        guard args.dropLast().allSatisfy({ $0 != nil }) else { return nil }
        var pid: pid_t = 0
        guard posix_spawn(&pid, executablePath, &actions, &attributes, &args, _NSGetEnviron().pointee) == 0 else { return nil }
        return pid
    }

    /// Read the bytes already available. A descendant holding stdout open
    /// cannot keep the caller waiting for EOF, and the output size is capped.
    private static func drain(_ fd: Int32, into output: inout Data) -> Bool {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while output.count <= 64 * 1024 {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count == 0 || (count < 0 && (errno == EAGAIN || errno == EINTR)) { return true }
            guard count > 0 else { return false }
            output.append(contentsOf: buffer.prefix(count))
        }
        return false
    }

    /// Serializes cancellation with waitpid. An unreaped child's PID still
    /// belongs to the command, so cancellation can't signal a recycled PID.
    private final class Child: @unchecked Sendable {
        enum State { case running, exited, failed }
        private let lock = NSLock()
        private var pid: pid_t?
        private var cancelled = false

        func started(_ pid: pid_t) {
            lock.withLock {
                self.pid = pid
                if cancelled { kill(-pid, SIGKILL) }
            }
        }

        func poll() -> State {
            lock.withLock {
                guard let pid else { return .failed }
                var status: Int32 = 0
                let result = waitpid(pid, &status, WNOHANG)
                if result == 0 || (result == -1 && errno == EINTR) { return .running }
                self.pid = nil
                return result == pid && status == 0 ? .exited : .failed
            }
        }

        func cancel() {
            lock.withLock {
                cancelled = true
                if let pid { kill(-pid, SIGKILL) }
            }
        }

        func reapIfNeeded() {
            cancel()
            guard poll() == .running else { return }
            // SIGKILL is already sent. Reap asynchronously if the kernel has
            // yet to report exit, without extending the query's deadline.
            Task.detached(priority: .utility) { [self] in
                while poll() == .running { try? await Task.sleep(for: .milliseconds(25)) }
            }
        }
    }
}
