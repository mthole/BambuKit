import Foundation
import Testing
import BambuKit

@Suite struct AlertOptionsTests {
    @Test func defaultAllowsEverythingAndEachMuteIsIndependent() throws {
        for topic in AlertTopic.allCases {
            #expect(AlertOptions().allows(topic))
            let options = AlertOptions(muted: [topic])
            let copy = try ClawprintAPI.decoder.decode(AlertOptions.self, from: ClawprintAPI.encoder.encode(options))
            #expect(copy == options)
            #expect(!copy.allows(topic))
            #expect(AlertTopic.allCases.filter { !copy.allows($0) }.count == 1)
        }
    }

    @Test func preserveTheTwoRunoutStages() {
        func topic(_ kind: PrinterEvent.Kind, _ code: String?) -> AlertTopic {
            AlertTopic(.init(kind: kind, at: Date(), code: code))
        }
        #expect(topic(.hmsWarning, "1800_2000_0003_0001") == .runoutNotice)
        #expect(topic(.hmsWarning, "0701_2200_0002_0005") == .runoutNotice)
        #expect(topic(.hmsWarning, "1800_9700_0003_0001") == .warning)
        #expect(topic(.hmsWarning, nil) == .warning)
        #expect(topic(.paused, "runout") == .runoutPause)
        #expect(topic(.paused, nil) == .paused)
        let topics = PrinterEvent.Kind.allCases.map { topic($0, nil) }
        #expect(Set(topics) == Set(AlertTopic.allCases).subtracting([.runoutNotice, .runoutPause, .autoDry]))
    }

    @Test func unknownTopicIsNotAnImplicitReset() {
        let data = Data(#"{"options":{"muted":["bogus"]}}"#.utf8)
        #expect(throws: DecodingError.self) {
            try ClawprintAPI.decoder.decode(ClawprintAPI.AlertRequest.self, from: data)
        }
    }
}
