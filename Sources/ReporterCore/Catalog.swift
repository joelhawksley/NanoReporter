import Foundation

public enum Category: String, CaseIterable, Codable, Sendable {
    case code = "Code", park = "Park", road = "Road", water = "Water/Sewer", other = "Other"
}

public struct ReportType: Codable, Hashable, Sendable, Identifiable {
    public let code: String
    public let name: String
    public let category: Category
    public var id: String { code }

    public static let bundled: [Self] = [
        (Category.code, ["Abandoned or Illegally Parked Vehicle", "Graffiti", "Illegal Dumping",
                         "Snow removal from sidewalk", "Tall Grass or Weeds"]),
        (.park, ["Blocked or Damaged Trail", "Damaged Playground or Equipment", "Damaged Tree",
                 "Irrigation Issue", "Pest or Rodent Issue", "Trash Receptacle Issue"]),
        (.road, ["Damaged or Missing Sign", "Damaged Road", "Damaged Sidewalk", "Damaged Traffic Signal",
                 "Debris on Road", "Pavement Marking Issue", "Pothole", "Snow removal", "Streetlight Out"]),
        (.water, ["Sewer Backup or Overflow", "Sewer Odor", "Storm Drain Clogged", "Water Leak",
                  "Water Pressure Issue"]),
        (.other, ["Other"])
    ].flatMap { category, names in names.map { Self(code: $0, name: $0, category: category) } }
}

enum Catalog {
    private struct Layer: Decodable {
        struct Field: Decodable {
            struct Domain: Decodable { let codedValues: [Code]? }
            let name: String
            let domain: Domain?
        }
        struct Code: Decodable { let name: String; let code: String }
        let fields: [Field]
    }

    private struct Contingencies: Decodable {
        struct Dictionary: Decodable { let domain: String; let entries: [String] }
        struct Definition: Decodable {
            struct Group: Decodable {
                struct Field: Decodable { let name: String }
                struct Pair: Decodable { let types: [Int]; let values: [Int]; let retired: Bool? }
                let fields: [Field]
                let domains: [String: String]
                let contingentValues: [Pair]
            }
            let fieldGroups: [Group]
        }
        let typeCodes: [String]
        let stringDicts: [Dictionary]
        let contingentValuesDefinition: Definition
    }

    static func decode(layer: Data, contingent: Data) throws -> [ReportType] {
        let fields = try JSONDecoder().decode(Layer.self, from: layer).fields
        let metadata = try JSONDecoder().decode(Contingencies.self, from: contingent)
        guard let types = fields.first(where: { $0.name == "reqtype" })?.domain?.codedValues,
              let categories = fields.first(where: { $0.name == "reqcategory" })?.domain?.codedValues,
              let group = metadata.contingentValuesDefinition.fieldGroups.first(where: {
                  Set($0.fields.map(\.name)) == ["reqtype", "reqcategory"]
              }),
              let typeIndex = group.fields.firstIndex(where: { $0.name == "reqtype" }),
              let categoryIndex = group.fields.firstIndex(where: { $0.name == "reqcategory" }),
              let codeIndex = metadata.typeCodes.firstIndex(of: "Code"),
              let typeCodes = metadata.stringDicts.first(where: { $0.domain == group.domains["reqtype"] })?.entries,
              let categoryCodes = metadata.stringDicts.first(where: { $0.domain == group.domains["reqcategory"] })?.entries,
              !types.isEmpty, Set(types.map(\.code)).count == types.count
        else { throw ReporterError.invalidCatalog }

        let allowedCategories = Set(categories.map(\.code))
        var mapping: [String: Set<Category>] = [:]
        for pair in group.contingentValues where pair.retired != true && pair.types == [codeIndex, codeIndex] {
            guard pair.values.count == 2,
                  typeCodes.indices.contains(pair.values[typeIndex]),
                  categoryCodes.indices.contains(pair.values[categoryIndex])
            else { throw ReporterError.invalidCatalog }
            let categoryCode = categoryCodes[pair.values[categoryIndex]]
            guard allowedCategories.contains(categoryCode), let category = Category(rawValue: categoryCode)
            else { throw ReporterError.invalidCatalog }
            mapping[typeCodes[pair.values[typeIndex]], default: []].insert(category)
        }

        let preferred = Dictionary(uniqueKeysWithValues: ReportType.bundled.map { ($0.code, $0.category) })
        return try types.map { type in
            guard let options = mapping[type.code] else { throw ReporterError.invalidCatalog }
            if let category = preferred[type.code], options.contains(category) {
                return ReportType(code: type.code, name: type.name, category: category)
            }
            guard options.count == 1, let category = options.first else { throw ReporterError.invalidCatalog }
            return ReportType(code: type.code, name: type.name, category: category)
        }
    }
}
