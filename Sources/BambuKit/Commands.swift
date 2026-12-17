import Foundation

/// Commands Clawprint sends to the printer on `device/<serial>/request`.
public enum PrinterCommand: Codable, Sendable, Equatable {
    /// Ask for a full report.
    case pushAll
    case setMaterial(MaterialChange)
    case pause
    case resume
    /// Stop (cancel) the print. Destructive: the app asks for Face ID first.
    case stop
    /// Dry one AMS unit. `temperature` in °C (45–65 for AMS 2 Pro, 45–85 for AMS HT),
    /// `hours` 1–24. Works during a print.
    case startDrying(ams: Int, temperature: Int, hours: Int, rotateTray: Bool = false)
    case stopDrying(ams: Int)
    case chamberLight(on: Bool)

    public enum ValidationError: Error, Equatable, CustomStringConvertible {
        case temperatureOutOfRange(Int, ClosedRange<Int>)
        case hoursOutOfRange(Int)
        case invalidMaterial
        case notAnAMS(Int)

        public var description: String {
            switch self {
            case .invalidMaterial: "Choose a supported material and six-digit color."
            case .temperatureOutOfRange(let t, let r): "Drying temperature \(t) °C is outside \(r.lowerBound)–\(r.upperBound) °C for this AMS."
            case .hoursOutOfRange(let h): "Drying time \(h) h is outside 1–24 h."
            case .notAnAMS(let id): "\(id) is not an AMS unit (0–3, or 128–135 for AMS HT)."
            }
        }
    }

    /// The MQTT payload. `sequenceID` comes back in the printer's reply.
    public func payload(sequenceID: String) throws -> JSONValue {
        let seq = JSONValue.string(sequenceID)
        switch self {
        case .setMaterial(let change): return try change.payload(seq)
        case .pushAll:
            return ["pushing": ["sequence_id": seq, "command": "pushall"]]
        case .pause:
            return ["print": ["sequence_id": seq, "command": "pause", "param": ""]]
        case .resume:
            return ["print": ["sequence_id": seq, "command": "resume", "param": ""]]
        case .stop:
            return ["print": ["sequence_id": seq, "command": "stop", "param": ""]]
        case .startDrying(let ams, let temperature, let hours, let rotateTray):
            guard Self.isAMS(ams) else { throw ValidationError.notAnAMS(ams) }
            let range = (ams >= 128 ? AMSUnit.Kind.ht : .pro).dryingTemperatures
            guard range.contains(temperature) else { throw ValidationError.temperatureOutOfRange(temperature, range) }
            guard (1...24).contains(hours) else { throw ValidationError.hoursOutOfRange(hours) }
            return Self.drying(seq: seq, ams: ams, mode: 1, temperature: temperature, hours: hours, rotateTray: rotateTray)
        case .stopDrying(let ams):
            guard Self.isAMS(ams) else { throw ValidationError.notAnAMS(ams) }
            return Self.drying(seq: seq, ams: ams, mode: 0, temperature: 0, hours: 0, rotateTray: false)
        case .chamberLight(let on):
            // The H2C has two chamber lights; this switches the main one, which also
            // lights the camera. (`chamber_light2` is the second.)
            return ["system": [
                "sequence_id": seq, "command": "ledctrl", "led_node": "chamber_light",
                "led_mode": on ? "on" : "off", "led_on_time": 500, "led_off_time": 500,
                "loop_times": 0, "interval_time": 0,
            ]]
        }
    }

    /// AMS 2 Pro units are 0–3, AMS HT 128–135. (254/255 are the external spool, not an AMS.)
    private static func isAMS(_ id: Int) -> Bool { (0...3).contains(id) || (128...135).contains(id) }

    /// The `ams_filament_drying` command as ha-bambulab and Bambu Studio send it.
    /// `cooling_temp` must be at least 45 or the printer ignores a start; a stop sends 0.
    private static func drying(seq: JSONValue, ams: Int, mode: Int, temperature: Int, hours: Int, rotateTray: Bool) -> JSONValue {
        var body: [String: JSONValue] = [:]
        body["sequence_id"] = seq
        body["command"] = .string("ams_filament_drying")
        body["ams_id"] = .number(Double(ams))
        body["temp"] = .number(Double(temperature))
        body["cooling_temp"] = .number(mode == 1 ? 45 : 0)
        body["duration"] = .number(Double(hours))
        body["humidity"] = .number(0)
        body["mode"] = .number(Double(mode))
        body["rotate_tray"] = .bool(rotateTray)
        body["filament"] = .string("")
        body["close_power_conflict"] = .bool(false)
        return .object(["print": .object(body)])
    }
}
