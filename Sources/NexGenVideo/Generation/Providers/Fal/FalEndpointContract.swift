import Foundation

enum FalJSONValue: Decodable, Sendable, Equatable {
    case null
    case bool(Bool)
    case integer(Int)
    case number(Double)
    case string(String)
    case array([FalJSONValue])
    case object([String: FalJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([FalJSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: FalJSONValue].self))
        }
    }

    subscript(key: String) -> FalJSONValue? {
        guard case .object(let object) = self else { return nil }
        return object[key]
    }

    var objectValue: [String: FalJSONValue]? {
        guard case .object(let object) = self else { return nil }
        return object
    }

    var arrayValue: [FalJSONValue]? {
        guard case .array(let array) = self else { return nil }
        return array
    }

    var stringValue: String? {
        guard case .string(let string) = self else { return nil }
        return string
    }

    var doubleValue: Double? {
        switch self {
        case .integer(let value): return Double(value)
        case .number(let value): return value
        default: return nil
        }
    }

    var intValue: Int? {
        switch self {
        case .integer(let value): return value
        case .number(let value): return FalJSONScalar.exactInt(value)
        default: return nil
        }
    }

    var scalar: FalJSONScalar? {
        switch self {
        case .bool(let value): return .bool(value)
        case .integer(let value): return .integer(value)
        case .number(let value): return .number(value)
        case .string(let value): return .string(value)
        case .null, .array, .object: return nil
        }
    }
}

enum FalJSONScalar: Codable, Sendable, Equatable {
    case string(String)
    case integer(Int)
    case number(Double)
    case bool(Bool)

    // Schema enums compare textually: 5, 5.0 and "5" all read as "5".
    var text: String {
        switch self {
        case .string(let value): return value
        case .integer(let value): return String(value)
        case .number(let value): return Self.exactInt(value).map { String($0) } ?? String(value)
        case .bool(let value): return value ? "true" : "false"
        }
    }

    static func exactInt(_ value: Double) -> Int? {
        guard value.isFinite, value.rounded() == value, abs(value) < 1e15 else { return nil }
        return Int(value)
    }
}

enum FalSchemaValueType: String, Codable, Sendable {
    case string, integer, number, boolean, array, object
}

struct FalSchemaProperty: Codable, Sendable, Equatable {
    var types: [FalSchemaValueType]
    var enumValues: [String]
    var defaultValue: FalJSONScalar?
    var minimum: Double?
    var maximum: Double?
    var itemType: FalSchemaValueType?
    var minItems: Int?
    var maxItems: Int?
    var nullable: Bool
    var objectPropertyNames: [String]

    func accepts(_ type: FalSchemaValueType) -> Bool {
        types.isEmpty || types.contains(type)
    }
}

struct FalInputSchema: Codable, Sendable, Equatable {
    var properties: [String: FalSchemaProperty]
    var required: [String]
}

enum FalOutputMedia: Codable, Sendable, Equatable {
    case video(key: String)
    case image(key: String)
    case images(key: String)
    case audio(key: String)

    var key: String {
        switch self {
        case .video(let key), .image(let key), .images(let key), .audio(let key): key
        }
    }
}

enum FalEndpointStatus: String, Codable, Sendable {
    case active, deprecated, unknown
}

enum FalEndpointContractError: Error, Equatable, Sendable {
    case notAnObject
    case missingEndpointID
    case missingOpenAPI(endpointID: String)
    case inputSchemaNotFound(endpointID: String)
}

struct FalFindResponse: Sendable {
    let contracts: [FalEndpointContract]
    let failures: [String: FalEndpointContractError]
}

struct FalEndpointContract: Codable, Sendable, Equatable {
    struct Metadata: Codable, Sendable, Equatable {
        var displayName: String
        var category: String?
        var groupKey: String?
        var groupLabel: String?
        var status: FalEndpointStatus
        var retiresAt: String?
        var replacement: String?
        var releaseDate: String?
        var updatedAt: String?
        var tags: [String]
        var licenseType: String?
        var kind: String?
    }

    var endpointID: String
    var metadata: Metadata
    var input: FalInputSchema
    var output: FalOutputMedia?

    init(endpointID: String, metadata: Metadata, input: FalInputSchema, output: FalOutputMedia?) {
        self.endpointID = endpointID
        self.metadata = metadata
        self.input = input
        self.output = output
    }

    init(jsonData: Data) throws {
        try self.init(modelObject: JSONDecoder().decode(FalJSONValue.self, from: jsonData))
    }

