import Foundation

/// CUPS control. Every operation here works for a member of _lpadmin/_lpoperator
/// without sudo, which is what makes the whole design viable as a plain user app.
enum PrintQueue {
    static func availableQueues() -> [String] {
        let r = Shell.run("/usr/bin/lpstat", ["-p"])
        return r.out.components(separatedBy: .newlines).compactMap { line in
            guard line.hasPrefix("printer ") else { return nil }
            return line.dropFirst("printer ".count).components(separatedBy: " ").first
        }
    }

    /// Jobs that have not finished yet. Paused queues accumulate them here.
    static func pendingJobs(_ queue: String) -> [String] {
        guard !queue.isEmpty else { return [] }
        let r = Shell.run("/usr/bin/lpstat", ["-o", queue])
        return r.out.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func isHeld(_ queue: String) -> Bool {
        guard !queue.isEmpty else { return false }
        let r = Shell.run("/usr/bin/lpstat", ["-p", queue])
        return r.out.contains("disabled")
    }

    /// Stop printing but keep accepting jobs — this is the steady state.
    @discardableResult
    static func hold(_ queue: String) -> Bool {
        guard !queue.isEmpty else { return false }
        return Shell.run("/usr/sbin/cupsdisable", [queue]).ok
    }

    @discardableResult
    static func release(_ queue: String) -> Bool {
        guard !queue.isEmpty else { return false }
        return Shell.run("/usr/sbin/cupsenable", [queue]).ok
    }

    /// Without this, one failed attempt stops the queue and the job is stranded.
    static func ensureRetryPolicy(_ queue: String) {
        guard !queue.isEmpty else { return }
        Shell.run("/usr/sbin/lpadmin", ["-p", queue, "-o", "printer-error-policy=retry-job"])
    }

    /// Wait for the queue to drain. Returns true if it emptied before the deadline.
    static func waitUntilDrained(_ queue: String, timeout: TimeInterval,
                                 progress: (Int) -> Void) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let remaining = pendingJobs(queue).count
            progress(remaining)
            if remaining == 0 { return true }
            usleep(700_000)
        }
        return pendingJobs(queue).isEmpty
    }
}
