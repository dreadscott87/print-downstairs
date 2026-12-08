import AppKit
import CoreLocation

/// macOS 15 gates every Wi-Fi operation — scanning, reading the SSID, and
/// joining a network — behind Location Services. Without this the association
/// APIs fail with -3900 even for a network that is already saved and in range.
final class LocationAuth: NSObject, CLLocationManagerDelegate {
    static let shared = LocationAuth()

    private let manager = CLLocationManager()
    var onChange: (() -> Void)?

    override init() {
        super.init()
        manager.delegate = self
    }

    var status: CLAuthorizationStatus { manager.authorizationStatus }
    var isAuthorized: Bool { manager.authorizationStatus == .authorizedAlways }

    var statusText: String {
        switch manager.authorizationStatus {
        case .notDetermined:    return "not yet requested"
        case .restricted:       return "restricted by policy"
        case .denied:           return "denied — Wi-Fi switching will fail"
        case .authorizedAlways: return "granted"
        @unknown default:       return "unknown"
        }
    }

    func request() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestAlwaysAuthorization()
        }
        // Briefly starting updates reliably surfaces the prompt on macOS.
        manager.startUpdatingLocation()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            self.manager.stopUpdatingLocation()
        }
    }

    func openSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!
        NSWorkspace.shared.open(url)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async { self.onChange?() }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { }
}
