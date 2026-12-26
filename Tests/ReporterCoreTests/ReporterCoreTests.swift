import Foundation
import XCTest
@testable import ReporterCore

final class ReporterCoreTests: XCTestCase {
    private let report = Report(type: ReportType.bundled.first { $0.code == "Pothole" }!,
                                location: .init(latitude: 39.98, longitude: -105.13, address: "100 Main St"),
                                details: "Crack + dip & loose gravel")
    private let contact = Contact(firstName: " Test ", lastName: "Person", phone: "+1 303.555.0100",
                                  email: "test.person@example.com")

    func testCatalogUsesValidPreferredPairAndSingleNewPair() throws {
        let layer = Data("""
        {"fields":[
            {"name":"reqtype","domain":{"codedValues":[{"name":"Other","code":"Other"},{"name":"New","code":"New"}]}},
            {"name":"reqcategory","domain":{"codedValues":[{"name":"Other","code":"Other"},{"name":"Road","code":"Road"}]}}
        ]}
        """.utf8)
        let pairs = Data("""
        {"typeCodes":["Unknown","Any","Null","Code"],"stringDicts":[
            {"domain":"types","entries":["Other","New"]},{"domain":"categories","entries":["Other","Road"]}
        ],"contingentValuesDefinition":{"fieldGroups":[{
            "fields":[{"name":"reqcategory"},{"name":"reqtype"}],
            "domains":{"reqcategory":"categories","reqtype":"types"},
            "contingentValues":[{"types":[3,3],"values":[0,0]},
                {"types":[3,3],"values":[1,0]},{"types":[3,3],"values":[1,1]},
                {"types":[3,3],"values":[0,1],"retired":true},{"types":[2,2],"values":[]}]
        }]}}
        """.utf8)
        let decoded = try Catalog.decode(layer: layer, contingent: pairs)
        XCTAssertEqual(decoded.map(\.code), ["Other", "New"])
        XCTAssertEqual(decoded.map(\.category), [.other, .road])
    }

    func testBundledDefaultsAgainstMetadataSnapshot() throws {
        guard let directory = ProcessInfo.processInfo.environment["REPORTER_METADATA_DIR"] else {
            throw XCTSkip("No separately downloaded read-only city metadata snapshot.")
        }
        let url = URL(fileURLWithPath: directory)
        let live = try Catalog.decode(layer: Data(contentsOf: url.appendingPathComponent("layer.json")),
                                      contingent: Data(contentsOf: url.appendingPathComponent("contingent.json")))
        XCTAssertEqual(live.count, 26)
        XCTAssertEqual(Set(live), Set(ReportType.bundled))
    }

