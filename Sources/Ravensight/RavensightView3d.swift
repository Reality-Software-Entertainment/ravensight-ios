import Foundation

// The 3D view for a playtest (the platform's docs/playtest/PAUSE_HOOK_CONTRACT.md
// section 9; vectors view3d in Tests/RavensightTests/Fixtures/pause-hook-vectors.json).
//
// A game that registers a view provider (Ravensight.setPlaytestViewProvider)
// lets the local playtest runner read its camera, its player body and its
// level bounds through the pause hook, to find a player stuck on geometry or
// fallen out of the world, a camera inside a wall or upside down, and moves
// that make no progress. It is answered only to the runner that launched the
// game on the same machine; nothing here is sent to Ravensight.

/// The game's 3D view for a playtest, in metres with Y up.
public struct RavensightView3d {
    /// The camera the player sees through.
    public struct Camera {
        /// Three numbers: x, y, z.
        public var position: [Double]
        /// Three numbers. Need not be unit length; the SDK scales it.
        public var forward: [Double]
        /// Three numbers. Need not be unit length; the SDK scales it.
        public var up: [Double]
        /// Solid geometry within the camera's near plane distance, not
        /// counting the player or what the camera rides on.
        public var obstructed: Bool
        /// The obstructing object's name, sent only while obstructed.
        public var obstructedBy: String?

        public init(position: [Double], forward: [Double], up: [Double], obstructed: Bool = false, obstructedBy: String? = nil) {
            self.position = position
            self.forward = forward
            self.up = up
            self.obstructed = obstructed
            self.obstructedBy = obstructedBy
        }
    }

    /// The tracked player body.
    public struct Player {
        public var name: String
        /// Three numbers: x, y, z.
        public var position: [Double]
        /// Three numbers, metres per second.
        public var velocity: [Double]
        /// It stands on a floor.
        public var grounded: Bool
        /// A wall blocked it since the previous read; false when the game cannot tell.
        public var againstWall: Bool

        public init(name: String, position: [Double], velocity: [Double], grounded: Bool, againstWall: Bool = false) {
            self.name = name
            self.position = position
            self.velocity = velocity
            self.grounded = grounded
            self.againstWall = againstWall
        }
    }

    /// The axis aligned bounds of the level's static solid geometry.
    public struct World {
        /// Three numbers.
        public var min: [Double]
        /// Three numbers.
        public var max: [Double]

        public init(min: [Double], max: [Double]) {
            self.min = min
            self.max = max
        }
    }

    public var camera: Camera
    /// Nil when the game tracks no player body.
    public var player: Player?
    /// Nil when the game does not know its level bounds.
    public var world: World?
    /// The game's own pause (a pause menu), never the playtest's pause.
    public var gamePaused: Bool

    public init(camera: Camera, player: Player? = nil, world: World? = nil, gamePaused: Bool = false) {
        self.camera = camera
        self.player = player
        self.world = world
        self.gamePaused = gamePaused
    }
}

/// What the SDK sends for a view (contract section 9, "What an SDK sends";
/// vectors view3d.encode).
enum RavensightView3dWire {
    static let maxBytes = 4096
    static let maxNameChars = 64
    static let maxAbs = 1_000_000.0
    static let minDirection = 0.000001
    static let decimals = 3

    /// Rounded to 3 decimals, half away from zero, never -0.
    static func round3(_ value: Double) -> Double {
        return (value * 1000).rounded(.toNearestOrAwayFromZero) / 1000 + 0.0
    }

    /// No control characters (below U+0020, and U+007F), at most 64 Unicode
    /// scalars.
    static func cleanName(_ value: String?) -> String {
        guard let value = value else { return "" }
        var scalars = String.UnicodeScalarView()
        for s in value.unicodeScalars where s.value >= 0x20 && s.value != 0x7f {
            if scalars.count >= maxNameChars { break }
            scalars.append(s)
        }
        return String(scalars)
    }

    private final class Check {
        var bad = false

        func vector(_ v: [Double]) -> [Double] {
            guard v.count == 3, v.allSatisfy({ $0.isFinite && abs($0) <= RavensightView3dWire.maxAbs }) else {
                bad = true
                return [0, 0, 0]
            }
            return v.map(RavensightView3dWire.round3)
        }

        func unit(_ v: [Double]) -> [Double] {
            _ = vector(v)
            if bad { return [0, 0, 0] }
            let length = (v[0] * v[0] + v[1] * v[1] + v[2] * v[2]).squareRoot()
            guard length.isFinite, length >= RavensightView3dWire.minDirection else {
                bad = true
                return [0, 0, 0]
            }
            return v.map { RavensightView3dWire.round3($0 / length) }
        }
    }

    /// The view3d object to answer, or nil when there is no view to send.
    static func encode(_ view: RavensightView3d?) -> [String: Any]? {
        guard let view = view else { return nil }
        let check = Check()
        let c = view.camera
        var camera: [String: Any] = [
            "position": check.vector(c.position),
            "forward": check.unit(c.forward),
            "up": check.unit(c.up),
            "obstructed": c.obstructed,
        ]
        if c.obstructed {
            let by = cleanName(c.obstructedBy)
            if !by.isEmpty { camera["obstructed_by"] = by }
        }
        var out: [String: Any] = ["camera": camera]
        if let p = view.player {
            let name = cleanName(p.name)
            out["player"] = [
                "name": name.isEmpty ? "player" : name,
                "position": check.vector(p.position),
                "velocity": check.vector(p.velocity),
                "grounded": p.grounded,
                "against_wall": p.againstWall,
            ] as [String: Any]
        }
        if let w = view.world {
            let min = check.vector(w.min)
            let max = check.vector(w.max)
            if (0..<3).allSatisfy({ min[$0] <= max[$0] }) {
                out["world"] = ["min": min, "max": max]
            }
        }
        out["game_paused"] = view.gamePaused
        if check.bad { return nil }
        guard let data = try? JSONSerialization.data(withJSONObject: out, options: []), data.count <= maxBytes else { return nil }
        return out
    }

    /// Reads the provider for a state request: its encoded view, or nil when
    /// it has none, throws, or gives something that cannot be sent.
    static func answer(_ provider: () throws -> RavensightView3d?) -> [String: Any]? {
        guard let view = try? provider() else { return nil }
        return encode(view)
    }
}
