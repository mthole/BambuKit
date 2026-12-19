import Foundation

/// Something about the printer worth reporting. The service turns these into pushes.
public struct PrinterEvent: Codable, Sendable, Equatable {
    /// Unique per event: names its snapshot (`/v1/snapshot.jpg?event=<id>`).
    public var id: String = UUID().uuidString.lowercased()
    public var kind: Kind
    public var at: Date
    public var jobName: String?
    public var layer: Int?
    public var totalLayers: Int?
    /// Why it paused or failed, or the HMS warning text.
    public var detail: String?
    /// For `.hmsWarning`: the code, e.g. "0700_2000_0002_0001".
    public var code: String?
    /// The printer's id for the print run (`task_id`). An alert's buttons send it back, so a
    /// Stop from an old alert can't stop a newer print.
    public var taskID: String?

    public init(id: String = UUID().uuidString.lowercased(), kind: Kind, at: Date, jobName: String? = nil,
                layer: Int? = nil, totalLayers: Int? = nil, detail: String? = nil, code: String? = nil,
                taskID: String? = nil) {
        self.id = id
        self.kind = kind
        self.at = at
        self.jobName = jobName
        self.layer = layer
        self.totalLayers = totalLayers
        self.detail = detail
        self.code = code
        self.taskID = taskID
    }

    private enum CodingKeys: String, CodingKey { case id, kind, at, jobName, layer, totalLayers, detail, code, taskID }

    /// Rows logged before events had ids get a stable one made from their time and kind.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        at = try c.decode(Date.self, forKey: .at)
        jobName = try c.decodeIfPresent(String.self, forKey: .jobName)
        layer = try c.decodeIfPresent(Int.self, forKey: .layer)
        totalLayers = try c.decodeIfPresent(Int.self, forKey: .totalLayers)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        code = try c.decodeIfPresent(String.self, forKey: .code)
        id = try c.decodeIfPresent(String.self, forKey: .id)
            ?? "legacy-\(Int(at.timeIntervalSince1970))-\(kind.rawValue)-\(code ?? "")-\((detail ?? "").utf8.reduce(UInt32(5381)) { ($0 &<< 5) &+ $0 &+ UInt32($1) })"
        taskID = try c.decodeIfPresent(String.self, forKey: .taskID)
    }

    public enum Kind: String, Codable, Sendable, CaseIterable {
        case started, firstLayerDone, paused, resumed, failed, canceled, finished, filamentShortage
        case hmsWarning, offlineMidPrint, printingWithoutFilament
    }

    public enum Urgency: String, Codable, Sendable {
        /// Delivered quietly (canceled: you did it yourself).
        case passive
        /// A normal alert.
        case active
        /// Breaks through Focus: something needs a look now.
        case timeSensitive
    }

    /// Matches the HA automation it replaces (`automation.3d_printer_notifications`).
    public var urgency: Urgency {
        switch kind {
        case .started, .firstLayerDone, .resumed: .active
        case .canceled: .passive
        case .paused, .failed, .finished, .filamentShortage, .hmsWarning, .offlineMidPrint, .printingWithoutFilament: .timeSensitive
        }
    }

    /// The buttons the alert offers, in order.
    public var actions: [Action] {
        switch kind {
        case .firstLayerDone, .printingWithoutFilament: [.pause, .stop]
        case .paused: [.resume, .stop]
        default: []
        }
    }

    public enum Action: String, Codable, Sendable {
        case pause, resume, stop
    }

    /// Whether the alert carries a camera snapshot.
    public var wantsSnapshot: Bool {
        ![.canceled, .hmsWarning, .offlineMidPrint, .started, .resumed, .filamentShortage].contains(kind)
    }

    public var title: String {
        switch kind {
        case .started: "Print started"
        case .firstLayerDone: "Check the first layer"
        case .paused: code == "runout" ? "Out of filament" : "Print paused"
        case .resumed: "Print resumed"
        case .filamentShortage: "Filament may run out"
        case .failed: "Print failed"
        case .canceled: "Print canceled"
        case .finished: "Print finished"
        case .hmsWarning: "Printer warning"
        case .offlineMidPrint: "Printer offline mid-print"
        case .printingWithoutFilament: "Printing with no filament"
        }
    }

    public var body: String {
        let layers = layer.map { l in totalLayers.map { "Layer \(l)/\($0)" } ?? "Layer \(l)" }
        switch kind {
        case .started:
            return "Started printing."
        case .resumed:
            return layers.map { "Printing again at " + $0.lowercased() + "." } ?? "Printing again."
        case .filamentShortage:
            return detail ?? "Check the remaining filament before continuing."
        case .firstLayerDone:
            return "Take a look at the plate and check for lifting or gaps."
        case .paused:
            return [layers.map { $0 + "." }, detail ?? "No reason given (paused by hand or by the print file)."]
                .compactMap { $0 }.joined(separator: " ")
        case .failed:
            return [layers.map { "Stopped at " + $0.lowercased() + "." }, detail].compactMap { $0 }.joined(separator: " ")
        case .canceled:
            return layers.map { "Stopped at " + $0.lowercased() + "." } ?? "Stopped."
        case .finished:
            return "Done. Ready to take off the plate."
        case .hmsWarning:
            return [detail, code.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        case .offlineMidPrint:
            return "No word from the printer for 2 minutes. It may have lost power or Wi-Fi."
        case .printingWithoutFilament:
            return (layers.map { $0 + ", but" } ?? "Printing, but") + " no filament is loaded in the nozzle, so nothing is coming out. The printer hasn't noticed."
        }
    }
}

