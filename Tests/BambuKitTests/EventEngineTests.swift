import Foundation
import Testing
@testable import BambuKit

/// Scenarios built from the real report, with the fields that matter changed.
@Suite struct EventEngineTests {
    let t0 = Date(timeIntervalSince1970: 1_797_440_000)

    func base() throws -> PrinterSnapshot {
        var state = PrinterState()
        state.apply(try printingFixture())
        return state.snapshot
    }

    func idle() throws -> PrinterSnapshot {
        var s = try base()
        s.gcodeState = .idle
        s.layer = 0
        s.hms = []
        return s
    }

    func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    /// Reports every 5 s from `from` through `to`, as a live printer sends them; all events.
    func feed(_ engine: inout EventEngine, _ s: PrinterSnapshot, from: TimeInterval, to: TimeInterval) -> [PrinterEvent] {
        stride(from: from, through: to, by: 5).flatMap { engine.observe(s, at: at($0)) }
    }

    /// A simulated end of a print: exactly one
    /// "finished", and nothing else, as the live service sent.
    @Test func recordedFinish() throws {
        let url = try #require(Bundle.module.url(forResource: "h2c-finish", withExtension: "jsonl", subdirectory: "Fixtures"))
        var state = PrinterState()
        var engine = EventEngine()
        var events: [PrinterEvent] = []
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            let row = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            let at = Date(timeIntervalSince1970: try #require(row["t"] as? Double))
            try state.apply(data: JSONSerialization.data(withJSONObject: try #require(row["msg"])))
            events += engine.observe(state.snapshot, at: at)
            events += engine.tick(now: at)
        }
        #expect(events.map(\.kind) == [.finished])
        #expect(events.first?.jobName == "Planter")
        #expect(events.first?.taskID != nil)
    }

    @Test func firstSnapshotOnlySetsBaseline() throws {
        var engine = EventEngine()
        #expect(engine.observe(try base(), at: t0).isEmpty) // mid-print at layer 140, HMS showing
    }

    @Test func aWholePrint() throws {
        var engine = EventEngine()
        var s = try idle()
        #expect(engine.observe(s, at: at(0)).isEmpty)

        s.gcodeState = .prepare
        #expect(engine.observe(s, at: at(10)).map(\.kind) == [.started])
        s.gcodeState = .running
        s.layer = 1
        #expect(engine.observe(s, at: at(300)).isEmpty) // PREPARE → RUNNING is not a second start
        #expect(feed(&engine, s, from: 305, to: 395).isEmpty)
        s.layer = 2
        #expect(feed(&engine, s, from: 400, to: 410).isEmpty)
        let first = engine.observe(s, at: at(415))
        #expect(first.map(\.kind) == [.firstLayerDone])
        let check = try #require(first.first)
        #expect(check.jobName == "Planter")
        #expect(check.actions == [.pause, .stop])
        #expect(engine.firstLayerChecked)
        s.layer = 3
        #expect(engine.observe(s, at: at(420)).isEmpty) // only once
        s.layer = 544
        s.gcodeState = .finish
        let done = engine.observe(s, at: at(9000))
        #expect(done.map(\.kind) == [.finished])
        #expect(done[0].urgency == .timeSensitive)
        #expect(engine.observe(s, at: at(9001)).isEmpty)
        s.gcodeState = .idle
        #expect(engine.observe(s, at: at(9500)).isEmpty)
    }


    @Test(arguments:["missing", "zero", "old layer", "inspection", "pause", "offline", "new job", "different total", "reset", "transient", "finished"])
    func noPrematureAdhesionAlert(_ path: String) throws {
        var engine = EventEngine()
        var s = try idle()
        _ = engine.observe(s, at: at(0))
        s.gcodeState = .running
        s.stage = Stage(id: 0)
        s.layer = path == "missing" ? nil : path == "zero" ? 0 : 1
        _ = engine.observe(s, at: at(1))
        var seen: [PrinterEvent] = []
        s.layer = path == "old layer" ? 544 : 2
        if path == "different total" { s.totalLayers = 1000 }
        if path == "new job" { s.jobName = "Changed job" }
        if path == "inspection" { s.stage = Stage(id: 10) }
        seen += engine.observe(s, at: at(5))
        if path == "offline" {
            seen += engine.tick(now: at(45))
            seen += engine.observe(s, at: at(50))
            seen += feed(&engine,s,from:55,to:75)
        } else {
            if path == "pause" { s.gcodeState = .pause }
            if path == "finished" { s.gcodeState = .finish }
            if path == "transient" { s.layer = 1 }
            if path == "reset" { s.layer = 0 }
            seen += feed(&engine,s,from:10,to:30)
        }
        #expect(!seen.contains { $0.kind == .firstLayerDone })
    }

    @Test func inspectionMustEndAndPrintingSettleBeforeCheck() throws {
        var engine = EventEngine()
        var s = try base()
        s.layer = 1
        s.stage = Stage(id: 0)
        _ = engine.observe(s, at: at(0))
        s.layer = 2
        s.stage = Stage(id: 10)
        #expect(feed(&engine, s, from: 5, to: 25).isEmpty)
        s.stage = Stage(id: 0)
        #expect(feed(&engine,s,from:30,to:40).isEmpty)
        let event = try #require(engine.observe(s, at: at(45)).first)
        #expect(event.kind == .firstLayerDone)
        #expect(event.title == "Check the first layer")
        #expect(feed(&engine, s, from: 50, to: 65).isEmpty)
    }

    @Test func handlesFastLayersAndAFlappingCounterOnce() throws {
        var engine = EventEngine()
        var s = try idle()
        _ = engine.observe(s, at: at(0))
        s.stage = Stage(id: 0)
        s.gcodeState = .running
        var alerts: [Int] = []
        for (i,layer) in [1,2,1,1,2,2,3,3,4,4,5,5,6].enumerated() {
            s.layer = layer
            if engine.observe(s, at: at(Double(i+1)*5)).contains(where: { $0.kind == .firstLayerDone }) {
                alerts.append(i)
            }
        }
        #expect(alerts == [7])
    }


    @Test func confirmedLayerOnANewJobAfterAnEarlierNotification() throws {
        var engine = EventEngine()
        var s = try base()
        s.stage = Stage(id: 0)
        for name in ["A","B"] {
            s.jobName = name
            s.layer = 1
            let t = name == "A" ? 0.0 : 600.0
            _ = engine.observe(s, at: at(t))
            s.layer = 2
            #expect(engine.observe(s, at: at(t+5)).isEmpty)
            #expect(engine.observe(s, at: at(t+20)).map(\.kind) == [.firstLayerDone])
        }
    }

    @Test func pausedWithTheReason() throws {
        var engine = EventEngine()
        var s = try base()
        _ = engine.observe(s, at: at(0))
        s.gcodeState = .pause
        s.stage = Stage(id: 6)
        let e = engine.observe(s, at: at(5))
        #expect(e.map(\.kind) == [.paused])
        #expect(e[0].detail == "Filament ran out.")
        #expect(e[0].body == "Layer 140/544. Filament ran out.")
        #expect(e[0].actions == [.resume, .stop])

        s.gcodeState = .running
        _ = engine.observe(s, at: at(60))
        s.gcodeState = .pause
        s.stage = Stage(id: 16)
        s.printError = PrintError(code: 0x0300_800C)
        let e2 = engine.observe(s, at: at(90))
        #expect(e2[0].detail?.contains("motion steps lost") == true) // the error beats the stage
    }

    @Test func pausedByHandSaysSo() throws {
        var engine = EventEngine()
        var s = try base()
        _ = engine.observe(s, at: at(0))
        s.gcodeState = .pause
        s.stage = Stage(id: 16)
        let e = engine.observe(s, at: at(5))
        #expect(e[0].body.hasSuffix("No reason given (paused by hand or by the print file)."))
    }

    @Test func failedVersusCanceled() throws {
        var engine = EventEngine()
        var s = try base()
        _ = engine.observe(s, at: at(0))
        s.gcodeState = .failed
        s.printError = PrintError(code: 0x0300_400C)
        let canceled = engine.observe(s, at: at(5))
        #expect(canceled.map(\.kind) == [.canceled])
        #expect(canceled[0].urgency == .passive)

        var engine2 = EventEngine()
        var s2 = try base()
        _ = engine2.observe(s2, at: at(0))
        s2.gcodeState = .failed
        s2.printError = PrintError(code: 0x0300_800C)
        let failed = engine2.observe(s2, at: at(5))
        #expect(failed.map(\.kind) == [.failed])
        #expect(failed[0].body.hasPrefix("Stopped at layer 140/544."))
    }

    @Test func newHMSWarningsOnlyAndNotIgnoredOnes() throws {
        var engine = EventEngine()
        var s = try base() // already shows the ignored AMS-power notice
        _ = engine.observe(s, at: at(0))
        #expect(engine.observe(s, at: at(1)).isEmpty)

        s.hms.append(HMSEntry(attr: 0x0300_0100, code: 0x0001_0001)) // heatbed temperature abnormal
        let e = engine.observe(s, at: at(2))
        #expect(e.map(\.kind) == [.hmsWarning])
        #expect(e[0].code == "0300_0100_0001_0001")
        #expect(e[0].detail?.contains("heatbed") == true)
        #expect(engine.observe(s, at: at(3)).isEmpty) // still showing: no repeat

        s.hms.removeLast()
        _ = engine.observe(s, at: at(4))
        s.hms.append(HMSEntry(attr: 0x0300_0100, code: 0x0001_0001))
        #expect(engine.observe(s, at: at(5)).count == 1) // cleared and back: alert again

        var fresh = EventEngine()
        var i = try idle()
        _ = fresh.observe(i, at: at(0))
        i.hms = [HMSEntry(attr: 0x0700_2500, code: 0x0002_0001)]
        #expect(fresh.observe(i, at: at(1)).isEmpty) // the ignored one appearing
    }

    @Test func offlineMidPrintOnceAfterTwoMinutes() throws {
        var engine = EventEngine()
        _ = engine.observe(try base(), at: at(0))
        #expect(engine.tick(now: at(119)).isEmpty)
        let e = engine.tick(now: at(121))
        #expect(e.map(\.kind) == [.offlineMidPrint])
        #expect(engine.tick(now: at(300)).isEmpty)

        _ = engine.observe(try base(), at: at(400)) // back
        #expect(engine.tick(now: at(530)).map(\.kind) == [.offlineMidPrint]) // and gone again
    }

    @Test func noOfflineAlertWhenIdle() throws {
        var engine = EventEngine()
        _ = engine.observe(try idle(), at: at(0))
        #expect(engine.tick(now: at(10_000)).isEmpty)
    }

    /// 2026-12-15: the right nozzle had nothing loaded and the printer printed air for hours.
    @Test func printingWithNoFilament() throws {
        var engine = EventEngine()
        engine.maxReportGap = .infinity // sparse reports here; gaps have their own test
        var s = try base()
        _ = engine.observe(s, at: at(0))
        s.activeExtruderID = 0 // the right extruder, which the fixture shows empty
        #expect(engine.observe(s, at: at(1)).isEmpty)
        #expect(engine.observe(s, at: at(40)).isEmpty)
        let e = engine.observe(s, at: at(61))
        #expect(e.map(\.kind) == [.printingWithoutFilament])
        #expect(e[0].body.hasPrefix("Layer 140/544, but no filament"))
        #expect(engine.observe(s, at: at(200)).isEmpty) // once

        s.activeExtruderID = 1 // filament back (the left is loaded)
        _ = engine.observe(s, at: at(210))
        s.activeExtruderID = 0
        _ = engine.observe(s, at: at(220))
        #expect(engine.observe(s, at: at(281)).map(\.kind) == [.printingWithoutFilament]) // re-armed
    }

    @Test func emptyNozzleWarningRequiresActualPrinting() throws {
        var s = try base()
        #expect(!s.isPrintingWithoutFilament)
        s.activeExtruderID = 0
        s.layer = 0
        s.stage = Stage(id: 13) // H2C homing, both nozzles empty
        #expect(!s.isPrintingWithoutFilament)
        s.layer = 1
        for stage in [4, 22, 24] {
            s.stage = Stage(id: stage)
            #expect(!s.isPrintingWithoutFilament)
        }
        s.stage = Stage(id: 0)
        #expect(s.isPrintingWithoutFilament)
        s.gcodeState = .pause
        #expect(!s.isPrintingWithoutFilament)
    }

    @Test func noFilamentIgnoresFilamentChangesAndLayerZero() throws {
        var engine = EventEngine()
        var s = try base()
        s.activeExtruderID = 0
        s.stage = Stage(id: 4) // changing filament
        _ = engine.observe(s, at: at(0))
        #expect(engine.observe(s, at: at(500)).isEmpty)

        s.stage = Stage(id: 0)
        s.layer = 0
        _ = engine.observe(s, at: at(600))
        #expect(engine.observe(s, at: at(900)).isEmpty)
    }

    // Second review (Codex), one test per confirmed finding.

    @Test func aNewJobSeenOnlyMidPrintStillStartsFresh() throws {
        // #2: job A alerted no-filament, then the service missed A ending and B starting.
        var engine = EventEngine()
        var a = try base()
        a.activeExtruderID = 0
        _ = engine.observe(a, at: at(0))
        #expect(feed(&engine, a, from: 5, to: 70).map(\.kind) == [.printingWithoutFilament])
        var b = a
        b.taskID = "9000"
        b.jobName = "Box"
        b.layer = 1
        #expect(engine.observe(b, at: at(600)).map(\.kind) == [.started])
        b.layer = 2
        #expect(engine.observe(b, at: at(601)).isEmpty)
        #expect(engine.observe(b, at: at(616)).isEmpty) // empty nozzle, no adhesion prompt
        #expect(feed(&engine, b, from: 620, to: 670).map(\.kind) == [.printingWithoutFilament])
    }

    @Test func aLayerLeftFromTheLastJobIsNotTheFirstLayer() throws {
        // #8: FINISH at 544, then the next job reports 544 until it resets.
        var engine = EventEngine()
        var s = try base()
        s.gcodeState = .finish
        s.layer = 544
        _ = engine.observe(s, at: at(0))
        s.gcodeState = .prepare
        #expect(engine.observe(s, at: at(10)).map(\.kind) == [.started])
        s.gcodeState = .running
        #expect(engine.observe(s, at: at(20)).isEmpty) // stale 544
        s.layer = 1
        #expect(engine.observe(s, at: at(30)).isEmpty)
        s.layer = 2
        #expect(engine.observe(s, at: at(40)).isEmpty)
        #expect(engine.observe(s, at: at(55)).map(\.kind) == [.firstLayerDone])
    }

    @Test func aCancelCodeLeftFromTheLastJobIsNotACancel() throws {
        // #3: job A was canceled; B fails with A's cancel code still showing, then its own.
        var engine = EventEngine()
        var s = try base()
        s.gcodeState = .failed
        s.printError = PrintError(code: 0x0300_400C)
        _ = engine.observe(s, at: at(0))
        s.gcodeState = .prepare
        #expect(engine.observe(s, at: at(10)).map(\.kind) == [.started])
        s.gcodeState = .running
        _ = engine.observe(s, at: at(20))
        s.gcodeState = .failed
        #expect(engine.observe(s, at: at(30)).isEmpty) // waiting for B's own error
        s.printError = PrintError(code: 0x0300_4006)
        let e = engine.observe(s, at: at(31))
        #expect(e.map(\.kind) == [.failed])
        #expect(engine.observe(s, at: at(32)).isEmpty)
    }

    @Test func aLateCancelCodeStillMeansCanceled() throws {
        var engine = EventEngine()
        var s = try base()
        _ = engine.observe(s, at: at(0))
        s.gcodeState = .failed
        #expect(engine.observe(s, at: at(1)).isEmpty)
        s.printError = PrintError(code: 0x0500_400E)
        #expect(engine.observe(s, at: at(2)).map(\.kind) == [.canceled])
    }

    @Test func aFailureWithNoReasonIsSentAfterTheWait() throws {
        var engine = EventEngine()
        var s = try base()
        _ = engine.observe(s, at: at(0))
        s.gcodeState = .failed
        #expect(engine.observe(s, at: at(1)).isEmpty)
        #expect(engine.tick(now: at(5)).isEmpty)
        #expect(engine.tick(now: at(11)).map(\.kind) == [.failed])
        #expect(engine.tick(now: at(20)).isEmpty)
    }

    @Test func aGapInReportsBreaksTheNoFilamentHold() throws {
        // #9: one empty reading, three minutes of silence, one empty reading.
        var engine = EventEngine()
        var s = try base()
        _ = engine.observe(s, at: at(0))
        s.activeExtruderID = 0
        _ = engine.observe(s, at: at(1))
        #expect(engine.observe(s, at: at(181)).isEmpty) // not 180 s of evidence: starts over
        #expect(feed(&engine, s, from: 185, to: 235).isEmpty)
        #expect(feed(&engine, s, from: 240, to: 245).map(\.kind) == [.printingWithoutFilament])
    }

    @Test func aManualPauseIsNotBlamedOnAnOldWarning() throws {
        // #12: no microSD card showing all along; the user pauses.
        var engine = EventEngine()
        var s = try base()
        s.hms.append(HMSEntry(attr: 0x0500_0100, code: 0x0003_0007))
        _ = engine.observe(s, at: at(0))
        s.gcodeState = .pause
        s.stage = Stage(id: 16)
        #expect(engine.observe(s, at: at(5)).first?.detail == nil)
    }

    @Test func aDuplicatedWarningAlertsOnce() throws {
        // #13.
        var engine = EventEngine()
        var s = try base()
        _ = engine.observe(s, at: at(0))
        s.hms += [HMSEntry(attr: 0x0300_0100, code: 0x0001_0001), HMSEntry(attr: 0x0300_0100, code: 0x0001_0001)]
        #expect(engine.observe(s, at: at(1)).count == 1)
    }

    @Test func everyEventHasTextAndUrgency() {
        for kind in PrinterEvent.Kind.allCases {
            let e = PrinterEvent(kind: kind, at: t0, jobName: "Box", layer: 3, totalLayers: 10, detail: "x", code: "0300_0100_0001_0001")
            #expect(!e.title.isEmpty)
            #expect(!e.body.isEmpty)
        }
    }
}
