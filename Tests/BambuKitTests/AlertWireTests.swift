import Foundation
import Testing
@testable import BambuKit

@Test func alertAndReplacementWireCompatibility() throws {
    let legacy = #"{"online":true,"cameraPath":"/stream","framePath":"/still"}"#
    var status = try ClawprintAPI.decoder.decode(ClawprintAPI.Status.self, from: Data(legacy.utf8))
    #expect(status.printerAlerts == nil)
    status.printerAlerts = [.init(code:"0300_800C",source:"Print",message:"Check printer",level:.error,since:900)]
    status.filament = Filament()
    status.filament?.replacement = .init(bay:"128:0",layer:183,remaining:199.4,applied:true)
    let encoded = try ClawprintAPI.encoder.encode(status)
    #expect(try ClawprintAPI.decoder.decode(ClawprintAPI.Status.self, from: encoded) == status)
    let old = #"{"action":"save","revision":5}"#
    let change = try ClawprintAPI.decoder.decode(Filament.Edit.self, from: Data(old.utf8))
    #expect(change.fromRunoutLayer == nil)
}