    init(modelObject: FalJSONValue) throws {
        guard let object = modelObject.objectValue else { throw FalEndpointContractError.notAnObject }
        guard let endpointID = object["endpoint_id"]?.stringValue, !endpointID.isEmpty else {
            throw FalEndpointContractError.missingEndpointID
        }
        let meta = object["metadata"]?.objectValue ?? [:]
        let group = meta["group"]?.objectValue
        let displayName = meta["display_name"]?.stringValue ?? ""
        let metadata = Metadata(
            displayName: displayName.isEmpty ? endpointID : displayName,
            category: meta["category"]?.stringValue,
            groupKey: group?["key"]?.stringValue,
            groupLabel: group?["label"]?.stringValue,
            status: FalEndpointStatus(rawValue: meta["status"]?.stringValue ?? "") ?? .unknown,
            retiresAt: object["retires_at"]?.stringValue,
            replacement: object["replacement"]?.stringValue,
            releaseDate: meta["date"]?.stringValue,
            updatedAt: meta["updated_at"]?.stringValue,
            tags: meta["tags"]?.arrayValue?.compactMap(\.stringValue) ?? [],
            licenseType: meta["license_type"]?.stringValue,
            kind: meta["kind"]?.stringValue
        )
        guard let openapi = object["openapi"]?.objectValue else {
            throw FalEndpointContractError.missingOpenAPI(endpointID: endpointID)
        }
        let schemas = openapi["components"]?["schemas"]?.objectValue ?? [:]
        let paths = openapi["paths"]?.objectValue ?? [:]
        let resolver = FalSchemaResolver(schemas: schemas)
        guard let inputNode = Self.operationSchema(
            endpointID: endpointID, paths: paths, method: "post", pathSuffix: nil
        ) ?? Self.rootComponent(suffix: "Input", schemas: schemas) else {
            throw FalEndpointContractError.inputSchemaNotFound(endpointID: endpointID)
        }
        let root = resolver.resolve(inputNode)
        self.init(
            endpointID: endpointID,
            metadata: metadata,
            input: FalInputSchema(
                properties: root.properties.mapValues(resolver.property),
                required: root.required
            ),
            output: (Self.operationSchema(
                endpointID: endpointID, paths: paths, method: "get", pathSuffix: "/requests/{request_id}"
            ) ?? Self.rootComponent(suffix: "Output", schemas: schemas))
                .flatMap { Self.outputMedia($0, resolver: resolver) }
        )
    }

    static func parseFindResponse(_ data: Data) throws -> FalFindResponse {
        let document = try JSONDecoder().decode(FalJSONValue.self, from: data)
        var contracts: [FalEndpointContract] = []
        var failures: [String: FalEndpointContractError] = [:]
        for (index, model) in (document["models"]?.arrayValue ?? []).enumerated() {
            do {
                contracts.append(try FalEndpointContract(modelObject: model))
            } catch let error as FalEndpointContractError {
                failures[model["endpoint_id"]?.stringValue ?? "#\(index)"] = error
            }
        }
        return FalFindResponse(contracts: contracts, failures: failures)
    }

    private static func operationSchema(
        endpointID: String,
        paths: [String: FalJSONValue],
        method: String,
        pathSuffix: String?
    ) -> FalJSONValue? {
        var candidates: [(path: String, schema: FalJSONValue)] = []
        for (path, item) in paths {
            if let pathSuffix, !path.hasSuffix(pathSuffix) { continue }
            let operation = item[method]
            let schema = pathSuffix == nil
                ? operation?["requestBody"]?["content"]?["application/json"]?["schema"]
                : operation?["responses"]?["200"]?["content"]?["application/json"]?["schema"]
            if let schema { candidates.append((path: path, schema: schema)) }
        }
        let exactPath = "/" + endpointID + (pathSuffix ?? "")
        if let exact = candidates.first(where: { $0.path == exactPath }) { return exact.schema }
        return candidates.count == 1 ? candidates[0].schema : nil
    }

    private static func rootComponent(suffix: String, schemas: [String: FalJSONValue]) -> FalJSONValue? {
        var referenced = Set<String>()
        for schema in schemas.values { collectReferences(in: schema, into: &referenced) }
        let roots = schemas.keys.filter { $0.hasSuffix(suffix) && !referenced.contains($0) }
        guard roots.count == 1, let name = roots.first else { return nil }
        return .object(["$ref": .string(FalSchemaResolver.componentPrefix + name)])
    }

    private static func collectReferences(in value: FalJSONValue, into names: inout Set<String>) {
        switch value {
        case .object(let object):
            for (key, child) in object {
                if key == "$ref", let name = child.stringValue.flatMap(FalSchemaResolver.componentName) {
                    names.insert(name)
                } else {
                    collectReferences(in: child, into: &names)
                }
            }
        case .array(let array):
            for child in array { collectReferences(in: child, into: &names) }
        case .null, .bool, .integer, .number, .string:
            break
        }
    }

    private static let preferredOutputKeys = ["video", "images", "image", "audio", "audio_file", "audio_url"]

    private static func outputMedia(_ node: FalJSONValue, resolver: FalSchemaResolver) -> FalOutputMedia? {
        let root = resolver.resolve(node)
        let optional = root.properties.keys.filter { !root.required.contains($0) }.sorted()
        let keys = root.required.filter { root.properties[$0] != nil } + optional
        let found = keys.compactMap { key -> FalOutputMedia? in
            guard let property = root.properties[key] else { return nil }
            return media(key: key, node: resolver.resolve(property), resolver: resolver)
        }
        for key in preferredOutputKeys {
            if let media = found.first(where: { $0.key == key }) { return media }
        }
        return found.first
    }

