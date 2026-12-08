import Foundation

struct CycleTimings {
    var jobs = 0
    var switchToShop: TimeInterval = 0
    var printing: TimeInterval = 0
    var switchBack: TimeInterval = 0
    /// The number that actually decides whether this idea is tolerable:
    /// total seconds with no home network.
    var networkAway: TimeInterval = 0
    var total: TimeInterval = 0
}

enum OrchestratorState: Equatable {
    case unconfigured
    case idle(pending: Int)
    case working(String)
    case failed(String)
}

final class Orchestrator {
    static let shared = Orchestrator()

    private let cfg = Config.shared
    private let work = DispatchQueue(label: "printdownstairs.cycle")
    private var timer: Timer?
    private var running = false

    private(set) var state: OrchestratorState = .unconfigured
    private(set) var lastSummary = "No run yet"
    var onChange: (() -> Void)?

    let logURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/PrintDownstairs.log")

    // MARK: - Lifecycle

    func start() {
        PrintQueue.ensureRetryPolicy(cfg.printerQueue)
        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.poll()
        }
        poll()
    }

    /// Leave the printer usable if we are quitting, so the user is never left
    /// with a mysteriously paused queue.
    func shutdown() {
        timer?.invalidate()
        if !cfg.printerQueue.isEmpty { PrintQueue.release(cfg.printerQueue) }
    }

    // MARK: - Steady state

    private func poll() {
        work.async {
            guard !self.running else { return }
            guard self.cfg.isConfigured else {
                self.setState(.unconfigured)
                return
            }
            let queue = self.cfg.printerQueue
            let pending = PrintQueue.pendingJobs(queue).count

            // Hold the queue unless we are demonstrably on the shop network, so a
            // job submitted from anywhere else waits instead of failing.
            let here = WiFi.gatewayFingerprint()
            let onShop = !self.cfg.shopGatewayMAC.isEmpty && here == self.cfg.shopGatewayMAC
            if onShop {
                if PrintQueue.isHeld(queue) { PrintQueue.release(queue) }
            } else if !PrintQueue.isHeld(queue) {
                PrintQueue.hold(queue)
            }

            self.setState(.idle(pending: pending))

            if pending > 0 && self.cfg.autoPrint && !onShop {
                self.cycle()
            }
        }
    }

    // MARK: - The cycle

    func printNow() {
        work.async { self.cycle() }
    }

    private func cycle() {
        guard cfg.isConfigured, !running else { return }
        running = true
        defer {
            running = false
            poll()
        }

        let queue = cfg.printerQueue
        var t = CycleTimings()
        t.jobs = PrintQueue.pendingJobs(queue).count
        let started = Date()

        log("── cycle start · \(t.jobs) job(s) waiting")

        if cfg.homeGatewayMAC.isEmpty, let mac = WiFi.gatewayFingerprint() {
            cfg.homeGatewayMAC = mac
            log("   learned home gateway \(mac)")
        }

        // 1 — leave the home network
        setState(.working("Joining \(cfg.shopSSID)…"))
        let leftHome = Date()
        if let err = WiFi.join(ssid: cfg.shopSSID, password: KeychainStore.password(for: cfg.shopSSID)) {
            log("   FAILED to join \(cfg.shopSSID): \(err)")
            recover(&t, leftHome: leftHome, started: started, failure: "Couldn't join \(cfg.shopSSID)")
            return
        }
        let ready = WiFi.waitForNetworkReady(timeout: 25, leaving: cfg.homeGatewayMAC)
        guard let shopIP = ready.ip else {
            log("   joined \(cfg.shopSSID) but got no address within 25s")
            recover(&t, leftHome: leftHome, started: started, failure: "No address on \(cfg.shopSSID)")
            return
        }
        t.switchToShop = Date().timeIntervalSince(leftHome)
        if let gw = ready.gateway {
            if gw == cfg.homeGatewayMAC {
                log("   WARNING gateway unchanged (\(gw)) — same LAN, or the switch did not take")
            } else {
                cfg.shopGatewayMAC = gw
            }
        }
        log("   on \(WiFi.currentSSID() ?? "?") as \(shopIP) gw \(ready.gateway ?? "?") — \(fmt(t.switchToShop))")

        // 2 — release the held jobs and wait for them to land
        setState(.working("Printing \(t.jobs) job(s)…"))
        let printStart = Date()
        PrintQueue.release(queue)
        let drained = PrintQueue.waitUntilDrained(queue, timeout: 90) { remaining in
            self.setState(.working("Printing — \(remaining) left…"))
        }
        PrintQueue.hold(queue)
        t.printing = Date().timeIntervalSince(printStart)
        log(drained ? "   queue drained — \(fmt(t.printing))"
                    : "   TIMEOUT: jobs still queued after \(fmt(t.printing)) (they stay for next run)")

        // 3 — go home
        goHome(&t, leftHome: leftHome)
        t.total = Date().timeIntervalSince(started)

        lastSummary = "\(t.jobs) job(s) · away \(fmt(t.networkAway)) · total \(fmt(t.total))"
        log("   out \(fmt(t.switchToShop)) | print \(fmt(t.printing)) | back \(fmt(t.switchBack))")
        log("── NETWORK AWAY \(fmt(t.networkAway)) · total \(fmt(t.total))\n")
        setState(drained ? .idle(pending: 0) : .failed("Some jobs did not print"))
    }

    /// Always attempt to restore the home network, even after a failure.
    private func goHome(_ t: inout CycleTimings, leftHome: Date) {
        setState(.working("Returning to \(cfg.homeSSID)…"))
        let backStart = Date()
        if let err = WiFi.join(ssid: cfg.homeSSID, password: KeychainStore.password(for: cfg.homeSSID)) {
            log("   WARNING failed to rejoin \(cfg.homeSSID): \(err)")
        }
        WiFi.waitForAddress(timeout: 30)
        t.switchBack = Date().timeIntervalSince(backStart)
        t.networkAway = Date().timeIntervalSince(leftHome)

        if !cfg.homeGatewayMAC.isEmpty, let mac = WiFi.gatewayFingerprint(), mac != cfg.homeGatewayMAC {
            log("   WARNING back on an unexpected network (gateway \(mac))")
        }
    }

    private func recover(_ t: inout CycleTimings, leftHome: Date, started: Date, failure: String) {
        goHome(&t, leftHome: leftHome)
        t.total = Date().timeIntervalSince(started)
        lastSummary = "Failed: \(failure)"
        log("── FAILED: \(failure) · away \(fmt(t.networkAway))\n")
        setState(.failed(failure))
    }

    // MARK: - Helpers

    private func setState(_ new: OrchestratorState) {
        DispatchQueue.main.async {
            self.state = new
            self.onChange?()
        }
    }

    private func fmt(_ seconds: TimeInterval) -> String {
        String(format: "%.1fs", seconds)
    }

    func log(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp)  \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: logURL.path) {
            try? fm.createDirectory(at: logURL.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
            fm.createFile(atPath: logURL.path, contents: nil)
        }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        }
    }
}
