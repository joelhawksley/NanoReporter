import Foundation
import Security

public struct Contact: Codable, Equatable, Sendable {
    public var firstName: String
    public var lastName: String
    public var phone: String
    public var email: String

    public init(firstName: String = "", lastName: String = "", phone: String = "", email: String = "") {
        self.firstName = firstName
        self.lastName = lastName
        self.phone = phone
        self.email = email
    }

    /// Trimmed, normalized values, or nil if any field is invalid.
    public var normalized: Contact? {
        let first = firstName.trimmingCharacters(in: .whitespacesAndNewlines)
        let last = lastName.trimmingCharacters(in: .whitespacesAndNewlines)
        let mail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        var digits = String(phone.unicodeScalars.filter { ("0"..."9").contains($0) })
        if digits.count == 11, digits.hasPrefix("1") { digits.removeFirst() }
        guard !first.isEmpty, first.count <= 150, !last.isEmpty, last.count <= 150,
              digits.count == 10, mail.count <= 150,
              mail.range(of: #"^[^@\s]+@[^@\s]+\.[A-Za-z]{2,}$"#, options: .regularExpression) != nil
        else { return nil }
        let area = digits.prefix(3), exchange = digits.dropFirst(3).prefix(3), line = digits.suffix(4)
        return Contact(firstName: first, lastName: last, phone: "(\(area)) \(exchange)-\(line)", email: mail)
    }
}

/// Stores the contact profile in this device's Keychain only.
public struct ContactStore: Sendable {
    private let service: String
    private let account = "contact"

    public init(service: String = "com.joelhawksley.nanoreporter.contact") {
        self.service = service
    }

    public func load() throws -> Contact? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw ContactStoreError(status: status) }
        return try JSONDecoder().decode(Contact.self, from: data)
    }

    public func save(_ contact: Contact) throws {
        guard let contact = contact.normalized else { throw ReporterError.invalidContact }
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(contact),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(baseQuery.merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ContactStoreError(status: status) }
    }

    public func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ContactStoreError(status: status) }
    }

    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}

public struct ContactStoreError: LocalizedError, Sendable {
    public let status: OSStatus
    public var errorDescription: String? { "Contact info could not be accessed (Keychain error \(status))." }
}
