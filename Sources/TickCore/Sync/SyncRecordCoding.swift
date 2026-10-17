import Foundation

/// A record's JSON form, a task's or a page's, shared by the database's `sync_record`
/// table and the snapshot each Mac writes:
///
/// ```
/// {"deletion":{"count":0,"device":"9f2c…","value":true,"wall":1791234567123},
///  "fields":{"title":{"count":2,"device":"9f2c…","value":"buy milk","wall":1791234560001}}}
/// ```
///
/// Decoding checks every value against its field, exactly as reading a line does, so a
/// damaged record can never win a field with a value Tick cannot show.
extension SubjectRecord: Codable {
    private enum CodingKeys: String, CodingKey {
        case fields, deletion
    }

    /// A field name the decoder does not know.
    struct FieldKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }

        init(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue: Int) {
            nil
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var fields: [Field: Stamped<SyncValue>] = [:]
        let fieldContainer = try container.nestedContainer(keyedBy: FieldKey.self, forKey: .fields)
        for key in fieldContainer.allKeys {
            guard let field = Field(rawValue: key.stringValue) else {
                throw DecodingError.dataCorruptedError(
                    forKey: key, in: fieldContainer, debugDescription: "unknown field \(key.stringValue)")
            }
            let stamped = try fieldContainer.decode(StampedValue<SyncValue>.self, forKey: key)
            guard field.accepts(stamped.value) else {
                throw DecodingError.dataCorruptedError(
                    forKey: key, in: fieldContainer, debugDescription: "\(field.rawValue) cannot hold \(stamped.value)")
            }
            fields[field] = Stamped(stamped.value, stamp: stamped.stamp)
        }
        let deletion = try container.decodeIfPresent(StampedValue<Bool>.self, forKey: .deletion)
        self.init(fields: fields, deletion: deletion.map { Stamped($0.value, stamp: $0.stamp) })
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        var fieldContainer = container.nestedContainer(keyedBy: FieldKey.self, forKey: .fields)
        for field in Field.allCases {
            guard let stamped = fields[field] else { continue }
            try fieldContainer.encode(StampedValue(stamped), forKey: FieldKey(stringValue: field.rawValue))
        }
        if let deletion {
            try container.encode(StampedValue(deletion), forKey: .deletion)
        }
    }
}

/// A stamped value with the stamp spread into its own keys.
private struct StampedValue<Value: Codable & Hashable & Sendable>: Codable {
    var value: Value
    var wall: Int64
    var count: Int64
    var device: String

    init(_ stamped: Stamped<Value>) {
        value = stamped.value
        wall = stamped.stamp.wall
        count = stamped.stamp.counter
        device = stamped.stamp.device.rawValue
    }

    var stamp: SyncStamp {
        SyncStamp(wall: wall, counter: count, device: SyncDeviceID(rawValue: device))
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = try container.decode(Value.self, forKey: .value)
        wall = try container.decode(Int64.self, forKey: .wall)
        count = try container.decode(Int64.self, forKey: .count)
        device = try container.decode(String.self, forKey: .device)
        guard wall >= 0, count >= 0, !device.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .wall, in: container, debugDescription: "stamp out of range")
        }
    }

    private enum CodingKeys: String, CodingKey {
        case value, wall, count, device
    }
}

/// The JSON coders every sync file and table uses: keys sorted, so equal values are equal
/// bytes, and slashes left alone, so links in notes stay readable.
enum SyncJSON {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    static let decoder = JSONDecoder()
}
