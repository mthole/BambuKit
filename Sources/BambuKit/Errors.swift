import Foundation

/// One HMS (Health Management System) message: the printer's warnings and errors.
public struct HMSEntry: Codable, Sendable, Hashable, Identifiable {
    public var attr: UInt32
    public var code: UInt32

    public init(attr: UInt32, code: UInt32) {
        self.attr = attr
        self.code = code
    }

    public init?(id: String) {
        guard id.utf8.count == 19 else { return nil }
        let parts = id.split(separator: "_")
        guard parts.count == 4, parts.allSatisfy({ $0.utf8.count == 4 && $0.allSatisfy(\.isHexDigit) }),
              let attr = UInt32(parts[0] + parts[1], radix: 16),
              let code = UInt32(parts[2] + parts[3], radix: 16) else { return nil }
        self.init(attr: attr, code: code)
    }

    /// "0700_2500_0002_0001", the form Bambu's wiki and the printer's screen use.
    public var id: String {
        let s = String(format: "%08X%08X", attr, code)
        return stride(from: 0, to: 16, by: 4).map { i in
            String(s[s.index(s.startIndex, offsetBy: i)..<s.index(s.startIndex, offsetBy: i + 4)])
        }.joined(separator: "_")
    }

    /// These exact entries can remain latched across a successful H2C
    /// print. Both Studio and the HMS catalog publish empty descriptions.
    /// Keep them available for diagnosis. A pause, failure, print error,
    /// unknown state or future catalog description restores normal handling.
    public func diagnosticOnly(in printer: PrinterSnapshot) -> Bool {
        guard printer.printError == nil, text == nil else { return false }
        switch printer.gcodeState {
        case .pause, .failed, .other: return false
        case .running, .idle, .prepare, .slicing, .finish: break
        }
        switch (attr, code) {
        case (0x0500_0600, 0x0002_0005), (0x0500_0600, 0x0002_0006),
             (0x0500_0200, 0x0003_000A): return true
        default: return false
        }
    }

    /// Use the true HMS severity before grouping levels for UI. Prefer
    /// instructions at the same severity, then use a stable tiebreaker.
    public static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
        if (lhs.text == nil) != (rhs.text == nil) { return lhs.text != nil }
        return lhs.id < rhs.id
    }

    /// Slot runout only. Other AMS notices (including dryer power) share the same code.
    public var isFilamentRunout: Bool {
        [0x07, 0x18].contains(attr >> 24) &&
        (0x20...0x23).contains((attr >> 8) & 0xFF) && attr & 0xFF == 0 &&
        [0x0002_0001, 0x0002_0005, 0x0003_0001, 0x0003_0002].contains(code)
    }

    /// Only the HT lid contact. Temperature, feeding and other faults are independent.
    var isHTCoverOpen: Bool { attr & 0xFF00_FFFF == 0x1800_2400 && code == 0x0002_0009 }

    public var severity: Severity { Severity(rawValue: Int(code >> 16)) ?? .unknown }

    public var module: String {
        switch attr >> 24 {
        case 0x03: "motion controller"
        case 0x05: "mainboard"
        case 0x07: "AMS"
        case 0x08: "toolhead"
        case 0x0C: "camera"
        case 0x12: "AMS Lite"
        case 0x18: "AMS HT"
        default: "unknown"
        }
    }

    /// Nil when Bambu's table has no text (or an empty one) for the code.
    public var text: String? { ErrorText.shared.hms[id.replacingOccurrences(of: "_", with: "")].flatMap { $0.isEmpty ? nil : $0 } }

    public enum Severity: Int, Codable, Sendable, Comparable {
        case unknown = 0, fatal = 1, serious = 2, common = 3, info = 4

        /// Fatal is the most severe, info the least; unknown sits just below common.
        public static func < (a: Severity, b: Severity) -> Bool { a.rank < b.rank }
        private var rank: Int {
            switch self {
            case .fatal: 5
            case .serious: 4
            case .common: 3
            case .unknown: 2
            case .info: 1
            }
        }
    }
}

/// The printer's `print_error`, the error that stopped or paused a print.
public struct PrintError: Codable, Sendable, Hashable {
    public var code: UInt32

    public init(code: UInt32) { self.code = code }

    /// "0300_800C".
    public var id: String {
        let s = String(format: "%08X", code)
        return s.prefix(4) + "_" + s.suffix(4)
    }

    public var text: String? { ErrorText.shared.printError[String(format: "%08X", code)].flatMap { $0.isEmpty ? nil : $0 } }

    public var isFilamentRunout: Bool {
        [0x0300_8004, 0x0300_8015].contains(code) ||
            ([0x07, 0x18].contains(code >> 24) && [0x8011, 0x801A].contains(code & 0xFFFF))
    }

    /// Errors that mean the user canceled rather than something failing. The H2C reports a
    /// cancel from the screen or app as a FAILED state with one of these.
    public var isCancel: Bool {
        // 0300_400C "The task was canceled." and 0500_400E "Printing was cancelled."
        [0x0300_400C, 0x0500_400E].contains(code)
    }
}

/// Bambu's HMS and print-error texts (English), from ha-bambulab's tables (MIT licence).
/// Regenerate with `scripts/gen-error-text.py`.
struct ErrorText: Sendable {
    let hms: [String: String]
    let printError: [String: String]

    static let shared: ErrorText = {
        guard let url = Bundle.module.url(forResource: "error-text-en", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let json = try? JSONDecoder().decode([String: [String: String]].self, from: data)
        else { return ErrorText(hms: [:], printError: [:]) }
        return ErrorText(hms: json["hms"] ?? [:], printError: json["printError"] ?? [:])
    }()
}
