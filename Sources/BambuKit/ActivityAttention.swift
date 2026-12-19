import Foundation

/// Job context that isn't present in any one MQTT report. Optional on older servers.
public struct PrintActivityHints: Codable, Equatable, Sendable {
    var staleError: PrintError?
    var emptyFeedConfirmed: Bool
    var pausedForRunout: Bool
    var clearedRunouts: Set<String>
    /// A short-lived, local preflight estimate. Never sent through the hosted relay.
    public var shortage: String?
}

extension PrintActivityAttributes.ContentState {
    /// The relay can forward only these categories. The direct path also carries
    /// a short, readable reason in the existing note field.
    public enum Attention: String, Codable, Hashable, Sendable {
        case warning, error, purging, runout, feed, lowFilament, offline

        public init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: value) ?? .warning
        }
    }

    /// Re-evaluate the current report on *every* frame. A one-off event must
    /// neither evaporate at the next progress update nor stick after recovery.
    mutating func applyAttention(_ s: PrinterSnapshot, previous: Self?, event: PrinterEvent?) {
        let hints = s.activityHints
        let error = s.printError.flatMap { $0.isCancel || $0 == hints?.staleError ? nil : $0 }
        let issues = s.hms.filter {
            $0.severity != .info && !EventEngine.defaultIgnoredHMS.contains($0.id)
                && hints?.clearedRunouts.contains($0.id) != true
                && !($0.isFilamentRunout && $0.code == 0x0003_0002) // automatic switch succeeded
        }.sorted {
            $0.severity == $1.severity ? $0.id < $1.id : $0.severity > $1.severity
        }

        if phase == .failed {
            if event?.kind == .canceled || (event == nil && s.printError?.isCancel == true
                                            && s.printError != hints?.staleError) {
                phase = .canceled
                note = nil
            } else {
                note = Self.brief(event?.detail ?? note ?? error.map(Self.message) ?? issues.first.map(Self.message))
            }
            return
        }
        guard s.isPrinting else { return }
        if event?.kind == .offlineMidPrint {
            indicate(.offline, "Check the printer and its network connection.")
            return
        }
        let runout = issues.first(where: \.isFilamentRunout)
        if let fatal = issues.first, fatal.severity == .fatal {
            indicate(.error, Self.message(fatal))
        } else if let error, !error.isFilamentRunout {
            indicate(.error, Self.message(error))
        } else if phase == .paused, let stage = s.stage, stage.id != 6, stage.name.hasPrefix("Paused: "),
                  error?.isFilamentRunout != true, event?.code != "runout" {
            let reason = stage.name.dropFirst("Paused: ".count)
            indicate(.error, "\(reason.prefix(1).uppercased())\(reason.dropFirst()). Check the printer.")
        } else if let jam = issues.first(where: { $0.isFilamentRunout && $0.code == 0x0002_0005 }) {
            indicate(.feed, "\(Self.source(jam)) couldn’t purge. Check the toolhead for stuck filament.")
        } else if error?.isFilamentRunout == true || s.stageReportsRunout || event?.code == "runout"
                    || (phase == .paused && runout != nil)
                    || runout?.code == 0x0002_0001 {
            let source = runout.map { " in " + Self.source($0) }
                ?? (error.map { $0.code >> 24 == 0x18 } == true ? " in AMS HT" : "")
            let action = phase == .paused ? " and resume when ready." : "."
            indicate(.runout, "Load a new spool\(source)\(action)")
        } else if let fault = issues.first, fault.severity >= .serious {
            indicate(.error, Self.message(fault))
        } else if let runout, runout.code == 0x0003_0001 {
            indicate(.purging, "\(Self.source(runout)) is empty. Wait for purging to finish.")
        } else if s.isPrintingWithoutFilament && (hints?.emptyFeedConfirmed == true
                    || event?.kind == .printingWithoutFilament || previous?.attention == .feed && hints == nil) {
            indicate(.feed, "The extruder is moving without filament. Check the feed.")
        } else if phase == .paused, hints?.pausedForRunout == true, issues.isEmpty {
            indicate(.runout, "Check the replacement spool and resume when ready.")
        } else if let warning = issues.first {
            indicate(.warning, Self.message(warning))
        } else if phase == .paused {
            // Keep a reason supplied only by the pause event on older firmware.
            // Never carry a resolved live sensor fault into an unrelated pause.
            let old = previous?.phase == .paused && previous?.attention == nil ? previous?.note : nil
            note = Self.brief(event?.kind == .paused ? event?.detail : note ?? old)
        } else if let estimate = hints?.shortage ?? (event?.kind == .filamentShortage ? event?.detail : nil) {
            indicate(.lowFilament, estimate)
        }
    }

    private mutating func indicate(_ kind: Attention, _ message: String) {
        attention = kind
        note = Self.brief(message)
        endsAt = nil
    }

    private static func source(_ entry: HMSEntry) -> String {
        if let text = entry.text, let boundary = text.range(of: " filament has run out") {
            return String(text[..<boundary.lowerBound]).replacingOccurrences(of: "AMS-HT", with: "AMS HT")
        }
        return entry.module
    }

    private static func message(_ error: PrintError) -> String {
        error.text ?? "Error \(error.id). Check the printer for details."
    }

    private static func message(_ issue: HMSEntry) -> String {
        issue.text ?? "HMS \(issue.id). Check the printer for details."
    }

    /// Keep push payloads small and prefer a whole sentence on a two-line card.
    private static func brief(_ source: String?) -> String? {
        guard let source else { return nil }
        let text = source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { return nil }
        guard text.count > 88 else { return text }
        let prefix = text.prefix(86)
        if let end = prefix.lastIndex(of: ".") { return String(prefix[...end]) }
        return String(prefix.prefix(upTo: prefix.lastIndex(of: " ") ?? prefix.endIndex)) + "…"
    }
}
