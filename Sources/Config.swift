import Foundation

/// Passwords live in the login keychain, never in UserDefaults.
enum KeychainStore {
    private static let service = "PrintDownstairs"

    static func setPassword(_ password: String, for ssid: String) {
        Shell.run("/usr/bin/security", ["delete-generic-password", "-s", service, "-a", ssid])
        Shell.run("/usr/bin/security",
                  ["add-generic-password", "-s", service, "-a", ssid, "-w", password, "-U"])
    }

    static func password(for ssid: String) -> String? {
        guard !ssid.isEmpty else { return nil }
        let r = Shell.run("/usr/bin/security", ["find-generic-password", "-s", service, "-a", ssid, "-w"])
        guard r.ok else { return nil }
        let s = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    static func clearPassword(for ssid: String) {
        Shell.run("/usr/bin/security", ["delete-generic-password", "-s", service, "-a", ssid])
    }
}

final class Config {
    static let shared = Config()
    private let defaults = UserDefaults.standard

    var homeSSID: String {
        get { defaults.string(forKey: "homeSSID") ?? "" }
        set { defaults.set(newValue, forKey: "homeSSID") }
    }

    var shopSSID: String {
        get { defaults.string(forKey: "shopSSID") ?? "" }
        set { defaults.set(newValue, forKey: "shopSSID") }
    }

    var printerQueue: String {
        get { defaults.string(forKey: "printerQueue") ?? "" }
        set { defaults.set(newValue, forKey: "printerQueue") }
    }

    /// When true, a job appearing in the queue triggers a cycle with no click.
    var autoPrint: Bool {
        get { defaults.bool(forKey: "autoPrint") }
        set { defaults.set(newValue, forKey: "autoPrint") }
    }

    /// Learned gateway MAC of the home network, so we can tell where we are.
    var homeGatewayMAC: String {
        get { defaults.string(forKey: "homeGatewayMAC") ?? "" }
        set { defaults.set(newValue, forKey: "homeGatewayMAC") }
    }

    /// Learned gateway MAC of the shop network.
    var shopGatewayMAC: String {
        get { defaults.string(forKey: "shopGatewayMAC") ?? "" }
        set { defaults.set(newValue, forKey: "shopGatewayMAC") }
    }

    var isConfigured: Bool {
        !homeSSID.isEmpty && !shopSSID.isEmpty && !printerQueue.isEmpty
    }
}
