import Foundation
import Testing
@testable import BambuKit

struct PrinterFormatTests {
    private func snapshot(_ fields: [String: Any]) throws -> PrinterSnapshot {
        let data = try JSONSerialization.data(withJSONObject: fields)
        return PrinterSnapshot(report: try JSONValue(data: data))
    }

    @Test func flatSingleNozzleWithPartialUpdates() throws {
        var state = PrinterState()
        try state.apply(data: Data(#"{"print":{"command":"push_status","msg":0,"gcode_state":"RUNNING","nozzle_temper":"206.75","nozzle_target_temper":"210","bed_temper":54.5,"bed_target_temper":55,"chamber_temper":0,"mc_percent":24,"layer_num":6}}"#.utf8))
        try state.apply(data: Data(#"{"print":{"command":"push_status","msg":1,"nozzle_temper":208.5,"mc_percent":25}}"#.utf8))
        let p = state.snapshot
        #expect(p.extruders.count == 1)
        #expect(p.activeExtruder?.temperature == .init(current:208.5, target:210))
        #expect(p.activeExtruder?.hasFilament == nil && p.activeExtruder?.source == nil)
        #expect(p.percent == 25 && p.layer == 6)
        #expect(p.bed == .init(current:54.5, target:55))
        #expect(p.chamber == nil && p.ams.isEmpty)
        #expect(!p.isPrintingWithoutFilament)
    }

    @Test func flatChamberAndValidatedGlobalTray() throws {
        func report(_ tray: String) throws -> PrinterSnapshot {
            try snapshot(["gcode_state":"RUNNING", "nozzle_temper":201.0, "chamber_temper":"32.5", "ams":[
                "tray_now":tray, "tray_exist_bits":"20",
                "ams":[["id":"1","humidity":"3","tray":[["id":"1","tray_type":"PLA"]]]]
            ]])
        }
        let p = try report("5")
        #expect(p.chamber?.current == 32.5)
        #expect(p.activeExtruder?.source == TraySlot(ams:1,tray:1))
        #expect(p.ams.first?.humidityPercent == nil && p.ams.first?.humidityIndex == 3)
        #expect(p.ams.first?.supportsDrying == false)
        for slot in ["0","6","254","255","-1","65535"] {
            let q = try report(slot)
            #expect(q.activeExtruder?.source == nil)
        }
    }

    @Test func packedReportsWinAndUnknownStaysUnknown() throws {
        let p = try snapshot(["nozzle_temper":310,"chamber_temper":48,"device":[
            "extruder":["state":16,"info":[["id":0,"temp":31],["id":1,"temp":201,"snow":3]]],
            "ctc":["info":["temp":32]]
        ]])
        #expect(p.extruders.count == 2 && p.activeExtruderID == 1)
        #expect(p.activeExtruder?.temperature?.current == 201 && p.chamber?.current == 32)
        #expect(p.activeExtruder?.source == TraySlot(ams:0,tray:3))
        let missing = try snapshot(["nozzle_temper":"none","chamber_temper":-1])
        #expect(missing.extruders.isEmpty && missing.chamber == nil)
    }

    @Test func idleProUsesItsModelAndRemoteDryingFlag() throws {
        // Two idle H2C units, with different switch inputs and no active preset.
        let p = try snapshot(["fun2":"00000020","ams":["ams":[
            ["id":"0","info":"11001E03","dry_time":0,"dry_sf_reason":[],
             "dry_setting":["dry_temperature":-1,"dry_duration":-1]],
            ["id":"1","info":"10002e03","dry_time":"0","dry_sf_reason":[],
             "dry_setting":["dry_temperature":"-1","dry_duration":"-1"]],
            ["id":"128","info":"11002E04","dry_time":0]
        ]]])
        #expect(p.ams.map(\.supportsDrying) == [true,true,true])
        #expect(p.ams.allSatisfy { $0.drying == nil })
        let decoded = try JSONDecoder().decode(PrinterSnapshot.self, from: JSONEncoder().encode(p))
        #expect(decoded.ams == p.ams)
    }

    @Test func idleDryerRequiresAnUnambiguousAvailablePro() throws {
        let pro: [String: Any] = ["id":0,"info":"11001E03","dry_time":0,"dry_sf_reason":[],
                                 "dry_setting":["dry_duration":-1,"dry_temperature":-1]]
        func canDry(_ patch: [String: Any], flags: Any? = "20") throws -> Bool {
            let unit = pro.merging(patch) { _, new in new }
            var fields: [String: Any] = ["ams":["ams":[unit]]]
            fields["fun2"] = flags
            return try snapshot(fields).ams.first?.supportsDrying == true
        }
        #expect(try canDry([:], flags:"100000000000000000020"))
        for flag: Any? in [nil,"00","10",32,"nothex20","-20"] {
            #expect(try !canDry([:], flags:flag))
        }
        for value: Any in ["11001E01","11001E02","11001E04","11001E05","11001E00",
                           "11001E13","11001E23","11001E33","11001E43","11001E53",
                           "11001E63","11001E73","xyz01E03","3","000000003",3,NSNull()] {
            #expect(try !canDry(["info":value]))
        }
        #expect(try !canDry(["id":4]))
        #expect(try !canDry(["dry_time":-1]))
        #expect(try !canDry(["dry_time":NSNull()]))
        #expect(try !canDry(["dry_sf_reason":[1]]))
        #expect(try !canDry(["dry_sf_reason":NSNull()]))
        #expect(try !canDry(["dry_setting":NSNull()]))
        #expect(try !canDry(["dry_setting":["dry_duration":0,"dry_temperature":0]]))
        for info in ["11001E01", "11001E02"] {
            #expect(try !canDry(["info":info,"dry_setting":["dry_duration":4,"dry_temperature":45]]))
        }
    }

    @Test func contradictoryReportsCannotEnableIdleHeating() throws {
        func supported(_ fields: [String:Any], flags: String = "20") throws -> Bool {
            let p = try snapshot(["fun2":flags,"ams":["ams":[fields]]])
            return p.ams.first?.supportsDrying == true
        }
        for id in [0,128] {
            let unit: [String:Any] = ["id":id, "dry_setting":["dry_temperature":45,"dry_duration":4]]
            #expect(try supported(unit))
            #expect(try !supported(unit, flags:"00"))
            for bad: [String:Any] in [["dry_time":-1],["dry_time":"bad"],["dry_time":65535],
                                       ["dry_sf_reason":[6]],["dry_sf_reason":"0"],["info":"11001E01"],
                                       ["info":id == 128 ? "11001E54" : "11001E53"]] {
                #expect(try !supported(unit.merging(bad) { _, v in v }))
            }
            // Even if the printer no longer accepts new starts, keep Stop.
            let active: [String:Any] = ["id":id, "dry_time":5, "dry_sf_reason":[6]]
            #expect(try supported(active, flags:"00"))
        }
    }

    @Test func idleDetectionResetsAfterHardwareChanges() throws {
        var state = PrinterState()
        try state.apply(data: Data(#"{"print":{"command":"push_status","msg":0,"fun2":"20","ams":{"ams":[{"id":0,"info":"11001E03","dry_setting":{"dry_temperature":-1,"dry_duration":-1},"dry_time":0,"dry_sf_reason":[]}]}}}"#.utf8))
        #expect(state.snapshot.ams.first?.supportsDrying == true)
        try state.apply(data: Data(#"{"print":{"command":"push_status","msg":1,"ams":{"ams":[{"id":0,"info":"11001E23","dry_setting":{"dry_temperature":45,"dry_duration":4},"dry_time":210,"dry_sf_reason":[6]}]}}}"#.utf8))
        #expect(state.snapshot.ams.first?.drying?.minutesLeft == 210)
        try state.apply(data: Data(#"{"print":{"command":"push_status","msg":1,"ams":{"ams":[{"id":0,"info":"11001E02","dry_time":0}]}}}"#.utf8))
        #expect(state.snapshot.ams.first?.supportsDrying == false)
        #expect(state.snapshot.ams.first?.drying == nil)
    }

    @Test func reportDeterminesDryerSupport() throws {
        let p = try snapshot(["ams":["ams":[
            ["id":"0","humidity":"0","humidity_raw":"255","temp":"0.0","dry_time":0],
            ["id":"1","dry_time":"0","dry_setting":["dry_duration":4,"dry_temperature":45]],
            ["id":"2","dry_time":"65"], ["id":"128","dry_time":0]
        ]]])
        #expect(p.ams.map(\.supportsDrying) == [false,true,true,true])
        #expect(p.ams.first?.humidityIndex == nil && p.ams.first?.humidityPercent == nil)
        #expect(p.ams.first?.temperature == nil)
        #expect(p.ams[2].drying?.minutesLeft == 65)
        let again = try JSONDecoder().decode(PrinterSnapshot.self, from: JSONEncoder().encode(p))
        #expect(again.ams.map(\.supportsDrying) == p.ams.map(\.supportsDrying))
    }
    @Test func onlyFreshOptionalFieldsSurviveWholeFlatReport() throws {
        var state = PrinterState()
        let fresh = #"{"print":{"command":"push_status","gcode_state":"IDLE","mc_percent":0,"bed_temper":24,"nozzle_temper":25}}"#
        let loaded = fresh.replacingOccurrences(of: #""mc_percent":0"#, with: #""task_id":"22","mc_percent":0,"ams":{"ams":[{"id":0,"tray":[]}]},"lights_report":[{"node":"chamber_light","mode":"off"}]"#)
        try state.apply(data: Data(loaded.utf8))
        let delta = #"{"print":{"command":"push_status","nozzle_temper":26}}"#
        try state.apply(data: Data(delta.utf8))
        #expect(state.snapshot.chamberLightOn == false)
        #expect(state.snapshot.ams.count == 1 && state.snapshot.taskID == "22")
        try state.apply(data: Data(fresh.utf8))
        #expect(state.snapshot.chamberLightOn == nil)
        #expect(state.snapshot.ams.isEmpty && state.snapshot.taskID == nil)
    }

    @Test func placeholderSettingsAreNotDryers() throws {
        for bogus in [-1,0,65535] {
            let p = try snapshot(["ams":["ams":[["id":"0","dry_time":bogus,
                "dry_setting":["dry_temperature":bogus,"dry_duration":bogus]]]]])
            #expect(p.ams.first?.supportsDrying == false && p.ams.first?.drying == nil)
        }
    }

    @Test func discardImpossibleFlatTemperatures() throws {
        let p = try snapshot(["gcode_state":"RUNNING", "nozzle_temper":201, "nozzle_target_temper":"1e20",
                              "bed_temper":60, "bed_target_temper":-500, "chamber_temper":32, "chamber_target_temper":1e20])
        #expect(p.activeExtruder?.temperature?.target == 0)
        #expect(p.bed?.target == 0 && p.chamber?.target == 0)
        let missing = try snapshot(["gcode_state":"RUNNING", "nozzle_temper":1e20, "bed_temper":"1e20"])
        #expect(missing.bed == nil && missing.activeExtruder == nil)
    }
}
