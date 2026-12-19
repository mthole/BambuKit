import Foundation
import Testing
@testable import BambuKit

struct ActivityAttentionTests {
    typealias State = PrintActivityAttributes.ContentState
    let now = Date(timeIntervalSince1970: 1_780_000_000)
    let purge = HMSEntry(attr: 0x1800_2000, code: 0x0003_0001)
    var printing: PrinterSnapshot {
        var p = PrinterSnapshot(report: ["task_id":"52", "gcode_state":"RUNNING"])
        p.layer = 45
        p.percent = 18
        p.remainingMinutes = 83
        return p
    }

    @Test func purgeThenPauseThenClearEvenWithRetainedHMS() throws {
        var p = printing
        var engine = EventEngine()
        _ = engine.observe(p, at: now)
        p.hms = [purge]
        _ = engine.observe(p, at: now + 1)
        let early = try #require(engine.tick(now: now + 4).first)
        let a = State(p, now: now + 4, event: early)
        #expect(a.phase == .printing && a.attention == .purging)
        #expect(a.endsAt == nil && a.note?.contains("AMS HT A Slot 1") == true)
        #expect(State(p, now: now + 24, previous: a) == a)
        p.gcodeState = .pause
        p.printError = PrintError(code: 0x1800_8011)
        p.hms = [HMSEntry(attr: purge.attr, code: 0x0002_0001)]
        let paused = try #require(engine.observe(p, at: now + 27).first)
        p.activityHints = engine.activityHints
        let b = State(p, now: now + 27, previous: a, event: paused)
        #expect(b.phase == .paused && b.attention == .runout)
        #expect(b.note == "Load a new spool in AMS HT A Slot 1 and resume when ready.")
        #expect(State(p, now: now + 28) == b)
        p.gcodeState = .running
        p.printError = nil
        _ = engine.observe(p, at: now + 35)
        p.activityHints = engine.activityHints
        let c = State(p, now: now + 35, previous: b)
        #expect(c.note == nil && c.attention == nil && c.endsAt != nil)
        p.hms = []
        _ = engine.observe(p, at: now + 36)
        p.hms = [purge]
        _ = engine.observe(p, at: now + 37)
        p.activityHints = engine.activityHints
        #expect(State(p, now: now + 37).attention == .purging)
    }

    @Test func initialFaultIsNotStaleAndOldErrorsDoNotExplainANewFailure() throws {
        var p = printing
        var observer = EventEngine()
        p.gcodeState = .idle
        _ = observer.observe(p, at: now)
        p.gcodeState = .prepare
        p.printError = .init(code: 0x0300_800C)
        _ = observer.observe(p, at: now + 1)
        p.activityHints = observer.activityHints
        #expect(State(p, now: now + 1).attention == .error)
        for code: UInt32 in [0x0300_800C, 0x0300_400C] {
            var engine = EventEngine()
            var a = printing
            a.gcodeState = .failed
            a.printError = .init(code: code)
            _ = engine.observe(a, at: now)
            a.activityHints = engine.activityHints
            #expect(State(a, now: now).phase == (code == 0x0300_400C ? .canceled : .failed))
            a.taskID = "53"
            a.gcodeState = .running
            _ = engine.observe(a, at: now + 10)
            a.activityHints = engine.activityHints
            #expect(State(a, now: now + 10).attention == nil)
            a.gcodeState = .failed
            _ = engine.observe(a, at: now + 12)
            let failure = try #require(engine.tick(now: now + 25).first)
            #expect(failure.kind == .failed && failure.detail == nil)
            a.activityHints = engine.activityHints
            for frame in [State(a, now: now + 25), State(a, now: now + 25, event: failure)] {
                #expect(frame.phase == .failed && frame.note == nil)
            }
        }
    }

    @Test func retainedRefillErrorDoesNotHideDelayedCancellation() throws {
        var engine = EventEngine()
        var p = printing
        p.gcodeState = .pause
        p.printError = .init(code: 0x1800_8011)
        _ = engine.observe(p, at: now)
        p.gcodeState = .running
        _ = engine.observe(p, at: now + 5)
        p.gcodeState = .failed
        #expect(engine.observe(p, at: now + 8).isEmpty)
        var noReason = engine
        p.printError = .init(code: 0x0500_400E)
        let outcome = engine.observe(p, at: now + 9)
        #expect(outcome.map(\.kind) == [.canceled])
        let timeout = try #require(noReason.tick(now: now + 21).first)
        #expect(timeout.kind == .failed && timeout.detail == nil)
        p.printError = .init(code: 0x1800_8011)
        p.activityHints = noReason.activityHints
        let final = State(p, now: now + 21, event: timeout)
        #expect(final.phase == .failed && final.note == nil)
    }

