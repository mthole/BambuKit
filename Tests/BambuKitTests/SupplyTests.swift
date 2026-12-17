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
