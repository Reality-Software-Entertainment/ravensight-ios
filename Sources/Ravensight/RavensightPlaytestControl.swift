import Foundation
import CryptoKit
import Security
#if canImport(Darwin)
import Darwin
#endif

// The playtest pause hook, game side (the platform's
// docs/playtest/PAUSE_HOOK_CONTRACT.md, version 1; vectors in
// Tests/RavensightTests/Fixtures/pause-hook-vectors.json).
//
// A Ravensight Playtest runner launching a desktop game can freeze the game's
// clock while its model decides. The runner listens on 127.0.0.1 and passes
// RAVENSIGHT_PLAYTEST_CONTROL (tcp://127.0.0.1:<port>/<nonce>) with the run's
// token and run id in the game's environment. The game connects, each side
// proves it holds the nonce by answering the other's fresh challenge with an
// HMAC (the nonce itself never crosses the socket), and only then does the
// game obey pause, resume, time_scale, advance and state.
//
// Swift has no global game clock, so this SDK cannot pause a game on its own.
// It keeps the scale the runner asks for (Ravensight.playtestTimeScale) and
// calls the game's handler (Ravensight.setPlaytestTimeHandler) when it
// changes. Without a handler the hello advertises no capabilities and the
// runner plays the game in real time, exactly as before.

/// Shared rules: the control string, the handshake proofs and JSON helpers.
enum RavensightPlaytestControl {
    static let protocolVersion = 1
    static let maxLineBytes = 65536
    static let connectAttempts = 40
    static let connectIntervalMs = 250.0
    static let capabilities = ["pause", "resume", "time_scale", "advance", "state"]

    /// The hello's pause_mode, unscaled_time and capabilities (vectors
    /// hello_modes, engine_clock false: Swift has no engine clock to pause).
    /// With a handler: "callback" and every capability. Without one nothing
    /// would stop: "none", "unknown" and no capabilities, whatever the game
    /// declared about unscaled time. With a view provider, "view3d" follows
    /// "state" (vectors view3d.hello); with a frame provider, "frame" comes
    /// last (vectors frame.hello). A "none" hello never offers either.
    static func helloMode(hasHandler: Bool, unscaledTimeStops: Bool, hasView: Bool = false, hasFrame: Bool = false) -> (pauseMode: String, unscaledTime: String, capabilities: [String]) {
        guard hasHandler else { return ("none", "unknown", []) }
        var caps = capabilities
        if hasView { caps.append("view3d") }
        if hasFrame { caps.append("frame") }
        return ("callback", unscaledTimeStops ? "stops" : "keeps_running", caps)
    }

    struct Control: Equatable {
        let port: Int
        let nonce: String
    }

    private static let prefix = Array("tcp://127.0.0.1:".utf8)

    static func isLowerHex(_ byte: UInt8) -> Bool {
        return (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102)
    }

    /// RAVENSIGHT_PLAYTEST_CONTROL, matched byte by byte against
    /// ^tcp://127\.0\.0\.1:([1-9][0-9]{0,4})/([0-9a-f]{64})$ over the whole
    /// value (a trailing newline is invalid), port at most 65535.
    static func parse(_ value: String?) -> Control? {
        guard let value = value else { return nil }
        let bytes = Array(value.utf8)
        guard bytes.count > prefix.count, Array(bytes[0..<prefix.count]) == prefix else { return nil }
        var i = prefix.count
        let start = i
        while i < bytes.count, bytes[i] >= 48, bytes[i] <= 57 { i += 1 }
        let digits = i - start
        guard digits >= 1, digits <= 5, bytes[start] != 48 else { return nil }
        guard i < bytes.count, bytes[i] == 47 else { return nil }
        let nonce = bytes[(i + 1)...]
        guard nonce.count == 64, nonce.allSatisfy(isLowerHex) else { return nil }
        guard let port = Int(String(decoding: bytes[start..<i], as: UTF8.self)), port >= 1, port <= 65535 else { return nil }
        return Control(port: port, nonce: String(decoding: nonce, as: UTF8.self))
    }

    /// Whether the channel starts: the three variables, a desktop platform and
    /// the game not having switched it off.
    static func shouldActivate(environment: [String: String], platform: String, switchedOff: Bool) -> Bool {
        if switchedOff || platform != "desktop" { return false }
        if (environment["RAVENSIGHT_PLAYTEST_TOKEN"] ?? "").isEmpty { return false }
        if (environment["RAVENSIGHT_PLAYTEST_RUN_ID"] ?? "").isEmpty { return false }
        return parse(environment["RAVENSIGHT_PLAYTEST_CONTROL"]) != nil
    }

