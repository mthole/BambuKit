import Foundation
import Testing
@testable import BambuKit

@Suite struct SupplyTests {
    @Test func onlyUseReportedMassForTaggedSpools() {
        let s = PrinterSnapshot(report:["s_obj":[4],"ams":["tray_exist_bits":"7","ams":[
            ["id":"0","tray":[
                ["id":"0","tray_type":"PLA","tray_weight":"750","tag_uid":"A000000000000001","tray_uuid":"00000000000000000000000000000000","remain":32],
                ["id":"1","tray_type":"PLA","tray_weight":"1000","tag_uid":"0000000000000000","tray_uuid":"00000000000000000000000000000000","remain":-1],
                ["id":"2","tray_type":"PLA","tray_weight":"0","tag_uid":"FF00000000000000","tray_uuid":"00000000000000000000000000000000","remain":0]]]]]])
        #expect(s.ams[0].trays.map(\.capacityGrams) == [750,nil,nil])
        #expect(s.skippedObjects == true)
        #expect(PrinterSnapshot(report:["s_obj":[]]).skippedObjects == false)
        #expect(PrinterSnapshot(report:[:]).skippedObjects == nil)
    }

    @Test func aRunoutPauseAndResumeGenerateOneAlertEach() {
        var p = PrinterSnapshot(report:["task_id":"45","subtask_name":"Box","gcode_state":"RUNNING","mc_print_line_number":0])
        var engine = EventEngine()
        let now = Date.now
        _ = engine.observe(p,at:now)
        p.gcodeState = .pause
        p.printError = PrintError(code:0x1800_8011)
        p.hms = [HMSEntry(attr:0x1800_2000,code:0x0002_0001)]
        let events = engine.observe(p, at:now + 1)
        #expect(events.map(\.kind) == [.paused])
        #expect(events[0].title == "Out of filament")
        #expect(events[0].actions == [.resume,.stop])
        #expect(p.reportedRunout)
        #expect(engine.observe(p,at:now + 5).isEmpty)
        p.gcodeState = .running
        p.hms = []
        p.printError = nil
        #expect(engine.observe(p,at:now + 6).map(\.kind) == [.resumed])
        #expect(engine.observe(p,at:now + 8).isEmpty)
        p.gcodeState = .pause
        _ = engine.observe(p,at:now + 9)
        p.gcodeState = .running
        p.taskID = "46"
        #expect(engine.observe(p,at:now + 10).map(\.kind) == [.started])
    }

    @Test func stageOnlyRunoutProtectsTheRollAndClassifiesThePause() {
        var p = PrinterSnapshot(report:["task_id":"51","subtask_name":"Stand","gcode_state":"RUNNING","stg_cur":0])
        var engine = EventEngine()
        let now = Date.now
        _ = engine.observe(p,at:now)
        p.stage = Stage(id:6)
        #expect(!p.reportedRunout)
        p.gcodeState = .pause
        let events = engine.observe(p, at:now + 1)
        #expect(p.reportedRunout)
        #expect(events.count == 1 && events.first?.code == "runout")
        #expect(events.first?.title == "Out of filament")
        p.printError = PrintError(code:0x1800_8011)
        p.hms = [HMSEntry(attr:0x1800_2000,code:0x0002_0001)]
        #expect(engine.observe(p,at:now + 2).isEmpty)
        p.hms = []
        p.printError = PrintError(code:0x0300_800C)
        #expect(!p.reportedRunout)
        p.printError = nil
        p.stage = Stage(id:32)
        #expect(!p.reportedRunout)
    }

    @Test func pauseReasonCanFollowTheStateChange() {
        var p = PrinterSnapshot(report:["task_id":"52","subtask_name":"Stand","gcode_state":"RUNNING","stg_cur":0])
        var engine = EventEngine()
        let now = Date.now
        _ = engine.observe(p,at:now)
        p.gcodeState = .pause
        #expect(engine.observe(p,at:now + 1).isEmpty)
        p.stage = Stage(id:6)
        let events = engine.observe(p,at:now + 2)
        #expect(events.map(\.kind) == [.paused] && events.first?.code == "runout")
        #expect(engine.tick(now:now + 6).isEmpty)
        p.gcodeState = .running
        p.stage = Stage(id:0)
        #expect(engine.observe(p,at:now + 7).map(\.kind) == [.resumed])
        p.gcodeState = .pause
        #expect(engine.observe(p,at:now + 11).isEmpty)
        #expect(engine.tick(now:now + 15).map(\.kind) == [.paused])
        #expect(engine.tick(now:now + 16).isEmpty)
        #expect(engine.observe(p,at:now + 17).isEmpty)
    }

    @Test func anUnconfirmedPauseNeverLeaksIntoAnotherPrint() {
        var p = PrinterSnapshot(report:["task_id":"63","subtask_name":"Stand","gcode_state":"RUNNING"])
        var engine = EventEngine()
        let now = Date.now
        _ = engine.observe(p,at:now)
        p.gcodeState = .pause
        #expect(engine.observe(p,at:now + 1).isEmpty)
        p.taskID = "64"
        p.gcodeState = .running
        #expect(engine.observe(p,at:now + 2).map(\.kind) == [.started])
        #expect(engine.tick(now:now + 10).isEmpty)
    }

    @Test func reportedRunoutBeforePauseAndAfterAClearedError() {
        let now = Date.now
        var p = PrinterSnapshot(report:["task_id":"11","subtask_name":"Base","gcode_state":"RUNNING"])
        var engine = EventEngine()
        _ = engine.observe(p,at:now)
        let notice = HMSEntry(attr:0x1800_2000,code:0x0002_0001)
        p.hms = [notice]
        #expect(engine.observe(p,at:now + 1).isEmpty)
        p.gcodeState = .pause
        #expect(engine.observe(p,at:now + 2).map(\.code) == ["runout"])
        #expect(engine.tick(now:now + 5).isEmpty)
        p.gcodeState = .running
        p.hms = []
        #expect(engine.observe(p,at:now + 6).map(\.kind) == [.resumed])
        p.hms = [notice]
        #expect(engine.observe(p,at:now + 7).isEmpty)
        #expect(engine.tick(now:now + 10).map(\.kind) == [.hmsWarning])
        #expect(engine.observe(p,at:now + 12).isEmpty)
        p.hms = []
        p.gcodeState = .idle
        let fault = PrintError(code:0x1800_8011)
        p.printError = fault
        _ = engine.observe(p,at:now + 20)
        p.taskID = "12"
        p.gcodeState = .running
        _ = engine.observe(p,at:now + 25)
        p.printError = nil
        _ = engine.observe(p,at:now + 27)
        p.gcodeState = .pause
        p.printError = fault
        #expect(engine.observe(p,at:now + 29).map(\.code) == ["runout"])
    }

    @Test func runoutCodesAreScoped() {
        #expect(PrintError(code:0x0701_801A).isFilamentRunout)
        #expect(!PrintError(code:0x0701_801C).isFilamentRunout)
        #expect(!PrintError(code:0x0500_8011).isFilamentRunout)
        #expect(!HMSEntry(attr:0x0700_2500,code:0x0002_0001).isFilamentRunout)
        #expect(HMSEntry(attr:0x0700_2100,code:0x0002_0001).isFilamentRunout)
        let s = PrinterEvent(kind:.filamentShortage,at:.now,detail:"AMS 1 needs 40 g more.")
        #expect(s.actions.isEmpty && !s.wantsSnapshot && s.urgency == .timeSensitive)
        #expect(s.body.contains("40 g"))
    }
}
