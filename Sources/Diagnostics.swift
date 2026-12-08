import AppKit
import CoreLocation
import CoreWLAN

/// Dumps everything the app can see about Wi-Fi into the log. Runs inside the
/// app bundle deliberately: it is the process that holds the Location grant, so
/// it sees what a shell command cannot.
enum Diagnostics {
    static func dump() {
        let log = Orchestrator.shared.log
        let cfg = Config.shared

        log("═══ diagnostics ═══")

        let status = LocationAuth.shared.status
        log("location: \(LocationAuth.shared.statusText) (raw \(status.rawValue))")

        guard let iface = CWWiFiClient.shared().interface() else {
            log("NO Wi-Fi interface available")
            return
        }
        log("interface: \(iface.interfaceName ?? "?")  power: \(iface.powerOn())")
        log("ssid(): \(iface.ssid() ?? "nil")   bssid(): \(iface.bssid() ?? "nil")")
        log("configured home: \(cfg.homeSSID)   shop: \(cfg.shopSSID)")
        log("keychain password stored for shop: \(KeychainStore.password(for: cfg.shopSSID) != nil)")
        log("keychain password stored for home: \(KeychainStore.password(for: cfg.homeSSID) != nil)")

        do {
            let networks = try iface.scanForNetworks(withSSID: nil)
            log("scan found \(networks.count) network(s):")
            for net in networks.sorted(by: { $0.rssiValue > $1.rssiValue }) {
                let name = net.ssid ?? "<hidden>"
                log(String(format: "   %-28s rssi %4d  %@", (name as NSString).utf8String!,
                           net.rssiValue, securityText(net)))
            }
            let shopVisible = networks.contains { $0.ssid == cfg.shopSSID }
            log("shop SSID '\(cfg.shopSSID)' visible in scan: \(shopVisible)")
        } catch {
            log("SCAN FAILED: \(error) — \(error.localizedDescription)")
        }

        log("═══ end diagnostics ═══\n")
    }

    private static func securityText(_ net: CWNetwork) -> String {
        var kinds: [String] = []
        if net.supportsSecurity(.none)            { kinds.append("open") }
        if net.supportsSecurity(.wpaPersonal)     { kinds.append("WPA") }
        if net.supportsSecurity(.wpa2Personal)    { kinds.append("WPA2") }
        if net.supportsSecurity(.wpa3Personal)    { kinds.append("WPA3") }
        if net.supportsSecurity(.wpa2Enterprise)  { kinds.append("WPA2-ENT") }
        if net.supportsSecurity(.wpa3Enterprise)  { kinds.append("WPA3-ENT") }
        if net.supportsSecurity(.dynamicWEP)      { kinds.append("WEP") }
        return kinds.isEmpty ? "unknown" : kinds.joined(separator: "/")
    }
}
