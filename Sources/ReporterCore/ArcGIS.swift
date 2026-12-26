import Foundation

public struct ReportLocation: Codable, Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double
    public let address: String

    public init(latitude: Double, longitude: Double, address: String) {
        self.latitude = latitude
        self.longitude = longitude
        self.address = address
    }

    public var isInServiceArea: Bool { ServiceArea.contains(latitude: latitude, longitude: longitude) }
}

public struct Report: Codable, Sendable {
    public let type: ReportType
    public let location: ReportLocation
    public let details: String

    public init(type: ReportType, location: ReportLocation, details: String) {
        self.type = type
        self.location = location
        self.details = details.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isValid: Bool {
        !details.isEmpty && details.utf16.count <= 4000
            && !location.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && location.address.utf16.count <= 4000
            && location.isInServiceArea
    }

    func validate() throws {
        guard location.isInServiceArea else { throw ReporterError.outsideServiceArea }
        guard isValid else { throw ReporterError.invalidReport }
    }
}

public enum ReporterError: LocalizedError, Sendable {
    case invalidCatalog, invalidReport, outsideServiceArea, locationRequired, locationPermission, invalidContact
    case badMetadataResponse, uncertain
    case rejected(String)

    public var errorDescription: String? {
        switch self {
        case .invalidCatalog: "City report types could not be verified."
        case .invalidReport: "A location and 1–4,000 characters of details are required."
        case .outsideServiceArea: "Report rejected: you must be within 10 miles of Louisville City Hall."
        case .locationRequired: "A current GPS location is required. Try again with a clear view of the sky."
        case .locationPermission: "Allow location access in Settings to submit reports."
        case .invalidContact: "Enter your first and last name, a 10-digit phone number, and an email address."
        case .badMetadataResponse: "The city did not return report types."
        case .uncertain: "Delivery could not be confirmed. Check with the city before sending another report."
        case .rejected(let message): "The report was rejected: \(message)"
        }
    }
}

public struct ArcGIS: Sendable {
    private static let cityLayer = URL(string: "https://services1.arcgis.com/LZFnQ9sM3kzBk2YX/arcgis/rest/services/Requests_reporter_6adf4714f81642458047841421a069f5/FeatureServer/0")!

    private let layer: URL
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 20
        self.init(layer: Self.cityLayer, session: URLSession(configuration: configuration))
    }

    init(layer: URL, session: URLSession) {
        self.layer = layer
        self.session = session
    }

    public func reportTypes() async throws -> [ReportType] {
        async let metadata = getJSON(layer)
        async let contingent = getJSON(layer.appendingPathComponent("contingentValues"))
        return try await Catalog.decode(layer: metadata, contingent: contingent)
    }

    private func getJSON(_ endpoint: URL) async throws -> Data {
        let url = endpoint.appending(queryItems: [URLQueryItem(name: "f", value: "json")])
        let (data, response) = try await session.data(from: url)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode)
        else { throw ReporterError.badMetadataResponse }
        return data
    }

    func submit(_ report: Report, contact: Contact) async throws -> Int {
        try report.validate()
        guard let contact = contact.normalized else { throw ReporterError.invalidContact }
        let request = try submissionRequest(report, contact: contact)
        let result: EditResponse
        do {
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode)
            else { throw ReporterError.uncertain }
            result = try JSONDecoder().decode(EditResponse.self, from: data)
        } catch let error as URLError where error.code == .notConnectedToInternet {
            throw error
        } catch {
            throw ReporterError.uncertain
        }
        guard let edits = result.addResults, edits.count == 1, let edit = edits.first
        else { throw ReporterError.uncertain }
        if edit.success, let objectID = edit.objectId, objectID > 0 { return objectID }
        if !edit.success, edit.objectId == nil, let error = edit.error {
            throw ReporterError.rejected(error.description ?? "ArcGIS error \(error.code)")
        }
        throw ReporterError.uncertain
    }

    private func submissionRequest(_ report: Report, contact: Contact) throws -> URLRequest {
        let feature = Feature(
            attributes: [
                "reqtype": report.type.code, "reqcategory": report.type.category.rawValue,
                "details": report.details, "locdesc": report.location.address,
                "pocfirstname": contact.firstName, "poclastname": contact.lastName,
                "pocphone": contact.phone, "pocemail": contact.email,
                "status": "Submitted", "source": "Public", "publicview": "Yes"
            ],
            geometry: .init(x: report.location.longitude, y: report.location.latitude)
        )
        let features = String(decoding: try JSONEncoder().encode([feature]), as: UTF8.self)
        var form = URLComponents()
        form.queryItems = [.init(name: "f", value: "json"), .init(name: "features", value: features)]
        var request = URLRequest(url: layer.appendingPathComponent("addFeatures"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        return request
    }

    private struct Feature: Encodable {
        struct Geometry: Encodable {
            let x: Double
            let y: Double
            let spatialReference = ["wkid": 4326]
        }
        let attributes: [String: String]
        let geometry: Geometry
    }

    private struct EditResponse: Decodable {
        struct Edit: Decodable {
            struct Failure: Decodable { let code: Int; let description: String? }
            let success: Bool
            let objectId: Int?
            let error: Failure?
        }
        let addResults: [Edit]?
    }
}
