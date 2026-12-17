import Testing
@testable import BambuKit

struct StandaloneTests {
    @Test func nativeDoorAndMapping() {
        let p = PrinterSnapshot(report: ["stat":"800000", "plate_idx":"2", "mapping":[256,65535,32768,3,99,999999,-1]])
        #expect(p.doorOpen == true)
        #expect(p.plateIndex == 2)
        #expect(p.filamentSlots == [TraySlot(ams:1,tray:0),nil,TraySlot(ams:128,tray:0),TraySlot(ams:0,tray:3),nil,nil,nil])
        #expect(PrinterSnapshot(report:["stat":"0"]).doorOpen == false)
        #expect(PrinterSnapshot(report:["stat":"xyz"]).doorOpen == nil)
        #expect(PrinterSnapshot(report:["mapping":[]]).filamentSlots == nil)
    }
    @Test func oneProOneHT() {
        let p = PrinterSnapshot(report: ["ams":["tray_exist_bits":"10001","ams":[
            ["id":"0","tray":[["id":"0","drying_temp":"50","drying_time":6],["id":"1"],["id":"2"],["id":"3"]]],
            ["id":"128","tray":[["id":"0"]]]
        ]]])
        #expect(p.ams.map(\.kind) == [.pro,.ht])
        #expect(p.ams[0].trays.map(\.occupied) == [true,false,false,false])
        #expect(p.ams[1].trays[0].occupied == true)
        #expect(p.ams[0].trays[0].dryingDegrees == 50)
        #expect(p.ams[0].trays[0].dryingHours == 6)
    }
}