/// Works out events from the printer's successive snapshots. A value type with no clock of its
/// own: feed it each snapshot with the time it arrived (`observe`), and call `tick` every few
/// seconds so silence, and a failure whose reason comes late, are noticed.
///
/// Rules follow `automation.3d_printer_notifications` in Home Assistant, which they replace.
public struct EventEngine: Sendable {
    /// HMS codes never worth an alert: routine notices the printer raises itself.
    public var ignoredHMS = EventEngine.defaultIgnoredHMS
    public static let defaultIgnoredHMS: Set<String> = [
        "0700_2500_0002_0001", // AMS A uses printer power for drying (the power adapter isn't fitted)
        "0C00_0300_0003_000B", // Inspecting the first layer: please wait a moment
    ]
    public var offlineAfter: TimeInterval = 120
    /// How long the active extruder must read empty mid-print before the no-filament alert.
    public var noFilamentAfter: TimeInterval = 60
    /// A gap longer than this breaks the first-layer and no-filament observations.
    public var maxReportGap: TimeInterval = 15
    /// How long to wait after FAILED for the error that says whether it was a cancel.
    public var failureSettle: TimeInterval = 10

    public private(set) var previous: PrinterSnapshot?
    public private(set) var lastMessageAt: Date?
    private var job = Job()
    private var offlineSent = false
    private var knownHMS: Set<String> = []
    /// FAILED seen, outcome not yet sent: since when, and the snapshot.
    private var pendingFailure: (since: Date, snapshot: PrinterSnapshot)?

    private struct RunoutNotice {
        let entry: HMSEntry
        let event: PrinterEvent

        // A purge warning and a subsequent pause are two actionable stages.
        // Only coalesce signals within the normal two-second settle window.
        var purging: Bool { entry.code == 0x0003_0001 }
    }

    /// A printer can announce layer 2 before the nozzle has finished layer 1.
    /// Use fresh, active reports for the same job. Do not fire based on a clock tick.
    private struct AdhesionCheck {
        var sawOne = false
        var total: Int?
        var since: Date?
        var sent = false