    private static func media(
        key: String,
        node: FalSchemaResolver.Node,
        resolver: FalSchemaResolver
    ) -> FalOutputMedia? {
        let name = key.lowercased()
        if node.isFile {
            if name.contains("video") { return .video(key: key) }
            if name.contains("audio") { return .audio(key: key) }
            if name.contains("image") { return .image(key: key) }
            return nil
        }
        if node.types.contains(.array), let item = node.items, resolver.resolve(item).isFile,
           name.contains("image") {
            return .images(key: key)
        }
        return nil
    }
}

struct FalSchemaResolver {
    static let componentPrefix = "#/components/schemas/"

    struct Node {
        var types: [FalSchemaValueType] = []
        var enumValues: [String] = []
        var enumTypes: [FalSchemaValueType] = []
        var defaultValue: FalJSONScalar?
        var minimum: Double?
        var maximum: Double?
        var minItems: Int?
        var maxItems: Int?
        var nullable = false
        var properties: [String: FalJSONValue] = [:]
        var required: [String] = []
        var items: FalJSONValue?

        var isFile: Bool { properties["url"] != nil }

        mutating func addType(_ name: String) {
            if name == "null" {
                nullable = true
            } else if let type = FalSchemaValueType(rawValue: name), !types.contains(type) {
                types.append(type)
            }
        }

        mutating func absorb(_ other: Node) {
            for type in other.types where !types.contains(type) { types.append(type) }
            for value in other.enumValues where !enumValues.contains(value) { enumValues.append(value) }
            for type in other.enumTypes where !enumTypes.contains(type) { enumTypes.append(type) }
            defaultValue = defaultValue ?? other.defaultValue
            minimum = minimum ?? other.minimum
            maximum = maximum ?? other.maximum
            minItems = minItems ?? other.minItems
            maxItems = maxItems ?? other.maxItems
            nullable = nullable || other.nullable
            properties.merge(other.properties) { current, _ in current }
            for key in other.required where !required.contains(key) { required.append(key) }
            items = items ?? other.items
        }
    }

    let schemas: [String: FalJSONValue]

    static func componentName(_ reference: String) -> String? {
        guard reference.hasPrefix(componentPrefix) else { return nil }
        let name = String(reference.dropFirst(componentPrefix.count))
        return name.isEmpty ? nil : name
    }

    func resolve(_ value: FalJSONValue) -> Node {
        var node = resolve(value, visiting: [], depth: 0)
        if node.types.isEmpty { node.types = node.enumTypes }
        return node
    }

    func property(_ value: FalJSONValue) -> FalSchemaProperty {
        let node = resolve(value)
        return FalSchemaProperty(
            types: node.types,
            enumValues: node.enumValues,
            defaultValue: node.defaultValue,
            minimum: node.minimum,
            maximum: node.maximum,
            itemType: node.items.flatMap { resolve($0).types.first },
            minItems: node.minItems,
            maxItems: node.maxItems,
            nullable: node.nullable,
            objectPropertyNames: node.properties.keys.sorted()
        )
    }

    private func resolve(_ value: FalJSONValue, visiting: Set<String>, depth: Int) -> Node {
        var node = Node()
        guard depth < 32, let object = value.objectValue else { return node }
        switch object["type"] {
        case .string(let name)?:
            node.addType(name)
        case .array(let names)?:
            for case .string(let name) in names { node.addType(name) }
        default:
            break
        }
        let enumerated = (object["enum"]?.arrayValue ?? []) + (object["const"].map { [$0] } ?? [])
        for entry in enumerated {
            switch entry {
            case .null:
                node.nullable = true
            case .string, .integer, .number, .bool:
                guard let scalar = entry.scalar else { continue }
                if !node.enumValues.contains(scalar.text) { node.enumValues.append(scalar.text) }
                let type: FalSchemaValueType = switch scalar {
                case .string: .string
                case .integer: .integer
                case .number: .number
                case .bool: .boolean
                }
                if !node.enumTypes.contains(type) { node.enumTypes.append(type) }
            case .array, .object:
                continue
            }
        }
        node.defaultValue = object["default"]?.scalar
        node.minimum = object["minimum"]?.doubleValue
        node.maximum = object["maximum"]?.doubleValue
        node.minItems = object["minItems"]?.intValue
        node.maxItems = object["maxItems"]?.intValue
        node.properties = object["properties"]?.objectValue ?? [:]
        node.required = object["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
        node.items = object["items"]
        if let name = object["$ref"]?.stringValue.flatMap(Self.componentName),
           !visiting.contains(name),
           let target = schemas[name] {
            node.absorb(resolve(target, visiting: visiting.union([name]), depth: depth + 1))
        }
        for composition in ["allOf", "anyOf", "oneOf"] {
            for branch in object[composition]?.arrayValue ?? [] {
                node.absorb(resolve(branch, visiting: visiting, depth: depth + 1))
            }
        }
        return node
    }
}
