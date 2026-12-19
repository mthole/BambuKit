import Foundation

public struct AMSUnit: Codable, Sendable, Equatable, Identifiable {
    /// 0–3 for AMS 2 Pro (and older AMS), 128+ for AMS HT.
    public var id: Int
    /// 1 (dry) to 5 (wet), the printer's `humidity`.
    public var humidityIndex: Int?
    /// Relative humidity in %, the printer's `humidity_raw`.
    public var humidityPercent: Int?
    public var temperature: Double?
    public var drying: Drying?
    /// Nil for older serialized snapshots. Ordinary AMS and AMS Lite units have no dryer.
    public var supportsDrying: Bool?
    public var trays: [Tray]

    public var kind: Kind { id >= 128 ? .ht : .pro }

    /// "AMS 1", "AMS 2", "AMS HT" (more than one HT gets "AMS HT 2" and up).
    public var displayName: String {
        kind == .ht ? (id == 128 ? "AMS HT" : "AMS HT \(id - 127)") : "AMS \(id + 1)"
    }

    public enum Kind: String, Codable, Sendable {
        /// AMS 2 Pro: four trays, dries at 45–65 °C.
        case pro
        /// AMS HT: one tray, dries at 45–85 °C.
        case ht

        public var dryingTemperatures: ClosedRange<Int> { self == .ht ? 45...85 : 45...65 }
    }

    public struct Drying: Codable, Sendable, Equatable {
        public var minutesLeft: Int
        public var temperature: Int?
        public var hours: Int?
    }
}

public struct Tray: Codable, Sendable, Equatable, Identifiable {
    public var id: Int
    /// "PLA", "PETG-CF". Nil for an empty tray.
    public var type: String?
    /// "PLA Matte", "PLA Sparkle". Empty for a spool without a Bambu RFID tag.
    public var name: String?
    /// RRGGBBAA, e.g. "61C680FF".
    public var color: String?
    /// Percent left on the spool, nil when unknown (the printer reports -1).
    public var remainPercent: Int?
    /// Rated net mass from the tag. Unlabelled spools need a measured capacity.
    public var capacityGrams: Int?
    /// Whether a spool is in the tray, from the AMS's `tray_exist_bits`. A spool without a Bambu
    /// RFID tag is present but has no `type` until someone sets it on the printer.
    public var occupied: Bool?
    public var profileID: String?
    public var variantID: String?
    public var tagged: Bool?
    /// Values supplied by the AMS. Zero indicates no usable preset.
    public var dryingDegrees: Int?
    public var dryingHours: Int?

    public var isEmpty: Bool { occupied.map { !$0 } ?? (type == nil) }
}

extension AMSUnit {
    // Bambu Studio reads bit 5 of fun2 for remote drying. This hex field
    // can grow beyond a machine word. Omission is common on older printers.
    static func remoteDrying(_ flags: JSONValue?) -> Bool? {
        guard let flags else { return nil }
        guard case .string(let hex) = flags, hex.utf8.count >= 2,
              hex.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let low = UInt8(hex.suffix(2), radix: 16) else { return false }
        return low & 0x20 != 0
    }

    // DevFilaSystem::ParseAmsInfo uses bits 0–3 for the model (3 is
    // AMS 2 Pro) and 4–7 for its dryer state. A fresh idle H2C has no
    // previous preset. Never infer a heater from -1, a tray count or RH.
    private static func idleDryer(_ unit: JSONValue, ht: Bool, remote: Bool?, hasPreset: Bool) -> Bool {
        guard remote != false else { return false }
        if let time = unit["dry_time"], time.int != 0 { return false }
        if let reasons = unit["dry_sf_reason"], reasons.array?.isEmpty != true { return false }

        // Retain legacy HT addresses and valid presets only where there
        // is no explicit conflicting model, state or firmware restriction.
        guard let info = unit["info"] else { return ht || hasPreset }
        guard case .string(let word) = info, word.utf8.count == 8,
              word.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let packed = info.hex, packed & 0xff == (ht ? 0x04 : 0x03)
        else { return false }
        if ht || hasPreset { return true }
        return remote == true && unit["dry_time"]?.int == 0 && unit["dry_sf_reason"]?.array?.isEmpty == true
            && unit["dry_setting"]?["dry_temperature"]?.int == -1
            && unit["dry_setting"]?["dry_duration"]?.int == -1
    }

    /// `existBits` is the parent `ams.tray_exist_bits`: bit `id * 4 + tray` for AMS 2 Pro units,
    /// bit `16 + (id - 128)` for AMS HT (the fixture's "100ff": eight Pro trays and the HT).
    init?(json: JSONValue, existBits: UInt64?, remoteDrying: Bool?) {
        guard let id = json["id"]?.int else { return nil }
        self.id = id
        humidityIndex = json["humidity"]?.int.flatMap { (1...5).contains($0) ? $0 : nil }
        humidityPercent = json["humidity_raw"]?.int.flatMap { (1...100).contains($0) ? $0 : nil }
        temperature = json["temp"]?.double.flatMap { $0 > 0 && $0 <= 150 ? $0 : nil }
        // Some non-heated units send empty presets and sentinel values.
        let ht = (128...135).contains(id)
        let range = (ht ? Kind.ht : .pro).dryingTemperatures
        let preset = json["dry_setting"]?["dry_temperature"]?.int.flatMap { range.contains($0) ? $0 : nil }
        let hours = json["dry_setting"]?["dry_duration"]?.int.flatMap { (1...24).contains($0) ? $0 : nil }
        let minutes = json["dry_time"]?.int.flatMap { (1...1440).contains($0) ? $0 : nil }
        // An ongoing cycle must still be visible and stoppable.
        supportsDrying = (ht || (0...3).contains(id)) && (minutes != nil ||
            Self.idleDryer(json, ht: ht, remote: remoteDrying, hasPreset: preset != nil && hours != nil))
        if let minutes, supportsDrying == true {
            drying = Drying(minutesLeft: minutes, temperature: preset, hours: hours)
        }
        trays = (json["tray"]?.array ?? []).compactMap(Tray.init(json:)).sorted { $0.id < $1.id }
        if let bits = existBits {
            for i in trays.indices {
                let tray = trays[i].id
                let bit: Int? = switch id {
                case 0...3 where (0...3).contains(tray): id * 4 + tray
                case 128...135: 16 + (id - 128)
                default: nil
                }
                if let bit { trays[i].occupied = bits & (UInt64(1) << UInt64(bit)) != 0 }
            }
        }
    }
}

extension Tray {
    init?(json: JSONValue) {
        guard let id = json["id"]?.int else { return nil }
        self.id = id
        let type = json["tray_type"]?.string ?? ""
        self.type = type.isEmpty ? nil : type
        dryingDegrees = json["drying_temp"]?.int
        dryingHours = json["drying_time"]?.int
        name = json["tray_sub_brands"]?.string
        profileID = json["tray_info_idx"]?.string
        variantID = json["tray_id_name"]?.string
        if let uid = json["tag_uid"]?.string, let uuid = json["tray_uuid"]?.string,
           uid.count == 16, uuid.count == 32 {
            tagged = (uid + uuid).contains { $0 != "0" } || !(variantID ?? "").isEmpty
        }
        color = json["tray_color"]?.string
        if let remain = json["remain"]?.int, (0...100).contains(remain) { remainPercent = remain }
        if tagged == true, let grams = json["tray_weight"]?.int, (1...5000).contains(grams) {
            capacityGrams = grams
        }
    }
}