        mutating func observe(_ s: PrinterSnapshot, now: Date, gap: TimeInterval, maxGap: TimeInterval) -> Bool {
            guard !sent else { return false }
            if gap < 0 || gap > maxGap || s.layer == 0 || !s.isPrinting || s.gcodeState == .prepare ||
                (total != nil && s.totalLayers != nil && s.totalLayers != total) {
                self = Self()
            }
            guard s.gcodeState == .running, s.stage?.id == 0, let layer = s.layer,
                  !s.hms.contains(where: { $0.id == "0C00_0300_0003_000B" }),
                  !s.isPrintingWithoutFilament, s.printError == nil,
                  layer > 0, layer <= (s.totalLayers ?? Int.max)
            else {
                since = nil
                return false
            }
            if layer == 1 {
                sawOne = true
                total = s.totalLayers ?? total
                since = nil
                return false
            }
            // Require an actual 1 → 2 transition. The old job's final layer,
            // a missing layer, or a reconnect late in the print is not a check.
            guard sawOne, layer <= 6 else {
                self = Self()
                return false
            }
            if since == nil && layer == 2 { since = now }
            guard let since, now.timeIntervalSince(since) >= 15 else { return false }
            sent = true
            return true
        }
    }

    /// This job passed the same check used for the notification.
    public var firstLayerChecked: Bool { job.adhesion.sent }

    /// Carries the same debouncing and job boundaries to late joiners and the phone.
    public var activityHints: PrintActivityHints {
        PrintActivityHints(staleError: job.clearedRunoutError ?? job.staleError, emptyFeedConfirmed: job.noFilamentSent,
                           pausedForRunout: job.runoutAnnounced, clearedRunouts: job.clearedRunouts)
    }

    /// What has been said about the current job.
    private struct Job {
        var taskID: String?
        var jobName: String?
        /// The print error showing when the job started: left over from the last job.
        var staleError: PrintError?
        var adhesion = AdhesionCheck()
        var noFilamentSince: Date?
        var noFilamentSent = false
        var pendingRunout: RunoutNotice?
        var pausePendingSince: Date?
        var paused = false
        var runoutAnnounced = false
        var clearedRunouts: Set<String> = []
        var clearedRunoutError: PrintError?
        var coverAlerts: [UInt32:Date] = [:]
    }

    public init() {}

