import Foundation
import CoreWLAN

enum WiFi {
    /// Resolve the Wi-Fi BSD device (usually en0) rather than hardcoding it.
    static let device: String = {
        let r = Shell.run("/usr/sbin/networksetup", ["-listallhardwareports"])
        let lines = r.out.components(separatedBy: .newlines)
        for (i, line) in lines.enumerated() where line.contains("Hardware Port: Wi-Fi") {
            if i + 1 < lines.count, let dev = lines[i + 1].components(separatedBy: "Device: ").last {
                let d = dev.trimmingCharacters(in: .whitespaces)
                if !d.isEmpty { return d }
            }
        }
        return "en0"
    }()

    /// SSIDs macOS already has credentials for. Used to populate the settings menus.
    static func preferredNetworks() -> [String] {
        let r = Shell.run("/usr/sbin/networksetup", ["-listpreferredwirelessnetworks", device])
        return r.out.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Preferred networks") }
    }

    static func currentIP() -> String? {
        let r = Shell.run("/usr/sbin/ipconfig", ["getifaddr", device], timeout: 5)
        let s = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    /// macOS 15 redacts SSID from CLI tools unless the caller holds Location
    /// authorisation, so we identify the network we are on by the MAC address of
    /// its default gateway instead. No entitlement required, and it stays correct
    /// even when two routers hand out the same 192.168.1.0/24 range.
    static func gatewayFingerprint() -> String? {
        let route = Shell.run("/sbin/route", ["-n", "get", "default"], timeout: 5)
        guard let gwLine = route.out.components(separatedBy: .newlines).first(where: { $0.contains("gateway:") }),
              let gw = gwLine.components(separatedBy: "gateway:").last?.trimmingCharacters(in: .whitespaces),
              !gw.isEmpty else { return nil }

        let arp = Shell.run("/usr/sbin/arp", ["-n", gw], timeout: 5)
        // e.g. "? (192.168.1.1) at 1c:3b:f3:a:b:c on en0 ifscope [ethernet]"
        guard let atPart = arp.out.components(separatedBy: " at ").last else { return nil }
        let mac = atPart.components(separatedBy: " ").first?.trimmingCharacters(in: .whitespaces) ?? ""
        guard mac.contains(":"), !mac.contains("incomplete") else { return nil }
        return mac.lowercased()
    }

    static func currentSSID() -> String? { CWWiFiClient.shared().interface()?.ssid() }

    /// Join an SSID. Returns nil on success, or a human-readable reason on failure.
    ///
    /// Neither API is trusted to report the truth: `associate` can return without
    /// throwing while macOS quietly falls back to a preferred network, and
    /// `networksetup` exits 0 on failure. Success means the interface is observed
    /// on the requested SSID afterwards, nothing less.
    static func join(ssid: String, password: String?) -> String? {
        guard LocationAuth.shared.isAuthorized else {
            return "Location access \(LocationAuth.shared.statusText) — macOS blocks Wi-Fi switching without it"
        }
        if currentSSID() == ssid { return nil }

        var problems: [String] = []

        // networksetup first: it can reuse the credential macOS already holds for
        // a saved network, which saves the user retyping a password.
        if let err = joinViaNetworksetup(ssid: ssid, password: password) {
            problems.append("networksetup: \(err)")
        } else if confirmOn(ssid, timeout: 15) {
            return nil
        } else {
            problems.append("networksetup claimed success but we are on \(currentSSID() ?? "nothing")")
        }

        // CoreWLAN with an explicit password as the fallback.
        if let err = joinViaCoreWLAN(ssid: ssid, password: password) {
            problems.append("CoreWLAN: \(err)")
        } else if confirmOn(ssid, timeout: 15) {
            return nil
        } else {
            problems.append("CoreWLAN associated but we are on \(currentSSID() ?? "nothing")")
        }

        return problems.joined(separator: " | ")
    }

    /// Poll until the interface is genuinely on the requested SSID.
    private static func confirmOn(_ ssid: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if currentSSID() == ssid { return true }
            usleep(300_000)
        }
        return false
    }

    private static func joinViaCoreWLAN(ssid: String, password: String?) -> String? {
        guard let iface = CWWiFiClient.shared().interface() else { return "no Wi-Fi interface" }
        do {
            let found = try iface.scanForNetworks(withSSID: ssid.data(using: .utf8))
            let candidates = found.filter { $0.ssid == ssid }.sorted { $0.rssiValue > $1.rssiValue }
            guard let network = candidates.first else { return "\(ssid) is not in range" }
            // CoreWLAN will not fall back to the password macOS has saved; a secured
            // SSID with no password fails as kCWInvalidParameterErr (-3900).
            if !network.supportsSecurity(.none), (password ?? "").isEmpty {
                return "no password stored for \(ssid) — set one from the menu"
            }
            try iface.associate(to: network, password: password)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private static func joinViaNetworksetup(ssid: String, password: String?) -> String? {
        var args = ["-setairportnetwork", device, ssid]
        if let pw = password, !pw.isEmpty { args.append(pw) }
        let r = Shell.run("/usr/sbin/networksetup", args, timeout: 45)
        let text = r.combined.lowercased()
        // networksetup exits 0 even when it fails, so the message is the real signal.
        if text.contains("could not") || text.contains("failed") || text.contains("not find") {
            return r.combined
        }
        return r.ok ? nil : (r.combined.isEmpty ? "networksetup exited \(r.status)" : r.combined)
    }

    /// A fresh address alone does not prove we changed networks — the interface
    /// keeps its old one for a few seconds. Wait for the gateway to change too.
    static func waitForNetworkReady(timeout: TimeInterval,
                                    leaving oldGateway: String) -> (ip: String?, gateway: String?) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let ip = currentIP(), let gw = gatewayFingerprint(),
               oldGateway.isEmpty || gw != oldGateway {
                return (ip, gw)
            }
            usleep(400_000)
        }
        return (currentIP(), gatewayFingerprint())
    }

    /// Block until the interface has a usable address, or the deadline passes.
    @discardableResult
    static func waitForAddress(timeout: TimeInterval) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let ip = currentIP() { return ip }
            usleep(400_000)
        }
        return nil
    }
}
