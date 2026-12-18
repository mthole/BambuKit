import Foundation

/// What the service and the app say to each other over HTTP (`/v1/...`). The app sends a
/// bearer token on every request; the camera paths carry their own key in the path instead,
/// because a video player can't add headers.
public enum ClawprintAPI {
    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// A single occurrence, not a permanent mute for a diagnostic code.
    public struct PrinterAlert: Codable, Equatable, Sendable, Identifiable {
        public enum Level: String, Codable, Sendable { case info, warning, error }
        public let id: UUID
        public let code: String
        public let source: String
        public let message: String
        public let level: Level
        public let since: Int
        public var dismissed: Bool

        public init(id: UUID = UUID(), code: String, source: String, message: String,
                    level: Level, since: Int, dismissed: Bool = false) {
            self.id = id
            self.code = code
            self.source = source
            self.message = message
            self.level = level
            self.since = since
            self.dismissed = dismissed
        }
    }

    /// POST /v1/alerts. Acknowledgements only affect Clawprint.
    public struct AlertChange: Codable, Sendable {
        public let id: UUID
        public let dismissed: Bool
        public init(id: UUID, dismissed: Bool) {
            self.id = id
            self.dismissed = dismissed
        }
    }

    /// `GET /v1/state`.
    public struct Status: Codable, Sendable, Equatable {
        /// Nil until the first report since the service started.
        public var printer: PrinterSnapshot?
        /// A report within the last 2 minutes.
        public var online: Bool
        public var lastReportAt: Date?
        /// Path of the live HLS stream (`/camera/<key>/stream.m3u8`), relative to the service.
        public var cameraPath: String
        /// Path of a current still frame.
        public var framePath: String
        /// For a foreground rejoin, only for the requested APNs environment and current print.
        public var activityChannel: String?
        public var filament: Filament?
        public var pickedUp: Bool?
        /// Feature flags for self-hosted installations. Omitted by legacy servers.
        public var serverFeatures: [String]?
        public var printerName: String?
        /// Nil on an older server. An empty array is clear only with a current report.
        public var printerAlerts: [PrinterAlert]?
        /// The local server can read and save this phone's alert choices.
        public var supportsAlertOptions: Bool?
        /// Only true after a verified first-layer transition for this job.
        public var firstLayerChecked: Bool?

        /// Hide only the completed job. Events and reconciliation use the original snapshot.
        public var displayPrinter: PrinterSnapshot? {
            guard pickedUp == true, var p = printer, p.gcodeState == .finish else { return printer }
            p.gcodeState = .idle
            p.jobName = nil
            p.percent = nil
            p.remainingMinutes = nil
            p.layer = nil
            p.totalLayers = nil
            return p
        }

        public init(printer: PrinterSnapshot?, online: Bool, lastReportAt: Date?, cameraPath: String, framePath: String) {
            self.printer = printer
            self.online = online
            self.lastReportAt = lastReportAt
            self.cameraPath = cameraPath
            self.framePath = framePath
        }
    }

    /// `POST /v1/devices`: a phone registering for pushes. Send it again whenever a token
    /// changes; fields left nil keep what the service has.
    public struct DeviceRegistration: Codable, Sendable, Equatable {
        public var token: String
        /// "sandbox" for Xcode builds, "production" for TestFlight.
        public var environment: String
        public var name: String?
        public var pushToStartToken: String?
        public var activityToken: String?

        public init(token: String, environment: String, name: String? = nil, pushToStartToken: String? = nil, activityToken: String? = nil) {
            self.token = token
            self.environment = environment
            self.name = name
            self.pushToStartToken = pushToStartToken
            self.activityToken = activityToken
        }
    }

    /// The body of an error response.
    public struct Problem: Codable, Sendable, Equatable {
        public var error: String
        public init(error: String) { self.error = error }
    }
}
