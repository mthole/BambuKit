import Foundation
import Testing
@testable import BambuKit

/// A synthetic report printing Planter on the left
/// nozzle from AMS 2 tray 1, all three AMS units drying, the right extruder empty.
func printingFixture() throws -> JSONValue {
    let url = try #require(Bundle.module.url(forResource: "h2c-printing", withExtension: "json", subdirectory: "Fixtures"))
    return try JSONValue(data: Data(contentsOf: url))
}

@Suite struct SnapshotTests {
    @Test func readsTheJob() throws {
        var state = PrinterState()
        #expect(state.apply(try printingFixture()) == .status)
        let s = state.snapshot
        #expect(s.gcodeState == .running)
        #expect(s.isPrinting)
        #expect(s.jobName == "Planter")
        #expect(s.percent == 32)
        #expect(s.layer == 140)
        #expect(s.totalLayers == 544)
        #expect(s.remainingMinutes != nil)
        #expect(s.stage?.name == "Printing")
        #expect(s.printError == nil)
        #expect(s.speedLevel == 2)
        #expect(s.cameraURL == "rtsps://192.0.2.10:322/streaming/live/1")
    }

    @Test func readsPackedTemperaturesAndExtruders() throws {
        var state = PrinterState()
        state.apply(try printingFixture())
        let s = state.snapshot
        #expect(s.bed == Temperature(current: 40, target: 40))
        #expect(s.chamber?.current == 22)

        #expect(s.extruders.map(\.id) == [0, 1])
        let right = s.extruders[0], left = s.extruders[1]
        #expect(right.side == "right")
        #expect(right.hasFilament == false)
        #expect(right.source == nil)
        #expect(right.temperature == Temperature(current: 33, target: 0))
        #expect(left.hasFilament == true)
        #expect(left.source == TraySlot(ams: 1, tray: 0))
        #expect(left.temperature?.target == 220)

        #expect(s.activeExtruderID == 1)
        #expect(s.activeExtruder?.side == "left")
    }

    @Test func readsAMSUnitsAndDrying() throws {
        var state = PrinterState()
        state.apply(try printingFixture())
        let ams = state.snapshot.ams
        #expect(ams.map(\.id) == [0, 1, 128])
        #expect(ams.map(\.displayName) == ["AMS 1", "AMS 2", "AMS HT"])
        #expect(ams.map(\.kind) == [.pro, .pro, .ht])

        let pro1 = ams[0]
        #expect(pro1.humidityPercent == 13)
        #expect(pro1.humidityIndex == 5)
        #expect(pro1.trays.count == 4)
        #expect(pro1.trays[0].type == "PLA")
        #expect(pro1.trays[0].name == "PLA Matte")
        #expect(pro1.trays[0].color == "B15533FF")
        // The spool feeding the left nozzle (extruder `snow` 256 = AMS 2 tray 1): the green part on the camera.
        #expect(ams[1].trays[0].color == "61C680FF")

        let drying = try #require(pro1.drying)
        #expect(drying.temperature == 45)
        #expect(drying.hours == 24)
        #expect(drying.minutesLeft > 1000)
        #expect(ams[2].drying?.temperature == 65)
        #expect(ams[2].trays.first?.type == "PETG-CF")
        #expect(ams[2].trays.first?.remainPercent == nil) // reported as -1

        // Spools without RFID data are present, not empty (review #3): HA shows them as "?".
        #expect(pro1.trays[2].type == nil)
        #expect(pro1.trays[2].occupied == true)
        #expect(!pro1.trays[2].isEmpty)
        #expect(ams[1].trays[3].occupied == true)
        #expect(ams[2].trays[0].occupied == true)
    }

    @Test func decodesHMS() throws {
        var state = PrinterState()
        state.apply(try printingFixture())
        let hms = try #require(state.snapshot.hms.first)
        #expect(hms.id == "0700_2500_0002_0001")
        #expect(hms.module == "AMS")
        #expect(hms.severity == .serious)
        #expect(hms.text?.contains("printer power for drying") == true)
    }

    @Test func snapshotRoundTripsThroughJSON() throws {
        var state = PrinterState()
        state.apply(try printingFixture())
        let s = state.snapshot
        let data = try JSONEncoder().encode(s)
        #expect(try JSONDecoder().decode(PrinterSnapshot.self, from: data) == s)
    }
}

@Suite struct ErrorTests {
    @Test func printErrorTextAndCancel() {
        let stepLoss = PrintError(code: 0x0300_800C)
        #expect(stepLoss.id == "0300_800C")
        #expect(stepLoss.text?.contains("motion steps lost") == true)
        #expect(!stepLoss.isCancel)
        #expect(PrintError(code: 0x0300_400C).isCancel)
        #expect(PrintError(code: 0x0500_400E).isCancel)
    }

    @Test func severityOrder() {
        #expect(HMSEntry.Severity.fatal > .serious)
        #expect(HMSEntry.Severity.serious > .common)
        #expect(HMSEntry.Severity.common > .unknown) // a strict order (review #13)
        #expect(HMSEntry.Severity.unknown > .info)
    }

    @Test func amsHTModuleAndEmptyTexts() {
        #expect(HMSEntry(attr: 0x1800_2000, code: 0x0002_0001).module == "AMS HT") // review #8
        #expect(PrintError(code: 0x0500_8030).text == nil) // empty in Bambu's table (review #14)
    }
}
