import Foundation

/// The printer's current state, built up from the reports it sends on `device/<serial>/report`.
///
/// Feed every MQTT message to `apply(_:)`; read `snapshot` for the typed view. Only
/// `push_status` reports change the state: command replies (`pause`, `ams_filament_drying` and
/// the like) come back on the same topic and are returned by `apply` for whoever is waiting.
public struct PrinterState: Sendable {
    /// The merged `print` object of every push_status report so far.
    public private(set) var raw: JSONValue = .object([:])
    public private(set) var reportCount = 0

    public init() {}

    public enum Message: Sendable, Equatable {
        /// A status report, merged into the state.
        case status
        /// A reply to a command: its `command`, `sequence_id` and `result` if the printer gave one.
        case reply(command: String, sequenceID: String?, result: String?, reason: String?)
        case other
    }

    /// Some single-nozzle firmware omits the msg marker. Only an unmarked
    /// status with a complete set of core readings may replace the baseline.
    /// A marked delta must always merge, even when it contains all four keys.
    public static func isFullReport(_ body: JSONValue) -> Bool {
        if let marker = body["msg"] { return marker.int == 0 }
        guard body["gcode_state"]?.string?.isEmpty == false,
              let nozzle = body["nozzle_temper"]?.double, (-40...600).contains(nozzle),
              let bed = body["bed_temper"]?.double, (-40...200).contains(bed),
              let progress = body["mc_percent"]?.int, (0...100).contains(progress) else { return false }
        return true
    }

    @discardableResult
    public mutating func apply(_ message: JSONValue) -> Message {
        for key in ["print", "system", "info", "pushing"] {
            guard let body = message[key] else { continue }
            let command = body["command"]?.string ?? ""
            if key == "print", command == "push_status" {
                // msg 0 is a whole report and replaces the state; msg 1 is a change to merge.
                raw = Self.isFullReport(body) ? body : raw.merging(body)
                reportCount += 1
                return .status
            }
            return .reply(
                command: command,
                sequenceID: body["sequence_id"]?.string,
                result: body["result"]?.string,
                reason: body["reason"]?.string
            )
        }
        return .other
    }

    @discardableResult
    public mutating func apply(data: Data) throws -> Message {
        try apply(JSONValue(data: data))
    }

    public var snapshot: PrinterSnapshot { PrinterSnapshot(report: raw) }
}

