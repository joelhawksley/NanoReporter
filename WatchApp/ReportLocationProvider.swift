import CoreLocation
import ReporterCore
import SwiftUI

@MainActor
final class ReportLocationProvider: NSObject, ObservableObject, CLLocationManagerDelegate {
    /// The last fresh fix inside the service area, used as the report's location.
    @Published private(set) var fix: LocationFix?
    @Published private(set) var loading = false
    @Published private(set) var problem: String?
    @Published var address = ""

    private let manager = CLLocationManager()
    private let geocoder = CLGeocoder()
    private var waiting: [CheckedContinuation<LocationFix, Error>] = []

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    func reset() {
        fix = nil
        address = ""
        problem = nil
    }

    /// Locates the report: requires a fresh in-zone fix, then looks up its street address.
    func locateReport() async {
        reset()
        do {
            let current = try await freshFix()
            fix = current
            await lookUpAddress(current)
        } catch {
            problem = error.localizedDescription
        }
    }

    /// A new GPS fix of the user, validated as fresh, accurate, and inside the service area.
    func freshFix() async throws -> LocationFix {
        loading = true
        let current = try await withCheckedThrowingContinuation { continuation in
            waiting.append(continuation)
            if waiting.count == 1 { start() }
        }
        try ServiceArea.validate(current)
        return current
    }

    private func start() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            manager.requestLocation()
        default:
            finish(.failure(ReporterError.locationPermission))
        }
    }

    private func finish(_ result: Result<LocationFix, Error>) {
        let continuations = waiting
        waiting.removeAll()
        loading = false
        continuations.forEach { $0.resume(with: result) }
    }

    private func lookUpAddress(_ fix: LocationFix) async {
        let location = CLLocation(latitude: fix.latitude, longitude: fix.longitude)
        do {
            let places = try await geocoder.reverseGeocodeLocation(location, preferredLocale: Locale(identifier: "en_US"))
            if let place = places.first, let street = place.thoroughfare {
                let line = [place.subThoroughfare, street].compactMap { $0 }.joined(separator: " ")
                address = [line, place.locality, place.administrativeArea, place.postalCode, place.country]
                    .compactMap { $0 }.joined(separator: ", ")
            } else {
                problem = "No street address found. Enter it below."
            }
        } catch {
            problem = "Address lookup failed. Enter the street address below."
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard !waiting.isEmpty, self.manager.authorizationStatus != .notDetermined else { return }
            start()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            guard let location = locations.last else {
                return finish(.failure(ReporterError.locationRequired))
            }
            finish(.success(LocationFix(latitude: location.coordinate.latitude,
                                        longitude: location.coordinate.longitude,
                                        horizontalAccuracy: location.horizontalAccuracy,
                                        timestamp: location.timestamp)))
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in finish(.failure(ReporterError.locationRequired)) }
    }
}
