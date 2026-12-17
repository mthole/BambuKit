import Foundation
import Testing
@testable import BambuKit

@Suite struct MergeTests {
    @Test func objectsMergeKeyByKey() {
        let a: JSONValue = ["gcode_state": "RUNNING", "layer_num": 10, "device": ["bed": ["state": 2]]]
        let b: JSONValue = ["layer_num": 11, "device": ["ctc": ["state": 0]]]
        let m = a.merging(b)
        #expect(m["gcode_state"] == "RUNNING")
        #expect(m["layer_num"] == 11)
        #expect(m["device"]?["bed"]?["state"] == 2)
        #expect(m["device"]?["ctc"]?["state"] == 0)
    }

    @Test func arraysReplaceEvenWithIDs() {
        // Bambu sends an array whole, so a removed AMS unit or emptied tray must go away (review #2).
        let a: JSONValue = ["ams": [["id": "0", "humidity": "3", "temp": "30"], ["id": "128", "humidity": "2"]]]
        let b: JSONValue = ["ams": [["id": "0", "humidity": "4"]]]
        #expect(a.merging(b)["ams"] == [["id": "0", "humidity": "4"]])
    }

    @Test func wholeReportReplacesState() throws {
        // msg 0 is a full report: nothing from the last job may survive it (review #1).
        var state = PrinterState()
        state.apply(try printingFixture())
        state.apply(["print": ["command": "push_status", "msg": 0, "gcode_state": "IDLE", "print_error": 0]])
        let s = state.snapshot
        #expect(s.gcodeState == .idle)
        #expect(s.jobName == nil)
        #expect(s.layer == nil)
        #expect(s.hms.isEmpty)
        #expect(s.ams.isEmpty)
    }

    @Test func hostileNumbersDoNotCrash() {
        // Review #4, #9, #10: out-of-range and non-finite values read as missing.
        var state = PrinterState()
        state.apply(["print": ["command": "push_status", "msg": 0, "print_error": 1e20, "layer_num": 1e20,
                               "hms": [["attr": 4345315340, "code": 1]],
                               "ams": ["ams": [["id": "0", "temp": "NaN"]]]]])
        let s = state.snapshot
        #expect(s.printError == nil)
        #expect(s.layer == nil)
        #expect(s.hms.isEmpty)
        #expect(s.ams.first?.temperature == nil)
        #expect((try? JSONEncoder().encode(s)) != nil)
        #expect(state.apply(["print": ["command": "pause", "sequence_id": 1e20]]) != .other)
        #expect(PrintError(code: 0x0300_400C).isCancel)
        #expect(JSONValue.number(4345315340).int.flatMap(UInt32.init(exactly:)) == nil) // not truncated into a cancel
    }

    @Test func badTrayIDsDoNotCrash() {
        // Second review #1: a tray id of -1 made a negative bit index and trapped.
        var state = PrinterState()
        state.apply(["print": ["command": "push_status", "msg": 0, "ams": ["tray_exist_bits": "1",
            "ams": [["id": "0", "tray": [["id": "-1"], ["id": "0", "tray_type": "PLA"]]], ["id": "200", "tray": [["id": "0"]]]]]]])
        let ams = state.snapshot.ams
        #expect(ams.first?.trays.first(where: { $0.id == -1 })?.occupied == nil)
        #expect(ams.first?.trays.first(where: { $0.id == 0 })?.occupied == true)
    }

    @Test func noInventedExtruder() {
        // Review #6: a report without device.extruder doesn't make up a loaded right extruder.
        var state = PrinterState()
        state.apply(["print": ["command": "push_status", "msg": 1, "nozzle_temper": 222, "hw_switch_state": 2]])
        #expect(state.snapshot.extruders.isEmpty)
        #expect(state.snapshot.activeExtruderID == nil)
    }

    @Test func packedBedTemperatureFallback() {
        // Review #7.
        var state = PrinterState()
        state.apply(["print": ["command": "push_status", "msg": 0, "device": ["bed_temp": 2621480]]])
        #expect(state.snapshot.bed == Temperature(current: 40, target: 40))
    }

    @Test func arraysWithoutIDsReplace() {
        // HMS lists have no ids: a new list is the whole current set, so a cleared warning goes away.
        let a: JSONValue = ["hms": [["attr": 1, "code": 2], ["attr": 3, "code": 4]]]
        let b: JSONValue = ["hms": []]
        #expect(a.merging(b)["hms"] == [])
    }