    public mutating func observe(_ s: PrinterSnapshot, at now: Date) -> [PrinterEvent] {
        let gap = lastMessageAt.map { now.timeIntervalSince($0) } ?? 0
        lastMessageAt = now
        offlineSent = false
        defer { previous = s }

        // The first snapshot after a (re)start only sets the baseline: no alerts for what was
        // already true when the service came up.
        guard let old = previous else {
            knownHMS = Set(s.hms.map(\.id))
            job = Job(taskID: s.taskID, jobName: s.jobName)
            _ = job.adhesion.observe(s, now: now, gap: 0, maxGap: maxReportGap)
            job.paused = s.gcodeState == .pause
            job.runoutAnnounced = job.paused && (s.stageReportsRunout || s.printError?.isFilamentRunout == true
                || s.hms.contains { $0.isFilamentRunout && $0.code != 0x0003_0002 })
            return []
        }

        var events: [PrinterEvent] = []
        let state = s.gcodeState, was = old.gcodeState

        // A new job: printing after not printing, or a different job id or name while printing
        // (the service missed the end of one and the start of the next).
        let differentJob = (s.taskID != nil && job.taskID != nil && s.taskID != job.taskID)
            || (s.jobName != nil && job.jobName != nil && s.jobName != job.jobName)
        if s.isPrinting, !old.isPrinting || differentJob {
            pendingFailure = nil
            // Only a fault actually present on both sides of the job boundary
            // is inherited. A new error in the first PREPARE report is actionable.
            job = Job(taskID: s.taskID, jobName: s.jobName,
                      staleError: s.printError == old.printError ? s.printError : nil)
            events.append(event(.started, s, now))
        }
        if s.isPrinting {
            job.taskID = s.taskID ?? job.taskID
            job.jobName = s.jobName ?? job.jobName
            // Once cleared during this job, the same fault can legitimately recur.
            if old.isPrinting && !differentJob && s.printError == nil { job.staleError = nil }
        } else {
            job.pendingRunout = nil
        }

        if job.adhesion.observe(s, now: now, gap: gap, maxGap: maxReportGap) {
            events.append(event(.firstLayerDone, s, now))
        }
        if state == .pause, was != .pause || differentJob {
            job.pausePendingSince = now
        } else if state != .pause {
            job.pausePendingSince = nil
        }
        if let pause = settlePause(s, now:now) { events.append(pause) }
        // Some firmware retains the old slot warning briefly after Resume.
        // An unrelated second pause must not bring it back.
        if state == .running, old.gcodeState == .pause, !differentJob {
            job.clearedRunouts.formUnion(old.hms.filter(\.isFilamentRunout).map(\.id))
            if old.printError?.isFilamentRunout == true { job.clearedRunoutError = old.printError }
        }
        if s.printError != job.clearedRunoutError || (state == .pause && s.stage?.id == 6) { job.clearedRunoutError = nil }
        if !job.clearedRunouts.isEmpty { job.clearedRunouts.formIntersection(s.hms.map(\.id)) }
        if state == .running, job.paused, old.isPrinting, !differentJob {
            job.paused = false
            job.runoutAnnounced = false
            job.coverAlerts.removeAll()
            events.append(event(.resumed, s, now))
        }

        // FAILED: wait (briefly) for an error from this job that says cancel or failure.
        if state == .failed, was != .failed, old.isPrinting || pendingFailure == nil {
            pendingFailure = (now, s)
        }
        if state != .failed { pendingFailure = nil }
        if var pending = pendingFailure, state == .failed {
            pending.snapshot = s
            pendingFailure = pending
            events += settleFailure(now: now)
        }

        if state == .finish, was != .finish, old.isPrinting {
            events.append(event(.finished, s, now))
        }

        // New HMS warnings (ones that weren't showing before), once per code.
        var seen = Set<String>()
        for entry in s.hms where seen.insert(entry.id).inserted && !knownHMS.contains(entry.id) && !ignoredHMS.contains(entry.id) {
            guard !entry.diagnosticOnly(in: s) else { continue }
            if state == .pause && job.runoutAnnounced {
                if entry.isFilamentRunout { continue }
                // Opening the HT is expected during a switch. Show the first lid
                // warning, but ignore the same sensor bouncing during this pause.
                if entry.isHTCoverOpen {
                    if let last = job.coverAlerts[entry.attr], now.timeIntervalSince(last) < 60 { continue }
                    job.coverAlerts[entry.attr] = now
                }
            }
            let warning = event(.hmsWarning, s, now, detail: entry.text ?? "HMS \(entry.id), \(entry.module)", code: entry.id)
            if entry.isFilamentRunout && s.isPrinting && state != .pause {
                // A replacement request, failed purge or automatic switch supersedes
                // the earlier "please wait" notice. Keep the short settle time for it.
                let notice = RunoutNotice(entry: entry, event: warning)
                if job.pendingRunout == nil || (job.pendingRunout?.purging == true && !notice.purging) {
                    job.pendingRunout = notice
                }
            } else {
                events.append(warning)
            }
        }
        if let warning = settleRunout(now: now) { events.append(warning) }
        knownHMS = seen

        if s.isPrintingWithoutFilament {
            if job.noFilamentSince == nil || gap > maxReportGap { job.noFilamentSince = now }
            if !job.noFilamentSent, let since = job.noFilamentSince, now.timeIntervalSince(since) >= noFilamentAfter {
                job.noFilamentSent = true
                events.append(event(.printingWithoutFilament, s, now))
            }
        } else {
            job.noFilamentSince = nil
            // Re-arm once filament is back, so a second run-dry in the same job alerts again.
            if s.activeExtruder?.hasFilament == true { job.noFilamentSent = false }
        }

        return events
    }

    /// Call every few seconds. Reports the printer going silent mid-print (once per silence)
    /// and a failure whose reason never came.
    public mutating func tick(now: Date) -> [PrinterEvent] {
        var events = settleFailure(now: now)
        if let s = previous, let pause = settlePause(s, now:now) { events.append(pause) }
        if let warning = settleRunout(now: now) { events.append(warning) }
        if let last = lastMessageAt, let s = previous, s.isPrinting, !offlineSent,
           now.timeIntervalSince(last) >= offlineAfter {
            offlineSent = true
            events.append(event(.offlineMidPrint, s, now))
        }
        return events
    }

