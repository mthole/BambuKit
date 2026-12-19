import Testing
@testable import BambuKit

struct PrintNameTests {
    @Test func namesAreDecodedOnlyForDisplay() {
        let raw = "Pilot&amp;apos;s R&amp;D &quot;20&#x22; &lt;v2&gt; &#39; &#x1F680;"
        let p = PrinterSnapshot(report: ["subtask_name": .string(raw + ".gcode.3mf")])
        #expect(p.jobName == raw)
        #expect(p.jobFile == raw + ".gcode.3mf")
        #expect(PrintName.display(raw) == "Pilot's R&D \"20\" <v2> ' 🚀")
        #expect(PrintName.display("A&amp;#x27;s B&amp;amp;apos;s C&apos;s D&#8217;s") == "A's B's C's D’s")
        #expect(PrintName.display("R&D ☕️ 50% / %27 + &#169;") == "R&D ☕️ 50% / %27 + ©")
    }

    @Test func malformedReferencesAndHiddenControlsStayLiteral() {
        let odd = "&unknown; &amp &#0; &#10; &#xd800; &#x110000; &#x202e; &#x2028; &#99999999;"
        #expect(PrintName.display(odd) == odd)
        #expect(PrintName.display("A &amp; B & C") == "A & B & C")
    }
}
