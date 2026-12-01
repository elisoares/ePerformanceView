import AppKit
import Darwin

/// Ends processes on request from the panel: politely first (SIGTERM, or Quit for an app),
/// then forcefully (SIGKILL) only when the user asks again because something is still running.
@MainActor
final class ProcessControl: ObservableObject {
    /// When an end request was sent, per pid; drives the "force" step.
    @Published private(set) var requested: [pid_t: Date] = [:]

    /// How long a polite request gets before the panel offers to force it.
    static let graceSeconds: TimeInterval = 3

    /// Only this user's own, non-system processes; macOS components can take the session down with them.
    static func canEnd(_ pid: pid_t) -> Bool {
        guard pid > 1, pid != getpid(), kill(pid, 0) == 0 else { return false }   // 0 = exists and is ours
        guard let path = executablePath(pid) else { return false }
        let system = ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/", "/private/var/db/"]
        return !system.contains { path.hasPrefix($0) }
    }

    static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    /// Polite request: the app's own Quit when the pid is an app, otherwise SIGTERM.
    func end(_ pids: [pid_t]) {
        let now = Date()
        for pid in pids where Self.canEnd(pid) {
            if let app = NSRunningApplication(processIdentifier: pid), app.terminate() {
                // Quit lets the app save and close its helpers.
            } else {
                kill(pid, SIGTERM)
            }
            requested[pid] = now
        }
        scheduleRefresh()
    }

    /// Forced end for what ignored the polite request.
    func force(_ pids: [pid_t]) {
        for pid in pids where Self.canEnd(pid) { kill(pid, SIGKILL) }
        scheduleRefresh()
    }

    /// Requested at least `graceSeconds` ago and still running.
    func needsForce(_ pid: pid_t) -> Bool {
        guard let at = requested[pid] else { return false }
        return Date().timeIntervalSince(at) >= Self.graceSeconds && Self.isAlive(pid)
    }

    func isEnding(_ pid: pid_t) -> Bool { requested[pid] != nil && Self.isAlive(pid) }

    private func scheduleRefresh() {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.graceSeconds + 0.1) { [weak self] in
            guard let self else { return }
            requested = requested.filter { Self.isAlive($0.key) }   // forget what already exited
        }
    }

    private static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }
}
