import CoreLocation
import Observation

/// Thin observable wrapper around CLLocationManager (when-in-use only).
@Observable
final class LocationManager: NSObject, CLLocationManagerDelegate {
    private(set) var location: CLLocation?
    private(set) var authorization: CLAuthorizationStatus = .notDetermined

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var wantsUpdates = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 250
        authorization = manager.authorizationStatus
    }

    var isAuthorized: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    var isDenied: Bool {
        authorization == .denied || authorization == .restricted
    }

    func start() {
        wantsUpdates = true
        if authorization == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else if isAuthorized {
            manager.startUpdatingLocation()
        }
    }

    func stop() {
        wantsUpdates = false
        manager.stopUpdatingLocation()
    }

    func distance(to market: Market) -> CLLocationDistance? {
        guard let location, let target = market.location else { return nil }
        return location.distance(from: target)
    }

    // MARK: CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
        if isAuthorized && wantsUpdates {
            manager.startUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let last = locations.last {
            location = last
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Keep the last known location; errors are usually transient.
    }
}

enum DistanceFormat {
    static func string(_ meters: CLLocationDistance) -> String {
        if meters < 1000 {
            return "\(Int((meters / 50).rounded() * 50)) m"
        }
        let km = meters / 1000
        let digits = km < 10 ? 1 : 0
        return km.formatted(.number.precision(.fractionLength(digits)).locale(Day.locale)) + " km"
    }
}
