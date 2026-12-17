import Foundation

public struct MaterialProfile: Sendable, Identifiable, Decodable {
    public let id: String
    public let name: String
    public let type: String
    public let settingID: String?
    public var selectable: Bool { name.hasPrefix("Generic ") || settingID != nil }
    public let low: Int
    public let high: Int
    public static let all: [Self] = catalog("material-profiles")
    public static func find(_ id: String?) -> Self? { all.first { $0.id == id } }
}

private func catalog<T: Decodable>(_ name: String) -> T where T: RangeReplaceableCollection {
    guard let url = Bundle.module.url(forResource: name, withExtension: "json"),
          let data = try? Data(contentsOf: url), let result = try? JSONDecoder().decode(T.self, from: data) else { return T() }
    return result
}

public struct BambuVariant: Sendable, Decodable {
    public let code: String
    public let material: String
    public let color: String
    public let sku: String
    private static let all: [Self] = catalog("bambu-variants")
    public static func find(_ code: String?) -> Self? { all.first { $0.code == code } }
}

extension Tray {
    public var variant: BambuVariant? { tagged == true ? BambuVariant.find(variantID) : nil }
    public var profileName: String {
        variant?.material ?? MaterialProfile.find(profileID)?.name ?? name.flatMap { $0.isEmpty ? nil : $0 } ?? type ?? "Filament"
    }
    public var canConfigure: Bool { occupied == true && tagged == false && remainPercent == nil }
}

public struct MaterialChange: Codable, Sendable, Equatable {
    public let unit: Int
    public let bay: Int
    public let previousProfile: String?
    public let previousColor: String?
    public let profile: String
    public let color: String

    public init(unit: Int, tray: Tray, profile: String, color: String) {
        self.unit = unit
        bay = tray.id
        previousProfile = tray.profileID
        previousColor = tray.color
        self.profile = profile
        self.color = color
    }

    public var key: String { Filament.key(unit, bay) }

    public func confirmed(_ tray: Tray) -> Bool {
        tray.canConfigure && tray.id == bay && tray.profileID == profile &&
            tray.type == MaterialProfile.find(profile)?.type && tray.color?.uppercased() == color
    }

    public func refusal(_ printer: PrinterSnapshot?) -> String? {
        guard let printer, [.idle, .finish].contains(printer.gcodeState) else { return "Wait until the printer is idle." }
        guard let u = printer.ams.first(where: { $0.id == unit }),
              let t = u.trays.first(where: { $0.id == bay }), t.canConfigure,
              t.profileID == previousProfile, t.color == previousColor else {
            return "This bay changed or has a tagged spool. Reopen its details."
        }
        guard !confirmed(t) else { return "This setting already matches the printer." }
        return nil
    }

    func payload(_ sequence: JSONValue) throws -> JSONValue {
        guard ((0...3).contains(unit) && (0...3).contains(bay)) || ((128...135).contains(unit) && bay == 0),
              let p = MaterialProfile.find(profile), p.selectable || previousProfile == profile,
              color.utf8.count == 8, color.hasSuffix("FF"), color.allSatisfy({ "0123456789ABCDEF".contains($0) })
        else { throw PrinterCommand.ValidationError.invalidMaterial }
        let slot = JSONValue.number(Double(bay))
        return ["print": ["sequence_id": sequence, "command": "ams_filament_setting",
            "ams_id": .number(Double(unit)), "slot_id": slot, "tray_id": slot,
            "tray_info_idx": .string(profile), "setting_id": .string(p.settingID ?? ""), "tray_color": .string(color),
            "tray_type": .string(p.type), "nozzle_temp_min": .number(Double(p.low)),
            "nozzle_temp_max": .number(Double(p.high))]]
    }
}
