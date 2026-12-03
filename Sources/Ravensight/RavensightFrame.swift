import Foundation
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

// Game frames for a playtest (the platform's docs/playtest/PAUSE_HOOK_CONTRACT.md
// section 11; vectors frame in Tests/RavensightTests/Fixtures/pause-hook-vectors.json).
//
// A game that registers a frame provider (Ravensight.setPlaytestFrameProvider)
// lets the local playtest runner see it through PNGs the game takes itself,
// so the runner needs no permission to capture the screen. Frames go only to
// the runner that launched the game on the same machine, over the pause
// hook's loopback channel, in pieces of 36,864 bytes; nothing here is sent to
// Ravensight.

/// One frame of the game for a playtest: the PNG's own size in pixels and
/// its bytes.
public struct RavensightFrame {
    /// The PNG's width in pixels, 1 to 16,384.
    public var width: Int
    /// The PNG's height in pixels, 1 to 16,384.
    public var height: Int
    /// The PNG's bytes, 1 to 16,777,216 of them.
    public var png: Data

    public init(width: Int, height: Int, png: Data) {
        self.width = width
        self.height = height
        self.png = png
    }

    #if canImport(ImageIO)
    /// Encodes a CGImage as PNG at its own pixel size, or nil when it cannot
    /// be encoded.
    public init?(cgImage: CGImage) {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination), data.length > 0 else { return nil }
        self.init(width: cgImage.width, height: cgImage.height, png: data as Data)
    }
    #endif
}

/// The game's frame provider. It gets `deliver` and calls it once with the
/// frame, or with nil when it has none: at once, inside the call, or later
/// (after the next frame is drawn), from any thread. A provider that throws
/// answers no frame.
public typealias RavensightFrameProvider = (_ deliver: @escaping (RavensightFrame?) -> Void) throws -> Void

/// The limits, the chunks and the base64 of contract section 11.
enum RavensightFrameWire {
    static let chunkBytes = 36864
    static let maxBytes = 16_777_216
    static let maxSide = 16384
    static let captureGuardMs = 2000.0

    /// Sides of 1 to 16,384 pixels and 1 to 16,777,216 bytes.
    static func inLimits(_ frame: RavensightFrame) -> Bool {
        return frame.width >= 1 && frame.width <= maxSide && frame.height >= 1 && frame.height <= maxSide
            && !frame.png.isEmpty && frame.png.count <= maxBytes
    }

    /// Standard base64 (RFC 4648, `+` and `/`, padded) of bytes[start..<end].
    static func base64(_ bytes: Data, from start: Int, to end: Int) -> String {
        let lower = bytes.startIndex + start
        return bytes[lower..<(lower + (end - start))].base64EncodedString()
    }
}

/// Where a deferred provider hands its frame back: once, from any thread,
/// and only while the capture is still waiting.
final class RavensightFrameSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var open = true
    private var delivered = false
    private var image: RavensightFrame?

    func deliver(_ frame: RavensightFrame?) {
        lock.lock()
        defer { lock.unlock() }
        if !open || delivered { return }
        delivered = true
        image = frame
    }

    /// Whether the frame arrived, and the frame (nil for none).
    func take() -> (Bool, RavensightFrame?) {
        lock.lock()
        defer { lock.unlock() }
        return (delivered, image)
    }

    func shut() {
        lock.lock()
        open = false
        lock.unlock()
    }
}
