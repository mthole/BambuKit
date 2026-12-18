import Foundation

/// The printer owns the raw tray percentage. This separate inventory is only
/// used for a confirmed assignment when the printer reports no amount.
public struct Filament: Codable, Equatable, Sendable {
    public struct Roll: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var type: String
        public var color: String
        public var capacity: Int
        public var grams: Double
        public var percent: Int { Int((grams * 100 / Double(max(1, capacity))).rounded()) }

        public init(id: String = UUID().uuidString, name: String, type: String, color: String, capacity: Int, grams: Double) {
            self.id = id
            self.name = name
            self.type = type
            self.color = color
            self.capacity = capacity
            self.grams = grams
        }

        public func matches(_ tray: Tray) -> Bool {
            !tray.isEmpty && tray.remainPercent == nil && tray.occupied == true &&
                tray.type == type && tray.color?.uppercased() == color
        }
    }

    public struct Entry: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var date: Date
        public var note: String
        public var roll: String?
        public var delta: Double?
        public var review: Bool
        public init(_ note: String, date: Date, roll: String? = nil, delta: Double? = nil, review: Bool = false) {
            self.id = UUID().uuidString
            self.note = note
            self.date = date
            self.roll = roll
            self.delta = delta
            self.review = review
        }
    }

    /// A confirmed pause with a matching slicer extrusion estimate.
    public struct Replacement: Codable, Equatable, Sendable {
        public let bay: String
        public let layer: Int
        public let remaining: Double
        public let applied: Bool
        public init(bay: String, layer: Int, remaining: Double, applied: Bool) {
            self.bay = bay
            self.layer = layer
            self.remaining = remaining
            self.applied = applied
        }
    }
    public var replacement: Replacement?
    public var revision = 0
    public var rolls: [String: Roll] = [:]
    public var stored: [Roll] = []
    public var history: [Entry] = []
    public var trackingOwned = false
    public var dryingOwned = false
    public var trackingReady = false
    public var dryingReady = false
    public var deduct = true
    public var autoDry = false
    public var threshold = 20
    public var units: [Int] = []
    public var holds: [Int] = []
    public var reasons: [String: String] = [:]
    public var sourceFresh = false
    public struct QueuedProfile: Codable, Equatable, Sendable {
        public let start: Int
        public let rollID: String
        public let change: MaterialChange
        public init(start: Int, rollID: String, change: MaterialChange) {
            self.start = start
            self.rollID = rollID
            self.change = change
        }
    }
    public var queuedProfile: QueuedProfile?
    public init() {}

    public static func key(_ unit: Int, _ bay: Int) -> String { "\(unit):\(bay)" }

    public struct Edit: Codable, Sendable {
        public enum Action: String, Codable, Sendable { case save, replace, unload, load, deduct, drying, resume, reviewed, queueProfile, cancelProfile }
        public var runStart: Int?
        /// When present, this is the layer at which the replacement's starting
        /// weight was measured. Never infer a baseline from an arbitrary edit.
        public var fromRunoutLayer: Int?
        public var revision: Int
        public var action: Action
        public var bay: String?
        public var id: String?
        public var name: String?
        public var capacity: Int?
        public var grams: Double?
        public var enabled: Bool?
        public var threshold: Int?
        public var units: [Int]?
        public var material: String?
        public var color: String?

        public init(_ action: Action, revision: Int) {
            self.action = action
            self.revision = revision
        }
    }
}
