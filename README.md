# BambuKit

A Swift 6 package for local Bambu Lab printer reports, events and commands.

Version 0.5 reads single-nozzle temperature fields and packed H-series reports. It checks the current AMS trays before mapping a global tray number. Missing filament sensors stay unknown. A humidity level from 1 to 5 stays separate from measured relative humidity. The H2C has been used on hardware. Other report formats are covered by synthetic examples and need firmware testing.
Used by [Clawprint Server](https://github.com/mthole/clawprint-server). Independent community software, unaffiliated with Bambu Lab.

Use `PrintActivityHints` to distinguish progress from a condition that needs attention. Keep the original job name for identity checks and use the decoded name for display. During normal operation, three exact H2C mainboard codes without descriptions are available as diagnostics. A pause, failure, print error or additional detail restores normal alert handling for those reports.

Version 0.2 added `resumed` and `filamentShortage` event kinds. Update exhaustive switches before upgrading. A confirmed AMS runout includes a reason on the pause event. The application can issue a separate shortage event after comparing a matched slice against the reported capacity and the inventory. Missing capacities stay unknown.

The event rules recognize a stage-only runout. Detection while purging and a later pause for a refill can produce separate alerts. Keep calling `tick(now:)` periodically to resolve incomplete reports when no new message arrives.

## Try it offline

Run `swift test` with Swift 6.3 on macOS or Linux. The synthetic fixtures contain
no credentials, print files or real device IDs. To add the library to SwiftPM, use
`.package(url: "https://github.com/mthole/BambuKit.git", from: "0.5.0")`.

```swift
import BambuKit

var state = PrinterState()
try state.apply(data: reportData)
let printer = state.snapshot
print(printer.gcodeState, printer.ams.map(\.displayName))
```

Keep one state per printer and reset it when changing devices. A full report
replaces state, a delta merges objects and replaces arrays. Use the received
timestamp to check freshness before displaying values or authorizing controls.
The package itself never connects to the network. Applications must authenticate
and authorize clients, confirm physical actions and enforce model-specific limits.

The public package includes generic presets only. A missing mapping or missing
RFID estimate means unknown. See [NOTICE](NOTICE.md) and [MIT license](LICENSE).