    @Test func anotherPauseDoesNotReviveTheOldSlot() {
        var engine = EventEngine()
        var p = printing
        p.gcodeState = .pause
        p.hms = [.init(attr: purge.attr, code: 0x0002_0001)]
        p.printError = .init(code: 0x1800_8011)
        _ = engine.observe(p, at: now)
        p.gcodeState = .running
        _ = engine.observe(p, at: now + 5)
        p.activityHints = engine.activityHints
        #expect(State(p, now: now + 5).attention == nil)
        p.printError = nil
        p.gcodeState = .pause
        p.stage = .init(id: 35)
        _ = engine.observe(p, at: now + 10)
        p.activityHints = engine.activityHints
        #expect(State(p, now: now + 10).note?.contains("Nozzle clog") == true)
        p.stage = .init(id: 16)
        _ = engine.observe(p, at: now + 11)
        p.activityHints = engine.activityHints
        #expect(State(p, now: now + 11).attention == nil)
        p.stage = .init(id: 6)
        #expect(State(p, now: now + 12).attention == .runout)
    }

    @Test func aSuccessfulAutoSwitchDoesNotExplainAManualPause() {
        var engine = EventEngine()
        var p = printing
        p.gcodeState = .pause
        p.stage = .init(id: 16)
        p.hms = [.init(attr: purge.attr, code: 0x0003_0002)]
        _ = engine.observe(p, at: now)
        p.activityHints = engine.activityHints
        let card = State(p, now: now)
        #expect(card.attention == nil && card.note == nil)
    }

    @Test func pauseAndResumeCannotZeroKnownCounters() {
        var p = printing
        let start = State(p, now: now)
        p.gcodeState = .pause
        p.percent = 0
        p.layer = 0
        p.stage = .init(id: 6)
        let paused = State(p, now: now + 1, previous: start)
        #expect(paused.percent == start.percent && paused.layer == start.layer && paused.attention == .runout)
        p.gcodeState = .running
        p.stage = nil
        let resumed = State(p, now: now + 2, previous: paused)
        #expect(resumed.percent == start.percent && resumed.layer == start.layer && resumed.attention == nil)
        #expect(State(p, now: now + 3, previous: resumed).percent == start.percent)
        let preparing = State(phase: .preparing, percent: 100, layer: 96)
        #expect(State(p, now: now + 3, previous: preparing).percent == 0)
        p.percent = nil
        let missing = State(p, now: now + 4, previous: preparing)
        #expect(missing.percent == 0 && missing.layer == 0)
        p.percent = 1
        #expect(State(p, now: now + 5, previous: missing).percent == 1)
    }

    @Test func backgroundReportsAreStillInspectableAndReappearOnFault() throws {
        let codes = ["0500_0600_0002_0006","0500_0600_0002_0005","0500_0200_0003_000A"]
        var p = printing
        var engine = EventEngine()
        _ = engine.observe(p, at: now)
        p.hms = codes.compactMap { HMSEntry(id: $0) }
        #expect(p.hms.map(\.id) == codes)
        #expect(HMSEntry(id: "0500_0600_0002_+005") == nil)
        #expect(engine.observe(p, at: now + 1).isEmpty)
        let healthy = State(p, now: now + 1)
        #expect(healthy.attention == nil && healthy.endsAt != nil)
        for state: GcodeState in [.running, .finish, .idle, .prepare, .slicing] {
            p.gcodeState = state
            #expect(p.hms.allSatisfy { $0.diagnosticOnly(in: p) })
        }
        for state: GcodeState in [.pause, .failed, .other("future")] {
            p.gcodeState = state
            #expect(!p.hms.contains { $0.diagnosticOnly(in: p) })
        }
        p.gcodeState = .pause
        let paused = State(p, now: now + 2, previous: healthy)
        #expect(paused.phase == .paused && paused.attention == .error)
        p.gcodeState = .running
        p.printError = .init(code: 0x0300_800C)
        #expect(!p.hms.contains { $0.diagnosticOnly(in: p) })
        #expect(State(p, now: now + 3).note == "Multiple motion steps lost detected.")
        p.printError = nil
        #expect(State(p, now: now + 4, previous: paused).attention == nil)
        let unknown = HMSEntry(attr: 0x0500_0600, code: 0x0002_FF01)
        p.hms.append(unknown)
        let warning = try #require(engine.observe(p, at: now + 5).first)
        #expect(warning.kind == .hmsWarning && warning.code == unknown.id)
        #expect(State(p, now: now + 5).attention == .error)
    }