    @MainActor
    func testRequestAndReceipt() async throws {
        let service = stub { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/FeatureServer/0/addFeatures")
            let data = try Self.body(of: request)
            let form = try XCTUnwrap(URLComponents(string: "?\(String(decoding: data, as: UTF8.self))"))
            XCTAssertEqual(form.queryItems?.first { $0.name == "f" }?.value, "json")
            let features = try XCTUnwrap(form.queryItems?.first { $0.name == "features" }?.value)
            let array = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(features.utf8)) as? [[String: Any]])
            XCTAssertEqual(array.count, 1)
            let feature = try XCTUnwrap(array.first)
            XCTAssertEqual(feature["attributes"] as? [String: String], [
                "reqtype": "Pothole", "reqcategory": "Road", "details": "Crack + dip & loose gravel",
                "locdesc": "100 Main St", "status": "Submitted", "source": "Public", "publicview": "Yes",
                "pocfirstname": "Test", "poclastname": "Person", "pocphone": "(303) 555-0100",
                "pocemail": "test.person@example.com"
            ])
            let geometry = try XCTUnwrap(feature["geometry"] as? [String: Any])
            XCTAssertEqual(geometry["x"] as? Double, -105.13)
            XCTAssertEqual(geometry["y"] as? Double, 39.98)
            XCTAssertEqual(geometry["spatialReference"] as? [String: Int], ["wkid": 4326])
            return #"{"addResults":[{"success":true,"objectId":42}]}"#
        }
        let file = temporaryFile()
        let outbox = try Outbox(file: file, service: service)
        try outbox.save(report, currentFix: fix())
        try await outbox.send(contact: contact, currentFix: fix())
        XCTAssertEqual(try Outbox(file: file, service: service).item?.delivery, .sent(42))
        let stored = try String(contentsOf: file, encoding: .utf8)
        for value in ["Person", "555", "example.com"] { XCTAssertFalse(stored.contains(value)) }
    }

    @MainActor
    func testOfflineCanRetryButUnconfirmedDeliveryCannot() async throws {
        let file = temporaryFile()
        let offline = stub { _ in throw URLError(.notConnectedToInternet) }
        let outbox = try Outbox(file: file, service: offline)
        try outbox.save(report, currentFix: fix())
        do {
            try await outbox.send(contact: contact, currentFix: fix())
            XCTFail("Offline should fail")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }
        let broken = stub { _ in #"{"addResults":[{"success":true}]}"# }
        let retry = try Outbox(file: file, service: broken)
        XCTAssertEqual(retry.item?.delivery, .pending)
        do {
            try await retry.send(contact: contact, currentFix: fix())
            XCTFail("Missing receipt should be uncertain")
        } catch ReporterError.uncertain {}
        let unexpected = stub { _ in
            XCTFail("Unconfirmed report must never trigger another request")
            return ""
        }
        let recovered = try Outbox(file: file, service: unexpected)
        XCTAssertEqual(recovered.item?.delivery, .uncertain)
        do {
            try await recovered.send(contact: contact, currentFix: fix())
            XCTFail("Unconfirmed report should reject retry")
        } catch ReporterError.uncertain {}
    }

    @MainActor
    func testRejectedReportRemainsPending() async throws {
        let service = stub { _ in
            #"{"addResults":[{"success":false,"error":{"code":1000,"description":"Invalid feature"}}]}"#
        }
        let file = temporaryFile()
        let outbox = try Outbox(file: file, service: service)
        try outbox.save(report, currentFix: fix())
        do {
            try await outbox.send(contact: contact, currentFix: fix())
            XCTFail("A rejected report must not be marked sent")
        } catch ReporterError.rejected(let message) {
            XCTAssertEqual(message, "Invalid feature")
        }
        XCTAssertEqual(try Outbox(file: file, service: service).item?.delivery, .pending)
    }

    func testContactValidation() {
        XCTAssertEqual(contact.normalized, Contact(firstName: "Test", lastName: "Person", phone: "(303) 555-0100",
                                                   email: "test.person@example.com"))
        for invalid in [Contact(firstName: "", lastName: "P", phone: "3035550100", email: "a@b.co"),
                        Contact(firstName: "T", lastName: " ", phone: "3035550100", email: "a@b.co"),
                        Contact(firstName: "T", lastName: "P", phone: "555-0100", email: "a@b.co"),
                        Contact(firstName: "T", lastName: "P", phone: "3035550100", email: "a@b"),
                        Contact(firstName: String(repeating: "a", count: 151), lastName: "P",
                                phone: "3035550100", email: "a@b.co")] {
            XCTAssertNil(invalid.normalized)
        }
    }

    func testContactPersistsInKeychain() throws {
        let store = ContactStore(service: "com.joelhawksley.nanoreporter.tests.\(UUID().uuidString)")
        addTeardownBlock { try? store.delete() }
        XCTAssertNil(try store.load())
        XCTAssertThrowsError(try store.save(Contact()))
        try store.save(contact)
        XCTAssertEqual(try store.load(), contact.normalized)
        var updated = contact
        updated.email = "updated@example.com"
        try store.save(updated)
        XCTAssertEqual(try store.load()?.email, "updated@example.com")
    }

    func testServiceAreaBoundary() {
        let metersPerDegree = 6_371_008.8 * .pi / 180
        func north(_ meters: Double) -> Double { ServiceArea.centerLatitude + meters / metersPerDegree }
        XCTAssertTrue(ServiceArea.contains(latitude: north(16_093.0), longitude: ServiceArea.centerLongitude))
        XCTAssertFalse(ServiceArea.contains(latitude: north(16_094.0), longitude: ServiceArea.centerLongitude))
        XCTAssertFalse(ServiceArea.contains(latitude: 39.7392, longitude: -104.9903)) // Denver
    }

    @MainActor
    func testMissingContactNeverSends() async throws {
        let service = stub { _ in
            XCTFail("Invalid reports must not reach the network")
            return ""
        }
        let outbox = try Outbox(file: temporaryFile(), service: service)
        try outbox.save(report, currentFix: fix())
        do {
            try await outbox.send(contact: Contact(), currentFix: fix())
            XCTFail("Missing contact should fail")
        } catch ReporterError.invalidContact {}
        XCTAssertEqual(outbox.item?.delivery, .pending)
    }

    func testDetailsLimit() {
        for (text, valid) in [("  ", false), (String(repeating: "a", count: 4000), true),
                              (String(repeating: "a", count: 4001), false)] {
            XCTAssertEqual(Report(type: report.type, location: report.location, details: text).isValid, valid)
        }
    }

    @MainActor
    func testOutOfAreaReportIsRejectedAndNotSaved() async throws {
        let file = temporaryFile()
        let outbox = try Outbox(file: file, service: noNetwork())
        let far = Report(type: report.type, location: .init(latitude: 39.7392, longitude: -104.9903, address: "Denver"),
                         details: "x")
        XCTAssertThrowsError(try outbox.save(far, currentFix: fix())) { error in
            guard case ReporterError.outsideServiceArea = error else { return XCTFail("\(error)") }
        }
        XCTAssertNil(outbox.item)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    @MainActor
    func testFreshInZoneFixRequiredToSaveAndSend() async throws {
        let file = temporaryFile()
        let outbox = try Outbox(file: file, service: noNetwork())
        let invalidFixes: [(LocationFix?, String)] = [
            (nil, "locationRequired"),
            (fix(age: 31), "locationRequired"),
            (fix(accuracy: -1), "locationRequired"),
            (fix(accuracy: 101), "locationRequired"),
            (fix(latitude: 39.7392, longitude: -104.9903), "outsideServiceArea")
        ]
        for (current, expected) in invalidFixes {
            XCTAssertThrowsError(try outbox.save(report, currentFix: current)) { XCTAssertEqual("\($0)", expected) }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try outbox.save(report, currentFix: fix())
        for (current, expected) in invalidFixes {
            do {
                try await outbox.send(contact: contact, currentFix: current)
                XCTFail("Send should require a fresh in-zone fix")
            } catch {
                XCTAssertEqual("\(error)", expected)
            }
            XCTAssertEqual(outbox.item?.delivery, .pending)
        }
    }

    @MainActor
    func testOutOfAreaPendingDraftIsDiscardedOnOpen() throws {
        let file = temporaryFile()
        let far = Report(type: report.type, location: .init(latitude: 39.7392, longitude: -104.9903, address: "Denver"),
                         details: "x")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Outbox.Item(report: far, delivery: .pending)).write(to: file)
        let outbox = try Outbox(file: file, service: noNetwork())
        XCTAssertNil(outbox.item)
        XCTAssertTrue(outbox.discardedOutOfArea)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    private func fix(latitude: Double = 39.98, longitude: Double = -105.13, accuracy: Double = 10,
                     age: TimeInterval = 0) -> LocationFix {
        LocationFix(latitude: latitude, longitude: longitude, horizontalAccuracy: accuracy,
                    timestamp: Date().addingTimeInterval(-age))
    }

    private func noNetwork() -> ArcGIS {
        stub { _ in
            XCTFail("Rejected reports must not reach the network")
            return ""
        }
    }

    private func temporaryFile() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent("report.json")
    }

    private func stub(_ handler: @escaping (URLRequest) throws -> String) -> ArcGIS {
        StubProtocol.handler = handler
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return ArcGIS(layer: URL(string: "https://reporter.invalid/FeatureServer/0")!,
                      session: URLSession(configuration: config))
    }

    private static func body(of request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw URLError(.cannotDecodeRawData) }
            if count == 0 { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
}

private final class StubProtocol: URLProtocol, @unchecked Sendable {
    static var handler: ((URLRequest) throws -> String)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let data = Data(try XCTUnwrap(Self.handler)(request).utf8)
            let response = HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200,
                                           httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