    /// "desktop" on macOS (and a Mac Catalyst app), "mobile" elsewhere.
    static var currentPlatform: String {
        #if os(macOS) || targetEnvironment(macCatalyst)
        return "desktop"
        #else
        return "mobile"
        #endif
    }

    /// A challenge, a proof and a nonce are each exactly 64 lower case hex characters.
    static func isHex64(_ value: Any?) -> Bool {
        guard let text = value as? String else { return false }
        let bytes = Array(text.utf8)
        return bytes.count == 64 && bytes.allSatisfy(isLowerHex)
    }

    private static func hexBytes(_ hex: String) -> [UInt8] {
        let chars = Array(hex.utf8)
        var out = [UInt8]()
        out.reserveCapacity(chars.count / 2)
        func nibble(_ c: UInt8) -> UInt8 { return c <= 57 ? c - 48 : c - 87 }
        var i = 0
        while i + 1 < chars.count {
            out.append(nibble(chars[i]) << 4 | nibble(chars[i + 1]))
            i += 2
        }
        return out
    }

    /// proof(label, challenge): HMAC-SHA256 keyed with the nonce's 32 bytes
    /// over the UTF-8 bytes of label + "|" + challenge, as lower case hex.
    static func proof(nonce: String, label: String, challenge: String) -> String {
        let key = SymmetricKey(data: Data(hexBytes(nonce)))
        let mac = HMAC<SHA256>.authenticationCode(for: Data((label + "|" + challenge).utf8), using: key)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    /// Shape first, then a constant time compare of bytes of equal length.
    static func sameHex(_ a: Any?, _ b: Any?) -> Bool {
        guard isHex64(a), isHex64(b), let left = a as? String, let right = b as? String else { return false }
        let l = Array(left.utf8)
        let r = Array(right.utf8)
        guard l.count == r.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<l.count { diff |= l[i] ^ r[i] }
        return diff == 0
    }

    /// 32 bytes from the system's cryptographic generator as hex, or nil when
    /// it fails (the channel then stays off: a challenge is never weak).
    static func newChallenge() -> String? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Step 3: the game's check of the runner's answer to its hello. Returns
    /// the game_proof to send, or nil to close and resume.
    static func verifyRunnerAnswer(_ message: Any?, nonce: String, gameChallenge: String) -> String? {
        guard let m = message as? [String: Any],
              m["jsonrpc"] as? String == "2.0",
              integer(m["id"]) == 0,
              let r = m["result"] as? [String: Any],
              integer(r["protocol"]) == Int64(protocolVersion) else { return nil }
        guard sameHex(r["runner_proof"], proof(nonce: nonce, label: "runner", challenge: gameChallenge)) else { return nil }
        guard isHex64(r["runner_challenge"]), let challenge = r["runner_challenge"] as? String,
              challenge != gameChallenge else { return nil }
        return proof(nonce: nonce, label: "game", challenge: challenge)
    }

    static func isBool(_ value: Any?) -> Bool {
        guard let n = value as? NSNumber else { return false }
        return CFGetTypeID(n as CFTypeRef) == CFBooleanGetTypeID()
    }

    /// A JSON number as a Double; booleans are not numbers.
    static func number(_ value: Any?) -> Double? {
        guard !isBool(value), let n = value as? NSNumber else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }

    /// An integral JSON number (an integral float counts) as an Int64.
    static func integer(_ value: Any?) -> Int64? {
        guard let d = number(value), d.rounded(.towardZero) == d, abs(d) < 9e15 else { return nil }
        return Int64(d)
    }

    /// Strict UTF-8 then JSON: nil for anything that is not one JSON object.
    static func parseLine(_ bytes: ArraySlice<UInt8>) -> [String: Any]? {
        let text = String(decoding: bytes, as: UTF8.self)
        guard Array(text.utf8) == Array(bytes) else { return nil } // not UTF-8
        guard let value = try? JSONSerialization.jsonObject(with: Data(bytes), options: [.fragmentsAllowed]) else { return nil }
        return value as? [String: Any]
    }

    static func encode(_ message: [String: Any]) -> [UInt8]? {
        guard let data = try? JSONSerialization.data(withJSONObject: message, options: []) else { return nil }
        return Array(data) + [10]
    }
}

/// The engine neutral state machine. `apply` gets the scale the game should
/// run at (0 paused) whenever it changes and returns false to refuse it. A
/// refused runner request changes nothing; the watchdog and a lost runner
/// end the pause whatever `apply` answers (contract section 4, rules 1, 2).
final class RavensightTimeCore {
    static let timeoutDefault = 30000
    static let timeoutMin = 1000
    static let timeoutMax = 300000
    static let advanceMin = 1
    static let advanceMax = 10000
    static let guardExtra = 5000.0