    /// A standalone warning still matters when automatic spool switching avoids a pause.
    private mutating func settleRunout(now: Date) -> PrinterEvent? {
        guard let notice = job.pendingRunout,
              now.timeIntervalSince(notice.event.at) >= 2 else { return nil }
        job.pendingRunout = nil
        return notice.event
    }

    /// The state transition and its reason can arrive in separate MQTT reports.
    /// Send known reasons immediately. Give an unexplained pause two seconds
    /// before issuing a generic alert, even if the printer then falls silent.
    private mutating func settlePause(_ s: PrinterSnapshot, now: Date) -> PrinterEvent? {
        guard let since = job.pausePendingSince, s.gcodeState == .pause else { return nil }
        let runout = s.stageReportsRunout
            || (s.printError != job.staleError && s.printError?.isFilamentRunout == true
                && (s.printError != job.clearedRunoutError || s.stage?.id == 6))
            || s.hms.contains { $0.isFilamentRunout && $0.code != 0x0003_0002
                && (!knownHMS.contains($0.id) || job.pendingRunout?.entry == $0) }
        let detail: String?
        if runout {
            job.pendingRunout = nil
            detail = s.stageReportsRunout ? "Filament ran out." : "Load a replacement spool and resume when ready."
        } else {
            detail = pauseReason(s, newHMS: Set(s.hms.map(\.id)).subtracting(knownHMS))
            let intentional = [5, 16, 30].contains(s.stage?.id ?? -1)
            if detail == nil && !intentional && now.timeIntervalSince(since) < 2 { return nil }
        }
        job.pausePendingSince = nil
        job.paused = true
        job.runoutAnnounced = runout
        return event(.paused, s, now, detail: detail, code: runout ? "runout" : nil)
    }

    /// Sends canceled or failed once the job's own error is known, or the wait is over.
    private mutating func settleFailure(now: Date) -> [PrinterEvent] {
        guard let (since, s) = pendingFailure else { return [] }
        // A retained refill code isn't the cause of a later failure. Give
        // the printer time to report its actual error (or a cancellation).
        let retained = s.printError == job.staleError || s.printError == job.clearedRunoutError
        let error = retained ? nil : s.printError
        if error == nil, now.timeIntervalSince(since) < failureSettle { return [] }
        pendingFailure = nil
        if error?.isCancel == true { return [event(.canceled, s, now)] }
        return [event(.failed, s, now, detail: error?.text ?? error.map { "Error \($0.id)." })]
    }

    private func event(_ kind: PrinterEvent.Kind, _ s: PrinterSnapshot, _ now: Date,
                       detail: String? = nil, code: String? = nil) -> PrinterEvent {
        PrinterEvent(kind: kind, at: now, jobName: s.jobName ?? job.jobName, layer: s.layer,
                     totalLayers: s.totalLayers, detail: detail, code: code, taskID: s.taskID ?? job.taskID)
    }

    private func pauseReason(_ s: PrinterSnapshot, newHMS: Set<String>) -> String? {
        if let error = s.printError, error != job.staleError, error != job.clearedRunoutError,
           let text = error.text { return text }
        if let stage = s.stage {
            if stage.name.hasPrefix("Paused: ") {
                return String(stage.name.dropFirst("Paused: ".count)).capitalizingFirst + "."
            }
            // Paused by user (16), by G-code (30) or M400 (5): no fault to blame.
            if [5, 16, 30].contains(stage.id) { return nil }
        }
        // Only a warning that appeared with the pause; an old one (no microSD card) isn't why.
        if let hms = s.hms.filter({ newHMS.contains($0.id) && !ignoredHMS.contains($0.id) })
            .min(by: HMSEntry.precedes), let text = hms.text {
            return text
        }
        return nil
    }
}

private extension String {
    var capitalizingFirst: String { prefix(1).uppercased() + dropFirst() }
}