extension PrinterSnapshot {
    /// Reads a merged `print` report.
    public init(report p: JSONValue) {
        doorOpen = p["stat"]?.hex.map { $0 & (1 << 23) != 0 }
        plateIndex = p["plate_idx"]?.int.flatMap { (1...256).contains($0) ? $0 : nil }
        skippedObjects = p["s_obj"]?.array.map { !$0.isEmpty }
        jobFile = p["subtask_name"]?.string
        if let mapping = p["mapping"]?.array, (1...64).contains(mapping.count) {
            // Never compactMap: holes must not shift the other spool assignments.
            filamentSlots = mapping.map { slot -> TraySlot? in
                guard let value = slot.int, let bay = TraySlot(packed: value),
                      ((0...3).contains(bay.ams) && (0...3).contains(bay.tray)) ||
                      ((128...135).contains(bay.ams) && bay.tray == 0) else { return nil }
                return bay
            }
        }
        gcodeState = GcodeState(p["gcode_state"]?.string)

        if let name = p["subtask_name"]?.string, !name.isEmpty {
            var n = name
            for suffix in [".gcode.3mf", ".3mf", ".gcode"] where n.lowercased().hasSuffix(suffix) {
                n.removeLast(suffix.count)
                break
            }
            jobName = n
        }
        if let id = p["task_id"]?.string, !id.isEmpty, id != "0" { taskID = id }
        percent = p["mc_percent"]?.int ?? p["percent"]?.int
        layer = p["layer_num"]?.int ?? p["3D"]?["layer_num"]?.int
        totalLayers = p["total_layer_num"]?.int ?? p["3D"]?["total_layer_num"]?.int
        remainingMinutes = p["mc_remaining_time"]?.int ?? p["remain_time"]?.int
        stage = p["stg_cur"]?.int.map(Stage.init(id:))

        if let code = p["print_error"]?.int.flatMap(UInt32.init(exactly:)), code != 0 {
            printError = PrintError(code: code)
        }
        hms = (p["hms"]?.array ?? []).compactMap { entry in
            guard let attr = entry["attr"]?.int.flatMap(UInt32.init(exactly:)),
                  let code = entry["code"]?.int.flatMap(UInt32.init(exactly:)) else { return nil }
            return HMSEntry(attr: attr, code: code)
        }

        func target(_ key: String, max: Double) -> Double {
            guard let t = p[key]?.double, (0...max).contains(t) else { return 0 }
            return t
        }
        let device = p["device"]
        if let packed = device?["bed"]?["info"]?["temp"]?.int ?? device?["bed_temp"]?.int {
            bed = Temperature(packed: packed)
        } else if let current = p["bed_temper"]?.double, (-40...200).contains(current) {
            bed = Temperature(current: current, target: target("bed_target_temper", max: 200))
        }
        if let packed = device?["ctc"]?["info"]?["temp"]?.int {
            chamber = Temperature(packed: packed)
        } else if let current = p["chamber_temper"]?.double, (0...150).contains(current), current > 0 {
            // Some open-frame machines send a placeholder zero even without a sensor.
            chamber = Temperature(current: current, target: target("chamber_target_temper", max: 150))
        }

        extruders = (device?["extruder"]?["info"]?.array ?? []).compactMap { e in
            guard let id = e["id"]?.int else { return nil }
            return Extruder(
                id: id,
                temperature: e["temp"]?.int.map(Temperature.init(packed:)),
                // Bit 1 of `info` is the extruder's filament sensor (ha-bambulab, checked
                // against the H2C on 2026-12-16: right empty, left loaded).
                hasFilament: e["info"]?.int.map { $0 & 0x2 != 0 },
                source: e["snow"]?.int.flatMap(TraySlot.init(packed:))
            )
        }.sorted { $0.id < $1.id }
        if let state = device?["extruder"]?["state"]?.int {
            // Bits 4–7; 15 while switching, which leaves it unknown.
            let index = (state >> 4) & 0xF
            if index <= 1, extruders.contains(where: { $0.id == index }) { activeExtruderID = index }
        }

        let existBits = p["ams"]?["tray_exist_bits"]?.hex
        let remoteDrying = AMSUnit.remoteDrying(p["fun2"])
        ams = (p["ams"]?["ams"]?.array ?? [])
            .compactMap { AMSUnit(json: $0, existBits: existBits, remoteDrying: remoteDrying) }
            .sorted { $0.id < $1.id }

        // X1, P1 and A1 reports use one decimal nozzle reading and a global
        // tray number. Never manufacture a second nozzle or a runout sensor.
        if device?["extruder"] == nil, p["gcode_state"]?.string?.isEmpty == false,
           let current = p["nozzle_temper"]?.double, (-40...600).contains(current) {
            let temperature = Temperature(current: current, target: target("nozzle_target_temper", max: 600))
            extruders = [Extruder(id: 0, temperature: temperature, hasFilament: nil, source: nil)]
        }
        if extruders.count == 1 {
            let only = extruders[0]
            if device?["extruder"]?["state"] == nil { activeExtruderID = only.id }
            if device?["extruder"]?["info"]?.array?.first?["snow"] == nil,
               let n = p["ams"]?["tray_now"]?.int, (0..<16).contains(n),
               ams.first(where: { $0.id == n / 4 })?.trays.contains(where: {
                   $0.id == n % 4 && !$0.isEmpty
               }) == true {
                extruders[0].source = TraySlot(ams: n / 4, tray: n % 4)
            }
        }

        chamberLightOn = p["lights_report"]?.array?
            .first { $0["node"]?.string == "chamber_light" }?["mode"]?.string
            .map { $0 == "on" }
        speedLevel = p["spd_lvl"]?.int

        if let url = p["ipcam"]?["rtsp_url"]?.string, !url.isEmpty, url != "disable" {
            // The printer reports it without credentials; strip any anyway.
            if var c = URLComponents(string: url) {
                c.user = nil
                c.password = nil
                cameraURL = c.string
            }
        }
    }
}
