import Foundation

/// What the printer is doing, read from its merged report. This is what the service sends to the
/// app (`GET /v1/state`, the live WebSocket) and what the event engine compares, so both sides
/// share one reading of the printer's fields.
public struct PrinterSnapshot: Codable, Sendable, Equatable {
    public var gcodeState: GcodeState
    /// File name of the job without `.gcode.3mf`, or nil when idle with no file.
    public var jobName: String?
    /// The printer's id for the current job (`task_id`), nil when it reports none or "0".
    /// Tells two jobs apart when the service missed the gap between them.
    public var taskID: String?
    /// Partial plates no longer match the original slicer's usage estimate.
    public var skippedObjects: Bool?

    /// Optional context from the report observer. A raw MQTT snapshot alone can't
    /// distinguish a transient empty sensor or a previous job's retained error.
    public var activityHints: PrintActivityHints?

    /// Stage 6 confirms a runout even on reports that lack a fault code.
    /// Ignore stale stage values while running or if the printer names a different fault.
    var stageReportsRunout: Bool {
        gcodeState == .pause && stage?.id == 6 && printError == nil
    }

    public var reportedRunout: Bool {
        stageReportsRunout || printError?.isFilamentRunout == true || hms.contains(where: \.isFilamentRunout)
    }
    public var percent: Int?
    public var layer: Int?
    public var totalLayers: Int?
    public var remainingMinutes: Int?
    public var stage: Stage?
    /// The printer's `print_error`, nil when 0.
    public var printError: PrintError?
    public var hms: [HMSEntry]
    public var bed: Temperature?
    public var chamber: Temperature?
    public var extruders: [Extruder]
    /// Index into `extruders` by id: 0 is the right nozzle, 1 the left.
    public var activeExtruderID: Int?
    public var ams: [AMSUnit]
    public var chamberLightOn: Bool?
    /// `spd_lvl`: 1 silent, 2 standard, 3 sport, 4 ludicrous.
    public var speedLevel: Int?
    /// `ipcam.rtsp_url` without credentials.
    public var cameraURL: String?
    /// Unknown when this model/firmware doesn't supply the enclosure flags.
    public var doorOpen: Bool?
    /// Plate index and packed tray assignment in slicer filament order.
    public var plateIndex: Int?
    public var filamentSlots: [TraySlot?]?
    /// Local filename as reported. Never treat this value as a trusted path.
    public var jobFile: String?

    public var activeExtruder: Extruder? {
        extruders.first { $0.id == activeExtruderID }
    }

    /// An empty filament sensor is expected during setup and filament changes.
    /// The app shows the current condition. EventEngine times it before sending a push.
    public var isPrintingWithoutFilament: Bool {
        gcodeState == .running && (layer ?? 0) > 0
            && activeExtruder?.hasFilament == false
            && ![4, 22, 24].contains(stage?.id ?? -1)
    }

    /// Whether a job is under way (printing or paused, including the preparation before layer 1).
    public var isPrinting: Bool {
        [.prepare, .running, .pause].contains(gcodeState)
    }
}

public enum GcodeState: Codable, Sendable, Hashable, CustomStringConvertible {
    case idle, prepare, running, pause, finish, failed, slicing
    case other(String)

    public init(_ raw: String?) {
        switch raw?.uppercased() {
        case nil, "IDLE", "": self = .idle
        case "PREPARE": self = .prepare
        case "RUNNING": self = .running
        case "PAUSE": self = .pause
        case "FINISH": self = .finish
        case "FAILED": self = .failed
        case "SLICING": self = .slicing
        case let s?: self = .other(s)
        }
    }

    public var raw: String {
        switch self {
        case .idle: "IDLE"
        case .prepare: "PREPARE"
        case .running: "RUNNING"
        case .pause: "PAUSE"
        case .finish: "FINISH"
        case .failed: "FAILED"
        case .slicing: "SLICING"
        case .other(let s): s
        }
    }

    public var description: String { raw }

