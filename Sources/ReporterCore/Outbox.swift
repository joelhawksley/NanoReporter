import Foundation

@MainActor
public final class Outbox {
    public enum Delivery: Codable, Equatable, Sendable {
        case pending, uncertain, sent(Int)
    }

    public struct Item: Codable, Sendable {
        public let report: Report
        public let delivery: Delivery
    }

    private let file: URL
    private let service: ArcGIS
    public private(set) var item: Item?
    /// True when a saved draft outside the service area was discarded on open.
    public private(set) var discardedOutOfArea = false

    public init(file: URL, service: ArcGIS) throws {
        self.file = file
        self.service = service
        do {
            item = try JSONDecoder().decode(Item.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            item = nil
        }
        if let item, item.delivery == .pending, !item.report.location.isInServiceArea {
            try discard()
            discardedOutOfArea = true
        }
    }

    /// Saves a report only if the user has a fresh fix inside the service area.
    public func save(_ report: Report, currentFix: LocationFix?) throws {
        guard item == nil else { throw ReporterError.invalidReport }
        try ServiceArea.validate(currentFix)
        try report.validate()
        try persist(Item(report: report, delivery: .pending))
    }

    /// Contact details are supplied at send time so they're never written to the outbox file.
    public func send(contact: Contact, currentFix: LocationFix?) async throws {
        guard let item, case .pending = item.delivery else { throw ReporterError.uncertain }
        let report = item.report
        guard report.location.isInServiceArea else {
            try discard()
            throw ReporterError.outsideServiceArea
        }
        try report.validate()
        try ServiceArea.validate(currentFix)
        guard contact.normalized != nil else { throw ReporterError.invalidContact }
        // Termination during a request must not make the report retryable.
        try persist(Item(report: report, delivery: .uncertain))
        let id: Int
        do {
            id = try await service.submit(report, contact: contact)
        } catch ReporterError.rejected(let message) {
            try persist(Item(report: report, delivery: .pending))
            throw ReporterError.rejected(message)
        } catch let error as URLError where error.code == .notConnectedToInternet {
            try persist(Item(report: report, delivery: .pending))
            throw error
        }
        try persist(Item(report: report, delivery: .sent(id)))
    }

    public func discard() throws {
        guard item != nil else { return }
        try FileManager.default.removeItem(at: file)
        item = nil
    }

    private func persist(_ item: Item) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(item).write(to: file, options: .atomic)
        self.item = item
    }
}
