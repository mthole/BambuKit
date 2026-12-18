import Foundation
import Testing
@testable import BambuKit

@Suite struct RunoutSequenceTests {
    let now = Date(timeIntervalSince1970: 1_780_000_000)
    let purge = HMSEntry(attr: 0x1800_2000, code: 0x0003_0001)

    // Observed H2C order. The tray empties while the extruder is still fed.
    // The HT reports a purge, then the actual pause follows 26 seconds later.
    @Test func htPurgeThenPauseAndResume() {
        var p = PrinterSnapshot(report: ["task_id":"52", "gcode_state":"RUNNING"])
        var engine = EventEngine()
        _ = engine.observe(p, at: now)
        p.hms = [purge]
        #expect(engine.observe(p, at: now + 1).isEmpty)
        let early = engine.tick(now: now + 4)
        #expect(early.map(\.kind) == [.hmsWarning])
        #expect(early.first?.code == purge.id)
        #expect(engine.observe(p, at: now + 25).isEmpty)
        p.gcodeState = .pause
        p.printError = PrintError(code: 0x1800_8011)
        p.hms = [HMSEntry(attr: purge.attr, code: 0x0002_0001)]
        let events = engine.observe(p, at: now + 27)
        #expect(events.map(\.kind) == [.paused])
        #expect(events.first?.code == "runout")
        #expect(events.first?.actions == [.resume, .stop])
        #expect(engine.tick(now: now + 55).isEmpty)
        p.hms = []
        p.printError = nil
        p.gcodeState = .running
        #expect(engine.observe(p, at: now + 57).map(\.kind) == [.resumed])
        #expect(engine.observe(p, at: now + 58).isEmpty)
    }

    @Test func standalonePurgeFallback() {
        var p = PrinterSnapshot(report: ["task_id":"52", "gcode_state":"RUNNING"])
        var engine = EventEngine()
        _ = engine.observe(p, at: now)
        p.hms = [purge]
        #expect(engine.observe(p, at: now + 1).isEmpty)
        #expect(engine.tick(now: now + 2).isEmpty)
        let events = engine.tick(now: now + 3)
        #expect(events.map(\.kind) == [.hmsWarning])
        #expect(events.first?.code == purge.id)
        #expect(engine.observe(p, at: now + 65).isEmpty)
    }

    @Test(arguments: [UInt32(0x0002_0001), 0x0002_0005, 0x0003_0002])
    func terminalNoticeSupersedesPurge(_ code: UInt32) {
        var p = PrinterSnapshot(report: ["task_id":"52", "gcode_state":"RUNNING"])
        var engine = EventEngine()
        _ = engine.observe(p, at: now)
        let first = HMSEntry(attr: 0x0700_2100, code: purge.code)
        p.hms = [first]
        #expect(engine.observe(p, at: now + 1).isEmpty)
        let result = HMSEntry(attr: first.attr, code: code)
        p.hms = [result]
        #expect(engine.observe(p, at: now + 2).isEmpty)
        #expect(engine.tick(now: now + 18).map(\.code) == [result.id])
        #expect(engine.tick(now: now + 60).isEmpty)
    }

    @Test func coverBounceDuringReplacementPreservesOtherWarnings() {
        var p = PrinterSnapshot(report: ["task_id":"52", "gcode_state":"RUNNING"])
        var engine = EventEngine()
        _ = engine.observe(p, at: now)
        p.gcodeState = .pause
        p.printError = PrintError(code: 0x1800_8011)
        #expect(engine.observe(p, at: now + 2).map(\.code) == ["runout"])
        let cover = HMSEntry(attr: 0x1800_2400, code: 0x0002_0009)
        let heat = HMSEntry(attr: 0x1800_9700, code: 0x0003_0001)
        let other = HMSEntry(attr: 0x1801_2400, code: cover.code)
        p.hms = [cover]
        #expect(engine.observe(p, at: now + 10).map(\.code) == [cover.id])
        p.hms = []
        _ = engine.observe(p, at: now + 15)
        p.hms = [cover, heat, other]
        #expect(engine.observe(p, at: now + 30).map(\.code) == [heat.id, other.id])
        p.hms = []
        _ = engine.observe(p, at: now + 34)
        p.printError = nil
        p.gcodeState = .running
        #expect(engine.observe(p, at: now + 40).map(\.kind) == [.resumed])
        p.hms = [cover]
        #expect(engine.observe(p, at: now + 41).map(\.code) == [cover.id])
    }

    @Test func coverCanAlertAgainAfterOneMinuteDuringLongPause() {
        var p = PrinterSnapshot(report: ["task_id":"52", "gcode_state":"RUNNING"])
        var engine = EventEngine()
        _ = engine.observe(p, at: now)
        p.printError = PrintError(code: 0x1800_8011)
        p.gcodeState = .pause
        let cover = HMSEntry(attr: 0x1800_2400, code: 0x0002_0009)
        p.hms = [cover]
        #expect(engine.observe(p, at: now + 1).map(\.kind) == [.paused, .hmsWarning])
        p.hms = []
        _ = engine.observe(p, at: now + 10)
        p.hms = [cover]
        #expect(engine.observe(p, at: now + 61).map(\.code) == [cover.id])
    }

    @Test func unrelatedWarningStillArrivesAndNewJobDropsPurge() {
        var p = PrinterSnapshot(report: ["task_id":"52", "gcode_state":"RUNNING"])
        var engine = EventEngine()
        _ = engine.observe(p, at: now)
        p.hms = [purge]
        _ = engine.observe(p, at: now + 1)
        let door = HMSEntry(attr: 0x0300_9600, code: 0x0003_0001)
        p.hms = [door, purge]
        #expect(engine.observe(p, at: now + 2).map(\.code) == [door.id])
        p.taskID = "53"
        p.hms = []
        #expect(engine.observe(p, at: now + 3).map(\.kind) == [.started])
        #expect(engine.tick(now: now + 60).isEmpty)
    }
}
