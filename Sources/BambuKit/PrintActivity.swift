import Foundation

/// The print's Live Activity, as the service pushes it and the app shows it. The app makes this
/// its `ActivityAttributes` (`extension PrintActivityAttributes: ActivityAttributes {}`), so the
/// type name is also the push's `attributes-type`.
///
/// Dates in `ContentState` must use JSONEncoder's default encoding (seconds since 2001): that's
/// what ActivityKit decodes pushed content with.
public struct PrintActivityAttributes: Codable, Hashable, Sendable {
    public var jobName: String
    public var printerName: String

    public init(jobName: String, printerName: String = "Printer") {
        self.jobName = jobName
        self.printerName = printerName
    }

    public struct ContentState: Codable, Hashable, Sendable {
        public var phase: Phase
        public var percent: Int
        public var layer: Int?
        public var totalLayers: Int?
        /// Expected finish, for `Text(timerInterval:)`; nil when unknown or not printing.
        public var endsAt: Date?
        /// A short line under the progress: why it paused, what failed.
        public var note: String?

        public enum Phase: String, Codable, Hashable, Sendable {
            case preparing, printing, paused, finished, failed, canceled
        }

        public init(phase: Phase, percent: Int, layer: Int? = nil, totalLayers: Int? = nil,
                    endsAt: Date? = nil, note: String? = nil) {
            self.phase = phase
            self.percent = percent
            self.layer = layer
            self.totalLayers = totalLayers
            self.endsAt = endsAt
            self.note = note
        }

        /// The content for a snapshot taken at `now`.
        public init(_ s: PrinterSnapshot, now: Date, note: String? = nil) {
            let phase: Phase = switch s.gcodeState {
            case .prepare, .slicing: .preparing
            case .pause: .paused
            case .finish: .finished
            case .failed: .failed
            default: .printing
            }
            self.init(
                phase: phase,
                percent: s.percent ?? 0,
                layer: s.layer,
                totalLayers: s.totalLayers,
                endsAt: phase == .printing ? s.remainingMinutes.map { now.addingTimeInterval(Double($0) * 60) } : nil,
                note: note
            )
        }
    }
}