    private struct Advance {
        let id: Int64
        let ms: Int
        let timeout: Int
        let startClock: Double
        let startReal: Double
        let guardMs: Double
    }

    private struct Capture {
        let id: Int64
        let startReal: Double
        let slot: RavensightFrameSlot
    }

    private let apply: ((Double) -> Bool)?
    private var out: [[String: Any]] = []
    private var realNow = 0.0
    private var watchdogAt = -1.0
    private var timeoutMs = RavensightTimeCore.timeoutDefault
    private var advance: Advance?

    private(set) var paused = false
    private(set) var scale: Double
    let initialScale: Double
    private(set) var clockMs = 0.0
    private(set) var frames: Int64 = 0
    /// The game's 3D view provider (contract section 9), or nil for none.
    var viewProvider: (() throws -> RavensightView3d?)?
    /// The game's frame provider (contract section 11), or nil for none:
    /// then `frame` is an unknown method.
    var frameProvider: RavensightFrameProvider?
    private var capture: Capture?
    private var framePng = Data()
    private var frameWidth = 0
    private var frameHeight = 0
    /// The id of the frame kept for chunks, 0 before the first capture.
    private(set) var frameId: Int64 = 0

    init(initialScale: Double = 1, apply: ((Double) -> Bool)? = nil) {
        self.scale = initialScale
        self.initialScale = initialScale
        self.apply = apply
    }

    var busy: Bool { return advance != nil || capture != nil }
    var engineScale: Double { return paused ? 0 : scale }

    func state() -> [String: Any] {
        return ["paused": paused, "scale": scale, "clock_ms": clockMs, "frame": frames]
    }

    func take() -> [[String: Any]] {
        let taken = out
        out.removeAll()
        return taken
    }