    public init(from decoder: Decoder) throws {
        self.init(try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(raw)
    }
}

/// A current/target temperature pair, in °C.
public struct Temperature: Codable, Sendable, Equatable {
    public var current: Double
    public var target: Double

    public init(current: Double, target: Double) {
        self.current = current
        self.target = target
    }

    /// H2-series `device` temperatures pack both into one number: target in the high 16 bits,
    /// current in the low 16 (0xDC00DC is 220 °C heating to 220 °C).
    public init(packed: Int) {
        current = Double(packed & 0xFFFF)
        target = Double((packed >> 16) & 0xFFFF)
    }
}

public struct Extruder: Codable, Sendable, Equatable, Identifiable {
    /// 0 is the right (main) extruder, 1 the left.
    public var id: Int
    public var temperature: Temperature?
    /// The extruder's own filament sensor. The printer raises no error when this goes empty
    /// mid-print; Clawprint's "printing with no filament" alert watches it.
    public var hasFilament: Bool?
    /// Where the extruder is fed from now, if known.
    public var source: TraySlot?

    public var side: String { id == 0 ? "right" : "left" }
}

/// An AMS tray as the printer addresses it: unit `ams` (0–3 for AMS 2 Pro, 128+ for AMS HT),
/// tray 0–3.
public struct TraySlot: Codable, Sendable, Hashable {
    public var ams: Int
    public var tray: Int

    public init(ams: Int, tray: Int) {
        self.ams = ams
        self.tray = tray
    }

    /// Extruder `snow`/`star` values are `ams << 8 | tray`; 0xFFFF means none.
    public init?(packed: Int) {
        guard packed >= 0, packed != 0xFFFF else { return nil }
        ams = packed >> 8
        tray = packed & 0xFF
        if tray == 0xFF { return nil }
    }
}

public struct Stage: Codable, Sendable, Equatable {
    /// `stg_cur`.
    public var id: Int
    public var name: String

    public init(id: Int) {
        self.id = id
        name = Stage.names[id] ?? "Stage \(id)"
    }

    /// The stages Clawprint names; ids from ha-bambulab's `CURRENT_STAGE_IDS` (MIT).
    /// The paused ones double as the reason a print paused.
    public static let names: [Int: String] = [
        -1: "Idle", 255: "Idle",
        0: "Printing", 1: "Auto bed leveling", 2: "Preheating the bed", 3: "Vibration compensation",
        4: "Changing filament", 5: "Paused (M400)", 6: "Paused: filament ran out", 7: "Heating the nozzle",
        8: "Calibrating extrusion", 9: "Scanning the bed", 10: "Inspecting the first layer",
        11: "Identifying the build plate", 12: "Calibrating the micro lidar", 13: "Homing",
        14: "Cleaning the nozzle tip", 15: "Checking extruder temperature", 16: "Paused by user",
        17: "Paused: front cover fell", 18: "Calibrating the micro lidar", 19: "Calibrating extrusion flow",
        20: "Paused: nozzle temperature fault", 21: "Paused: bed temperature fault", 22: "Unloading filament",
        23: "Paused: skipped steps", 24: "Loading filament", 25: "Calibrating motor noise",
        26: "Paused: AMS lost", 27: "Paused: heatbreak fan too slow", 28: "Paused: chamber temperature fault",
        29: "Cooling the chamber", 30: "Paused by G-code", 32: "Paused: filament on the nozzle",
        33: "Paused: cutter error", 34: "Paused: first layer problem", 35: "Paused: nozzle clog",
        39: "Calibrating nozzle offset", 49: "Heating the chamber", 51: "Printing calibration lines",
        52: "Checking material", 54: "Waiting for the bed temperature", 64: "Preparing the hotend",
        69: "Cooling the nozzle", 72: "Detecting the hotend type", 74: "Checking the bed for objects",
        76: "Pre-extruding", 77: "Preparing the AMS", 82: "Bed stabilizing",
    ]
}
