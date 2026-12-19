import Foundation

/// Preferences are local to one phone pairing. They never filter the event log,
/// printer warnings in the app or the Live Activity state machine.
public enum AlertTopic: String, CaseIterable, Codable, Sendable, Hashable {
    case started, firstLayer, finished, canceled, paused, resumed, failed
    case shortage, runoutNotice, runoutPause, emptyNozzle
    case warning, offline, autoDry

    public init(_ event: PrinterEvent) {
        switch event.kind {
        case .started: self = .started
        case .firstLayerDone: self = .firstLayer
        case .finished: self = .finished
        case .canceled: self = .canceled
        case .paused: self = event.code == "runout" ? .runoutPause : .paused
        case .resumed: self = .resumed
        case .failed: self = .failed
        case .filamentShortage: self = .shortage
        case .printingWithoutFilament: self = .emptyNozzle
        case .offlineMidPrint: self = .offline
        case .hmsWarning:
            self = Self.runout(event.code) ? .runoutNotice : .warning
        }
    }

    private static func runout(_ key: String?) -> Bool {
        guard let key else { return false }
        return HMSEntry(id: key)?.isFilamentRunout == true
    }
}

public struct AlertOptions: Codable, Equatable, Sendable {
    public var muted: Set<AlertTopic>
    public init(muted: Set<AlertTopic> = []) { self.muted = muted }

    public func allows(_ topic: AlertTopic) -> Bool { !muted.contains(topic) }
}

extension ClawprintAPI {
    /// POST /v1/notification-options. Omit options to read. A paired server
    /// identifies the caller using the existing pairing, without an APNs token.
    public struct AlertRequest: Codable, Sendable {
        public let deviceToken: String?
        public let options: AlertOptions?

        public init(deviceToken: String? = nil, options: AlertOptions? = nil) {
            self.deviceToken = deviceToken
            self.options = options
        }
    }
}