    private static func error(_ id: Any?, _ code: Int, _ message: String) -> [String: Any] {
        return ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]]
    }

    private func ok(_ id: Int64) -> [String: Any] {
        return ["jsonrpc": "2.0", "id": id, "result": state()]
    }

    private func arm(_ timeout: Int) {
        timeoutMs = timeout
        watchdogAt = realNow + Double(timeout)
    }

    /// Asks the game's handler for `target` when it changes; true when applied.
    private func ask(_ target: Double) -> Bool {
        guard let apply = apply, abs(target - engineScale) > 1e-9 else { return true }
        return apply(target)
    }

    @discardableResult
    private func move(paused newPaused: Bool, scale newScale: Double) -> Bool {
        if !ask(newPaused ? 0 : newScale) { return false }
        paused = newPaused
        scale = newScale
        return true
    }

    /// Asks the handler once and leaves the pause whatever it answers.
    /// Returns whether the handler refused.
    private func forceRun(scale newScale: Double) -> Bool {
        let refused = !ask(newScale)
        paused = false
        scale = newScale
        return refused
    }

    /// nil when the param is absent or valid (timeout set), else the error.
    private func timeoutParam(_ params: [String: Any], _ id: Int64, _ timeout: inout Int) -> [String: Any]? {
        timeout = RavensightTimeCore.timeoutDefault
        guard let raw = params["timeout_ms"] else { return nil }
        guard let t = RavensightPlaytestControl.integer(raw),
              t >= Int64(RavensightTimeCore.timeoutMin), t <= Int64(RavensightTimeCore.timeoutMax) else {
            return RavensightTimeCore.error(id, -32602, "timeout_ms out of range")
        }
        timeout = Int(t)
        return nil
    }

    /// Handles one request; returns the answer, or nil when it is deferred
    /// (advance answers from frame() once the game time has run).
    func handle(_ request: Any?) -> [String: Any]? {
        guard let r = request as? [String: Any] else { return RavensightTimeCore.error(nil, -32600, "invalid request") }
        guard let id = RavensightPlaytestControl.integer(r["id"]), let method = r["method"] as? String else {
            return RavensightTimeCore.error(r["id"], -32600, "invalid request")
        }
        var params: [String: Any] = [:]
        if let raw = r["params"] {
            guard let p = raw as? [String: Any] else { return RavensightTimeCore.error(id, -32602, "params must be an object") }
            params = p
        }
        var timeout = RavensightTimeCore.timeoutDefault
        switch method {
        case "pause":
            if let bad = timeoutParam(params, id, &timeout) { return bad }
            if !move(paused: true, scale: scale) { return RavensightTimeCore.error(id, -32000, "the game refused to pause") }
            arm(timeout)
            return ok(id)
        case "resume":
            if !move(paused: false, scale: scale) { return RavensightTimeCore.error(id, -32000, "the game refused to resume") }
            watchdogAt = -1
            return ok(id)
        case "time_scale":
            guard let s = RavensightPlaytestControl.number(params["scale"]), s > 0, s <= 1 else {
                return RavensightTimeCore.error(id, -32602, "scale must be above 0 and at most 1")
            }
            if !move(paused: paused, scale: s) { return RavensightTimeCore.error(id, -32000, "the game refused the scale") }
            return ok(id)
        case "advance":
            guard let ms = RavensightPlaytestControl.integer(params["ms"]),
                  ms >= Int64(RavensightTimeCore.advanceMin), ms <= Int64(RavensightTimeCore.advanceMax) else {
                return RavensightTimeCore.error(id, -32602, "ms out of range")
            }
            if let bad = timeoutParam(params, id, &timeout) { return bad }
            if !move(paused: false, scale: scale) { return RavensightTimeCore.error(id, -32000, "the game refused to run") }
            watchdogAt = -1
            advance = Advance(id: id, ms: Int(ms), timeout: timeout, startClock: clockMs, startReal: realNow,
                              guardMs: Double(ms) / scale + RavensightTimeCore.guardExtra)
            return nil
        case "state":
            let wantsView = params["view3d"]
            if let w = wantsView, !RavensightPlaytestControl.isBool(w) {
                return RavensightTimeCore.error(id, -32602, "view3d must be true or false")
            }
            if paused && watchdogAt >= 0 { arm(timeoutMs) }
            var result = state()
            // The 3D view: only with a provider; one that fails answers null.
            if (wantsView as? Bool) == true, let provider = viewProvider {
                result["view3d"] = RavensightView3dWire.answer(provider) ?? NSNull()
            }
            return ["jsonrpc": "2.0", "id": id, "result": result]
        case "frame":
            // Game frames (section 11): only from a game with a frame provider.
            guard let provider = frameProvider else { return RavensightTimeCore.error(id, -32601, "unknown method") }
            return handleFrame(id, params, provider)
        default:
            return RavensightTimeCore.error(id, -32601, "unknown method")
        }
    }

    /// {id, offset, data} of the current frame from `offset` (width, height
    /// and bytes too for a capture).
    private func frameChunk(_ offset: Int, withSize: Bool) -> [String: Any] {
        var f: [String: Any] = ["id": frameId, "offset": offset]
        if withSize {
            f["width"] = frameWidth
            f["height"] = frameHeight
            f["bytes"] = framePng.count
        }
        let end = min(framePng.count, offset + RavensightFrameWire.chunkBytes)
        f["data"] = RavensightFrameWire.base64(framePng, from: offset, to: end)
        return f
    }

    /// A capture's answer: a frame in limits becomes the current one,
    /// anything else is frame null and changes nothing.
    private func captureAnswer(_ id: Int64, _ image: RavensightFrame?) -> [String: Any] {
        var result = state()
        if let image = image, RavensightFrameWire.inLimits(image) {
            framePng = Data(image.png) // a copy with indices from 0
            frameWidth = image.width
            frameHeight = image.height
            frameId += 1
            result["frame"] = frameChunk(0, withSize: true)
        } else {
            result["frame"] = NSNull()
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private func finishCapture(_ image: RavensightFrame?) {
        guard let done = capture else { return }
        capture = nil
        done.slot.shut()
        out.append(captureAnswer(done.id, image))
    }

    private func handleFrame(_ id: Int64, _ params: [String: Any], _ provider: RavensightFrameProvider) -> [String: Any]? {
        let hasId = params["id"] != nil
        let hasOffset = params["offset"] != nil
        if hasId || hasOffset {
            // Integers only: an integral float is an integer (section 3), 1.5 or "1" is not.
            guard hasId, hasOffset,
                  let n = RavensightPlaytestControl.integer(params["id"]),
                  let k = RavensightPlaytestControl.integer(params["offset"]),
                  frameId != 0, n == frameId, k >= 0, k < Int64(framePng.count) else {
                return RavensightTimeCore.error(id, -32602, "id must be the current frame and offset inside it")
            }
            if paused && watchdogAt >= 0 { arm(timeoutMs) }
            var result = state()
            result["frame"] = frameChunk(Int(k), withSize: false)
            return ["jsonrpc": "2.0", "id": id, "result": result]
        }
        if paused && watchdogAt >= 0 { arm(timeoutMs) }
        let slot = RavensightFrameSlot()
        do {
            try provider { slot.deliver($0) }
        } catch {
            slot.shut()
            return captureAnswer(id, nil)
        }
        let (delivered, image) = slot.take()
        if delivered {
            slot.shut()
            return captureAnswer(id, image)
        }
        // Later: held like advance until the frame arrives or the guard runs out (checked each frame).
        capture = Capture(id: id, startReal: realNow, slot: slot)
        return nil
    }

    private func finishAdvance(cutShort: Bool) {
        guard let done = advance else { return }
        advance = nil
        move(paused: true, scale: scale)
        arm(done.timeout)
        var result = state()
        result["advanced_ms"] = clockMs - done.startClock
        if cutShort { result["cut_short"] = true }
        out.append(["jsonrpc": "2.0", "id": done.id, "result": result])
    }

    /// One frame: real milliseconds, and the game milliseconds run (worked
    /// out from the scale when nil).
    func frame(realMs: Double, scaledMs: Double? = nil) {
        realNow += realMs
        frames += 1
        clockMs += scaledMs ?? (paused ? 0 : realMs * scale)
        if let a = advance {
            if clockMs - a.startClock >= Double(a.ms) {
                finishAdvance(cutShort: false)
            } else if realNow - a.startReal >= a.guardMs {
                finishAdvance(cutShort: true)
            }
            return
        }
        if let c = capture {
            let (delivered, image) = c.slot.take()
            if delivered {
                finishCapture(image)
            } else if realNow - c.startReal >= RavensightFrameWire.captureGuardMs {
                finishCapture(nil)
            }
        }
        if paused && watchdogAt >= 0 && realNow >= watchdogAt {
            let refused = forceRun(scale: scale)
            watchdogAt = -1
            out.append(["jsonrpc": "2.0", "method": "auto_resumed",
                        "params": ["reason": "timeout", "clock_ms": clockMs, "handler_refused": refused] as [String: Any]])
        }
    }

    /// The runner is gone: the game's own clock comes back.
    func disconnectRunner() {
        advance = nil
        capture?.slot.shut()
        capture = nil
        watchdogAt = -1
        _ = forceRun(scale: initialScale)
    }
}

/// The game's end of the channel: connects to the runner on 127.0.0.1 with a
/// non-blocking socket, runs the mutual handshake, then answers requests from
/// a RavensightTimeCore. Call tick once a frame on one thread; it never blocks.
final class RavensightPlaytestChannel {
    private let port: Int
    private let nonce: String
    private let runId: String
    private let gameChallenge: String
    private let describe: () -> [String: Any]
    let core: RavensightTimeCore

    private var fd: Int32 = -1
    private var connecting = false
    private var connected = false
    private var connectStartedMs = 0.0
    private var attempts = 0
    private var nextAttemptMs = 0.0
    private var realNow = 0.0
    private var helloSent = false
    private var inbox: [UInt8] = []
    private var outbox: [UInt8] = []
    private var queue: [Any] = []

    private(set) var authenticated = false
    private(set) var closed = false

    static let maxOutboxBytes = 1 << 20

    /// describe gives the hello's sdk, sdk_version, engine, capabilities,
    /// pause_mode and unscaled_time, read when the hello is sent.
    init(port: Int, nonce: String, runId: String, core: RavensightTimeCore, gameChallenge: String,
         describe: @escaping () -> [String: Any]) {
        self.port = port
        self.nonce = nonce
        self.runId = runId
        self.core = core
        self.gameChallenge = gameChallenge
        self.describe = describe
    }

    deinit { close() }

    func helloMessage() -> [String: Any] {
        var params = describe()
        params["protocol"] = RavensightPlaytestControl.protocolVersion
        params["game_challenge"] = gameChallenge
        params["run_id"] = runId
        params["clock_ms"] = core.clockMs
        params["frame"] = core.frames
        return ["jsonrpc": "2.0", "id": 0, "method": "hello", "params": params]
    }

    /// One frame of the game.
    func tick(realMs: Double, scaledMs: Double? = nil) {
        if closed { return }
        realNow += realMs
        if !pumpSocket() { return }
        step(realMs: realMs, scaledMs: scaledMs)
        flush()
    }

    /// The frame work after any bytes were read: run the core, send its
    /// notifications and deferred answers, then serve queued requests.
    func step(realMs: Double, scaledMs: Double?) {
        if closed { return }
        core.frame(realMs: realMs, scaledMs: scaledMs)
        for message in core.take() { send(message) }
        while authenticated && !core.busy && !queue.isEmpty && !closed {
            let request = queue.removeFirst()
            if let answer = core.handle(request) { send(answer) }
        }
    }

    /// Marks the connection open and sends the hello (the socket path calls
    /// this when connect completes; tests call it without a socket).
    func didConnect() {
        connected = true
        if !helloSent {
            helloSent = true
            send(helloMessage())
        }
    }

    /// Bytes from the runner. Returns false when the channel closed.
    @discardableResult
    func receive(_ bytes: [UInt8]) -> Bool {
        if closed { return false }
        inbox.append(contentsOf: bytes)
        while true {
            guard let end = inbox.firstIndex(of: 10) else {
                if inbox.count > RavensightPlaytestControl.maxLineBytes { close(); return false }
                return true
            }
            if end > RavensightPlaytestControl.maxLineBytes { close(); return false }
            let line = inbox[0..<end]
            guard let message = RavensightPlaytestControl.parseLine(line) else { close(); return false }
            inbox.removeSubrange(0...end)
            if !authenticated {
                // Step 3: the runner must prove the nonce before anything is obeyed.
                guard let gameProof = RavensightPlaytestControl.verifyRunnerAnswer(
                    message, nonce: nonce, gameChallenge: gameChallenge) else { close(); return false }
                send(["jsonrpc": "2.0", "method": "hello_proof", "params": ["game_proof": gameProof]])
                if closed { return false }
                authenticated = true
                continue
            }
            queue.append(message)
        }
    }

    /// Bytes waiting to go to the runner (tests read and clear it).
    func takeOutbox() -> [UInt8] {
        let taken = outbox
        outbox.removeAll()
        return taken
    }

    private func send(_ message: [String: Any]) {
        if closed { return }
        guard let bytes = RavensightPlaytestControl.encode(message) else { close(); return }
        outbox.append(contentsOf: bytes)
        if outbox.count > RavensightPlaytestChannel.maxOutboxBytes { close() }
    }

    /// Ends the channel for good and gives the game its own clock back.
    func close() {
        if closed { return }
        closed = true
        core.disconnectRunner()
        queue.removeAll()
        if fd >= 0 {
            _ = Darwin.close(fd)
            fd = -1
        }
    }

    // MARK: The socket

    private func dropSocket() {
        if fd >= 0 { _ = Darwin.close(fd) }
        fd = -1
        connecting = false
    }

    private func startConnect() {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return }
        var one: Int32 = 1
        _ = setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(s, Int32(IPPROTO_TCP), TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(s, F_GETFL, 0)
        _ = fcntl(s, F_SETFL, flags | O_NONBLOCK)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = in_addr_t(UInt32(0x7f00_0001).bigEndian)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        fd = s
        connectStartedMs = realNow
        if result == 0 {
            didConnect()
        } else if errno == EINPROGRESS {
            connecting = true
        } else {
            dropSocket()
        }
    }

    /// Connects, reads and processes what arrived. False when closed.
    private func pumpSocket() -> Bool {
        if !connected {
            if fd < 0 {
                if realNow < nextAttemptMs { return true }
                if attempts >= RavensightPlaytestControl.connectAttempts { close(); return false }
                attempts += 1
                nextAttemptMs = realNow + RavensightPlaytestControl.connectIntervalMs
                startConnect()
                if !connected { return true }
            } else if connecting {
                var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let ready = poll(&p, 1, 0)
                if ready > 0 {
                    var err: Int32 = 0
                    var len = socklen_t(MemoryLayout<Int32>.size)
                    _ = getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
                    connecting = false
                    if err == 0 { didConnect() } else { dropSocket(); return true }
                } else if realNow - connectStartedMs >= RavensightPlaytestControl.connectIntervalMs {
                    dropSocket()
                    return true
                } else {
                    return true
                }
            }
        }
        if closed { return false }
        flush()
        if closed { return false }
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if n > 0 {
                if !receive(Array(buffer[0..<n])) { return false }
                continue
            }
            if n == 0 { close(); return false } // the runner closed
            if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { break }
            close()
            return false
        }
        return !closed
    }

    private func flush() {
        guard connected, fd >= 0, !outbox.isEmpty else { return }
        while !outbox.isEmpty {
            let n = outbox.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
            if n > 0 {
                outbox.removeFirst(n)
            } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) {
                return
            } else {
                close()
                return
            }
        }
    }
}