    @Test func commandRepliesDoNotChangeState() throws {
        var state = PrinterState()
        state.apply(["print": ["command": "push_status", "gcode_state": "RUNNING", "layer_num": 3]])
        let reply = state.apply(["print": ["command": "pause", "sequence_id": "42", "result": "success"]])
        #expect(reply == .reply(command: "pause", sequenceID: "42", result: "success", reason: nil))
        #expect(state.snapshot.gcodeState == .running)
        #expect(state.reportCount == 1)
    }

    @Test func partialReportUpdatesSnapshot() throws {
        var state = PrinterState()
        state.apply(try printingFixture())
        state.apply(["print": ["command": "push_status", "msg": 1, "gcode_state": "PAUSE", "stg_cur": 6, "print_error": 0x0700_8011]])
        let s = state.snapshot
        #expect(s.gcodeState == .pause)
        #expect(s.stage?.name == "Paused: filament ran out")
        #expect(s.printError?.id == "0700_8011")
        #expect(s.ams.count == 3) // untouched by the partial report
    }

    @Test func numbersAndStringsAreRead() {
        let v: JSONValue = ["a": "43.0", "b": 5, "c": "11941E23", "d": "true"]
        #expect(v["a"]?.double == 43)
        #expect(v["a"]?.int == 43)
        #expect(v["b"]?.string == "5")
        #expect(v["c"]?.hex == 0x11941E23)
        #expect(v["d"]?.bool == true)
    }
}

@Suite struct CommandTests {
    @Test func pauseResumeStop() throws {
        #expect(try PrinterCommand.pause.payload(sequenceID: "7") == ["print": ["sequence_id": "7", "command": "pause", "param": ""]])
        #expect(try PrinterCommand.stop.payload(sequenceID: "8")["print"]?["command"] == "stop")
        #expect(try PrinterCommand.pushAll.payload(sequenceID: "1") == ["pushing": ["sequence_id": "1", "command": "pushall"]])
    }

    @Test func dryingStartMatchesHAPayload() throws {
        let p = try PrinterCommand.startDrying(ams: 128, temperature: 65, hours: 24).payload(sequenceID: "9")["print"]
        #expect(p?["command"] == "ams_filament_drying")
        #expect(p?["ams_id"] == 128)
        #expect(p?["temp"] == 65)
        #expect(p?["cooling_temp"] == 45)
        #expect(p?["duration"] == 24)
        #expect(p?["mode"] == 1)
        #expect(p?["rotate_tray"] == false)
    }

    @Test func dryingStopIsModeZero() throws {
        let p = try PrinterCommand.stopDrying(ams: 0).payload(sequenceID: "10")["print"]
        #expect(p?["mode"] == 0)
        #expect(p?["ams_id"] == 0)
        #expect(p?["cooling_temp"] == 0) // as Bambu Studio and ha-bambulab send a stop (review #16)
    }

    @Test func onlyRealAMSAddresses() {
        // Review #15: 254/255 are the external spool; negative ids are nonsense.
        for bad in [-1, 4, 127, 136, 254, 255] {
            #expect(throws: PrinterCommand.ValidationError.notAnAMS(bad)) {
                try PrinterCommand.startDrying(ams: bad, temperature: 50, hours: 2).payload(sequenceID: "1")
            }
            #expect(throws: PrinterCommand.ValidationError.notAnAMS(bad)) {
                try PrinterCommand.stopDrying(ams: bad).payload(sequenceID: "1")
            }
        }
    }

    @Test func dryingLimitsPerAMSType() {
        #expect(throws: PrinterCommand.ValidationError.temperatureOutOfRange(70, 45...65)) {
            try PrinterCommand.startDrying(ams: 0, temperature: 70, hours: 4).payload(sequenceID: "1")
        }
        #expect(throws: Never.self) {
            try PrinterCommand.startDrying(ams: 128, temperature: 85, hours: 4).payload(sequenceID: "1")
        }
        #expect(throws: PrinterCommand.ValidationError.hoursOutOfRange(25)) {
            try PrinterCommand.startDrying(ams: 1, temperature: 50, hours: 25).payload(sequenceID: "1")
        }
    }

    @Test func payloadSerializes() throws {
        let data = try PrinterCommand.chamberLight(on: true).payload(sequenceID: "3").data()
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"led_node\":\"chamber_light\""))
        #expect(text.contains("\"led_on_time\":500"))
    }
}