    @Test func knownInstructionsWinOnlyAtEqualSeverity() {
        var p = printing
        p.gcodeState = .pause
        let unlabeled = HMSEntry(attr: 0x0500_0600, code: 0x0002_0005)
        let mapping = HMSEntry(attr: 0x0700_7000, code: 0x0002_0008)
        let fatal = HMSEntry(attr: 0x1234_1234, code: 0x0001_9999)
        p.hms = [unlabeled, mapping]
        #expect(State(p, now: now).note?.contains("AMS mapping") == true)
        p.hms.append(fatal)
        #expect(State(p, now: now).note?.contains(fatal.id) == true)
    }

    @Test func reportPriorityAndRoutineMessages() {
        var p = printing
        p.hms = [
            .init(attr: purge.attr, code: 0x0003_0002), // switched
            .init(attr: 0x0700_2500, code: 0x0002_0001), // drying power
            .init(attr: 0x0C00_0300, code: 0x0003_000B), // inspecting first layer
            .init(attr: 0x0500_0000, code: 0x0004_0001)  // informational
        ]
        #expect(State(p, now: now).attention == nil)
        p.hms.append(.init(attr: 0x1234_1234, code: 0x0003_5678))
        #expect(State(p, now: now).attention == .warning)
        #expect(State(p, now: now).note?.contains("1234_1234_0003_5678") == true)
        p.hms.append(.init(attr: 0x0700_7000, code: 0x0002_0008))
        let serious = State(p, now: now)
        #expect(serious.attention == .error && serious.note?.contains("AMS mapping") == true)
        p.hms.reverse()
        #expect(State(p, now: now) == serious)
        p.printError = .init(code: 0xDEAD_BEEF)
        #expect(State(p, now: now).note?.contains("DEAD_BEEF") == true)
        p.hms.append(.init(attr: 0x1234_1234, code: 0x0001_9999))
        #expect(State(p, now: now).note?.contains("0001_9999") == true)
    }

    @Test func pausedAndTerminalReports() {
        var p = printing
        p.gcodeState = .pause
        p.stage = .init(id: 6)
        #expect(State(p, now: now).attention == .runout)
        p.stage = .init(id: 35)
        #expect(State(p, now: now).note?.contains("Nozzle clog") == true)
        p.stage = .init(id: 16)
        #expect(State(p, now: now).attention == nil)
        p.hms = [.init(attr: purge.attr, code: 0x0002_0005)]
        #expect(State(p, now: now).attention == .feed)
        p.gcodeState = .failed
        p.printError = .init(code: 0x0300_800C)
        let failed = State(p, now: now)
        #expect(failed.phase == .failed && failed.note == "Multiple motion steps lost detected.")
        p.printError = .init(code: 0x0500_400E)
        let canceled = State(p, now: now)
        #expect(canceled.phase == .canceled && canceled.note == nil)
        p.gcodeState = .finish
        let success = State(p, now: now, previous: failed)
        #expect(success.phase == .finished && success.attention == nil && success.note == nil)
    }

    @Test func aLateJoinerWaitsForTheEmptySensorToSettle() {
        var p = printing
        p.extruders = [.init(id: 0, hasFilament: false)]
        p.activeExtruderID = 0
        var engine = EventEngine()
        for second in [0, 1, 11, 21, 31, 41, 51, 61] {
            _ = engine.observe(p, at: now + Double(second))
            p.activityHints = engine.activityHints
            let frame = State(p, now: now + Double(second))
            #expect(frame.attention == (second == 61 ? .feed : nil))
        }
        p.stage = .init(id: 4)
        #expect(State(p, now: now + 62).attention == nil)
        p.stage = nil
        p.extruders[0].hasFilament = true
        #expect(State(p, now: now + 63).attention == nil)
    }

    @Test func oldAndFutureWireFormatsRemainReadable() throws {
        let old = try JSONDecoder().decode(State.self, from: Data(#"{"phase":"printing","percent":11}"#.utf8))
        #expect(old.attention == nil)
        let future = try JSONDecoder().decode(State.self, from: Data(#"{"phase":"printing","percent":11,"attention":"new"}"#.utf8))
        #expect(future.attention == .warning)
        var p = printing
        p.hms = [purge]
        let state = State(p, now: now)
        #expect(try JSONDecoder().decode(State.self, from: JSONEncoder().encode(state)) == state)
    }
}