/// The SDK glue: starts the channel once, holds the game's handler and ticks
/// the channel from a main run loop timer until the game ticks it itself.
final class RavensightPlaytestTime: @unchecked Sendable {
    static let shared = RavensightPlaytestTime()

    private let lock = NSRecursiveLock()
    private var started = false
    private var handler: ((Double) -> Bool)?
    private var unscaledTimeStops = false
    private var viewProvider: (() throws -> RavensightView3d?)?
    private var frameProvider: RavensightFrameProvider?
    private var channel: RavensightPlaytestChannel?
    private var manualTicks = false
    private var timer: Timer?
    private var lastTick: TimeInterval = 0

    /// Checked once per process: the first call decides.
    func startOnce(switchedOff: Bool, environment: [String: String],
                   platform: String = RavensightPlaytestControl.currentPlatform) {
        lock.lock()
        defer { lock.unlock() }
        if started { return }
        started = true
        guard RavensightPlaytestControl.shouldActivate(environment: environment, platform: platform, switchedOff: switchedOff),
              let control = RavensightPlaytestControl.parse(environment["RAVENSIGHT_PLAYTEST_CONTROL"]),
              let challenge = RavensightPlaytestControl.newChallenge() else { return }
        let core = RavensightTimeCore(initialScale: 1, apply: { [unowned self] scale in self.apply(scale) })
        core.viewProvider = viewProvider
        core.frameProvider = frameProvider
        channel = RavensightPlaytestChannel(
            port: control.port, nonce: control.nonce, runId: environment["RAVENSIGHT_PLAYTEST_RUN_ID"] ?? "",
            core: core, gameChallenge: challenge, describe: { [unowned self] in self.describe() })
        DispatchQueue.main.async { self.scheduleTimer() }
    }

