import Foundation

/// A GPS fix of the user's current position.
public struct LocationFix: Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double
    public let horizontalAccuracy: Double
    public let timestamp: Date

    public init(latitude: Double, longitude: Double, horizontalAccuracy: Double, timestamp: Date) {
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracy = horizontalAccuracy
        self.timestamp = timestamp
    }
}

public enum ServiceArea {
    /// Louisville City Hall, 749 Main St, Louisville, CO 80027 (ArcGIS World Geocoder).
    public static let centerLatitude = 39.977585
    public static let centerLongitude = -105.132562
    public static let radiusMeters = 16_093.44 // 10 statute miles
    public static let maxFixAge: TimeInterval = 30
    public static let maxFixAccuracyMeters = 100.0

    public static func contains(latitude: Double, longitude: Double) -> Bool {
        (-90...90).contains(latitude) && (-180...180).contains(longitude)
            && distanceMeters(latitude: latitude, longitude: longitude) <= radiusMeters
    }

    /// Requires a fresh, accurate fix inside the service area.
    public static func validate(_ fix: LocationFix?, now: Date = Date()) throws {
        guard let fix, (0...maxFixAccuracyMeters).contains(fix.horizontalAccuracy),
              fix.timestamp <= now.addingTimeInterval(5), now.timeIntervalSince(fix.timestamp) <= maxFixAge
        else { throw ReporterError.locationRequired }
        guard contains(latitude: fix.latitude, longitude: fix.longitude) else { throw ReporterError.outsideServiceArea }
    }

    static func distanceMeters(latitude: Double, longitude: Double) -> Double {
        let earthRadius = 6_371_008.8
        let lat1 = centerLatitude * .pi / 180, lat2 = latitude * .pi / 180
        let dLat = lat2 - lat1, dLon = (longitude - centerLongitude) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadius * asin(min(1, a.squareRoot()))
    }
}
