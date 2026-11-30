import Foundation

/// Where the player is, for sampled positions (Level heatmaps). x and y are
/// in the game's own units, the same units as the positions on its other
/// events; level is the level's name. A sample is sent only when x and y
/// are finite and level is not empty.
public struct RavensightPosition: Equatable {
    public var x: Double
    public var y: Double
    public var level: String

    public init(x: Double, y: Double, level: String) {
        self.x = x
        self.y = y
        self.level = level
    }

    /// True when x and y are finite numbers and level has a character that
    /// is not white space.
    var isValid: Bool {
        return x.isFinite && y.isFinite
            && !level.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The event data of one sample, without rs_event_id.
    var eventData: [String: Any] {
        return ["rs_kind": "position", "rs_x": x, "rs_y": y, "level": level]
    }
}