    private func apply(_ scale: Double) -> Bool {
        // No handler: the scale is only a value the game may read.
        guard let handler = handler else { return true }
        return handler(scale)
    }

    func describe() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        let v = ProcessInfo.processInfo.operatingSystemVersion
        var params: [String: Any] = [
            "sdk": "ios",
            "sdk_version": RavensightClient.sdkVersion,
            "engine": "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)",
        ]
        let mode = RavensightPlaytestControl.helloMode(
            hasHandler: handler != nil, unscaledTimeStops: unscaledTimeStops, hasView: viewProvider != nil,
            hasFrame: frameProvider != nil)
        params["capabilities"] = mode.capabilities
        params["pause_mode"] = mode.pauseMode
        params["unscaled_time"] = mode.unscaledTime
        return params
    }

    func setHandler(_ handler: ((Double) -> Bool)?, unscaledTimeStops: Bool) {
        lock.lock()
        self.handler = handler
        self.unscaledTimeStops = unscaledTimeStops
        lock.unlock()
    }

    func setViewProvider(_ provider: (() throws -> RavensightView3d?)?) {
        lock.lock()
        viewProvider = provider
        channel?.core.viewProvider = provider
        lock.unlock()
    }

    func setFrameProvider(_ provider: RavensightFrameProvider?) {
        lock.lock()
        frameProvider = provider
        channel?.core.frameProvider = provider
        lock.unlock()
    }

    var timeScale: Double {
        lock.lock()
        defer { lock.unlock() }
        return channel?.core.engineScale ?? 1
    }

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return channel.map { !$0.closed } ?? false
    }

    func tick(realDeltaMs: Double, scaledDeltaMs: Double?, manual: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if manual && !manualTicks {
            manualTicks = true
            let t = timer
            timer = nil
            DispatchQueue.main.async { t?.invalidate() }
        }
        guard let channel = channel, !channel.closed else { return }
        let real = realDeltaMs.isFinite && realDeltaMs > 0 ? realDeltaMs : 0
        let scaled = scaledDeltaMs.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        channel.tick(realMs: real, scaledMs: scaled)
    }

    private func scheduleTimer() {
        lock.lock()
        defer { lock.unlock() }
        if manualTicks || channel == nil { return }
        lastTick = ProcessInfo.processInfo.systemUptime
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [unowned self] timer in
            self.lock.lock()
            let manual = self.manualTicks
            let closed = self.channel?.closed ?? true
            self.lock.unlock()
            if manual || closed {
                timer.invalidate()
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            let dt = (now - self.lastTick) * 1000
            self.lastTick = now
            self.tick(realDeltaMs: dt, scaledDeltaMs: nil, manual: false)
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}

extension Ravensight {
    /// The scale the playtest runner wants the game to run at: 0 while
    /// paused, below 1 in slow motion, 1 otherwise (and always 1 outside a
    /// playtest run). Read it each frame and multiply your game time by it.
    public static var playtestTimeScale: Double {
        return RavensightPlaytestTime.shared.timeScale
    }

    /// True while the playtest pause hook is connected or connecting.
    public static var isPlaytestControlActive: Bool {
        return RavensightPlaytestTime.shared.isActive
    }

    /// Lets a Ravensight Playtest run pause, slow and step your game between
    /// the playtester's decisions. The handler gets the scale the game should
    /// run at (0 paused) and returns true once it applied it; false refuses
    /// the runner's request and the runner is told. A timed out pause or a
    /// lost runner still ends: the handler is called once with the running
    /// scale and playtestTimeScale goes back to it whatever it returns. Register it before or right after start(), in
    /// the same main thread turn, so the hello advertises it. Without a
    /// handler the game is never paused. The handler runs on the main thread,
    /// or on the thread that calls playtestTick(realDeltaMs:). It must not
    /// wait on another thread. unscaledTimeStops: true when nothing in the
    /// game moves on real time while paused.
    public static func setPlaytestTimeHandler(_ handler: @escaping (Double) -> Bool, unscaledTimeStops: Bool = false) {
        RavensightPlaytestTime.shared.setHandler(handler, unscaledTimeStops: unscaledTimeStops)
    }

    /// Offers the playtest runner your game's 3D view: the camera, the player
    /// body and the level bounds, in metres with Y up. The runner that
    /// launched the game on this machine reads it through the pause hook to
    /// find a player stuck on geometry or fallen out of the world, a camera
    /// inside a wall or upside down, and moves that make no progress. Nothing
    /// is sent to Ravensight. Return nil when there is no 3D view right now
    /// (a menu, a loading screen); a provider that throws counts as no view.
    /// It runs on the thread that ticks the hook (the main thread by default)
    /// and only when the runner asks. Register it before or right after
    /// start(), next to setPlaytestTimeHandler, so the hello offers it; the
    /// view is offered only with a time handler. Pass nil to remove it.
    public static func setPlaytestViewProvider(_ provider: (() throws -> RavensightView3d?)?) {
        RavensightPlaytestTime.shared.setViewProvider(provider)
    }

    /// Lets the playtest runner see your game through frames your game takes
    /// itself, so the runner needs no permission to capture the screen. The
    /// provider gets `deliver` and calls it once with a RavensightFrame (the
    /// whole drawable area at its pixel size, as PNG) or nil: at once, or
    /// later from any thread, for example after the next frame is drawn.
    /// `RavensightFrame(cgImage:)` encodes a CGImage. No frame is sent when
    /// the provider gives nil, throws, gives a side outside 1 to 16,384
    /// pixels or more than 16,777,216 bytes, or has not delivered within
    /// 2,000 ms; a later or second call of `deliver` is ignored. The runner
    /// that launched the game on this machine reads the frames over the pause
    /// hook; nothing is sent to Ravensight. It runs on the thread that ticks
    /// the hook (the main thread by default) and only when the runner asks.
    /// Register it before or right after start(), next to
    /// setPlaytestTimeHandler, so the hello offers frames; they are offered
    /// only with a time handler. Pass nil to remove it.
    public static func setPlaytestFrameProvider(_ provider: RavensightFrameProvider?) {
        RavensightPlaytestTime.shared.setFrameProvider(provider)
    }

    /// Optional: call once a frame from your game loop with the frame's real
    /// time, and the game time it ran if you know it. The first call stops
    /// the SDK's own main run loop timer, so the hook follows your frames.
    public static func playtestTick(realDeltaMs: Double, scaledDeltaMs: Double? = nil) {
        RavensightPlaytestTime.shared.tick(realDeltaMs: realDeltaMs, scaledDeltaMs: scaledDeltaMs, manual: true)
    }
}
