import XCTest
import Foundation
import CryptoKit
#if canImport(ImageIO)
import CoreGraphics
#endif
@testable import Ravensight

/// Game frames for a playtest (contract section 11) against the frame section
/// of the shared vectors (Fixtures/pause-hook-vectors.json).
final class RavensightFrameTests: XCTestCase {
    private typealias Obj = [String: Any]
    private struct ProviderFailed: Error {}

    private let frameMs = 16.0
    private let maxWaitMs = 2100.0

    private func frameVectors() throws -> Obj {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "pause-hook-vectors", withExtension: "json", subdirectory: "Fixtures"))
        let all = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Obj)
        return try XCTUnwrap(all["frame"] as? Obj)
    }

    /// The vectors' image: `length` bytes where byte i is (i * 7 + 3) mod 256.
    private func imageBytes(_ length: Int) -> Data {
        return Data((0..<length).map { UInt8(($0 * 7 + 3) % 256) })
    }

    private func sha256Hex(_ data: Data) -> String {
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Deliveries waiting for the next engine frame (after_frame).
    private final class Later {
        var pending: [() -> Void] = []
        func run() {
            let due = pending
            pending.removeAll()
            for deliver in due { deliver() }
        }
    }

    private func provider(for row: Obj, later: Later) -> RavensightFrameProvider? {
        var frame: RavensightFrame?
        if let image = row["image"] as? Obj, let w = image["width"] as? Int, let h = image["height"] as? Int, let n = image["length"] as? Int {
            frame = RavensightFrame(width: w, height: h, png: imageBytes(n))
        }
        let deferred = row["delivery"] as? String == "after_frame"
        let give: (@escaping (RavensightFrame?) -> Void, RavensightFrame?) -> Void = { deliver, value in
            if deferred { later.pending.append { deliver(value) } } else { deliver(value) }
        }
        switch row["provider"] as? String {
        case "image": return { deliver in give(deliver, frame) }
        case "nothing": return { deliver in give(deliver, nil) }
        case "throws": return { _ in throw ProviderFailed() }
        case "never": return { _ in }
        default: return nil
        }
    }

    /// Sends one request and runs 16 ms frames until it is answered (2,100 ms at most).
    private func exchange(_ core: RavensightTimeCore, _ later: Later, _ request: Obj, _ where_: String) -> (Obj?, Double) {
        let pausedBefore = core.paused
        let scaleBefore = core.scale
        var answer = core.handle(request)
        var waited = 0.0
        while answer == nil && waited < maxWaitMs {
            core.frame(realMs: frameMs)
            waited += frameMs
            later.run()
            answer = core.take().first { RavensightPlaytestControl.integer($0["id"]) == RavensightPlaytestControl.integer(request["id"]) }
        }
        XCTAssertNotNil(answer, "\(where_): no answer within \(maxWaitMs) ms")
        // Neither form changes the pause or the scale.
        XCTAssertEqual(core.paused, pausedBefore, "\(where_): paused unchanged")
        XCTAssertEqual(core.scale, scaleBefore, "\(where_): scale unchanged")
        return (answer, waited)
    }

    private func checkFrame(_ actual: Any?, _ expected: Any?, capture: Bool, _ where_: String) {
        if expected == nil || expected is NSNull {
            XCTAssertTrue(actual is NSNull, "\(where_): frame null, got \(String(describing: actual))")
            return
        }
        guard let a = actual as? Obj, let e = expected as? Obj else { return XCTFail("\(where_): a frame object") }
        // A capture carries the size; a chunk carries only id, offset and data.
        let keys: Set<String> = capture ? ["id", "width", "height", "bytes", "offset", "data"] : ["id", "offset", "data"]
        XCTAssertEqual(Set(a.keys), keys, "\(where_): frame keys")
        for (k, v) in e where k != "chunk_length" && k != "chunk_sha256" {
            XCTAssertEqual(RavensightPlaytestControl.integer(a[k]), RavensightPlaytestControl.integer(v), "\(where_): frame.\(k)")
        }
        guard let text = a["data"] as? String, let bytes = Data(base64Encoded: text) else { return XCTFail("\(where_): base64 data") }
        XCTAssertEqual(bytes.base64EncodedString(), text, "\(where_): canonical, padded base64")
        XCTAssertNil(text.range(of: "[^A-Za-z0-9+/=]", options: .regularExpression), "\(where_): standard alphabet")
        XCTAssertEqual(bytes.count, e["chunk_length"] as? Int, "\(where_): chunk length")
        XCTAssertEqual(sha256Hex(bytes), e["chunk_sha256"] as? String, "\(where_): chunk sha256")
    }

    func testLimits() throws {
        let l = try XCTUnwrap(try frameVectors()["limits"] as? Obj)
        XCTAssertEqual(RavensightFrameWire.chunkBytes, l["chunk_bytes"] as? Int)
        XCTAssertEqual(RavensightFrameWire.maxBytes, l["max_bytes"] as? Int)
        XCTAssertEqual(RavensightFrameWire.maxSide, l["max_side"] as? Int)
        XCTAssertEqual(RavensightFrameWire.captureGuardMs, (l["capture_guard_ms"] as? NSNumber)?.doubleValue)
        // The edges: a side of 16,384 and 16,777,216 bytes are kept, one more is not.
        let big = Data(count: RavensightFrameWire.maxBytes)
        XCTAssertTrue(RavensightFrameWire.inLimits(RavensightFrame(width: RavensightFrameWire.maxSide, height: 1, png: big)))
        XCTAssertFalse(RavensightFrameWire.inLimits(RavensightFrame(width: RavensightFrameWire.maxSide + 1, height: 1, png: big)))
        XCTAssertFalse(RavensightFrameWire.inLimits(RavensightFrame(width: 1, height: 1, png: Data(count: RavensightFrameWire.maxBytes + 1))))
    }

    func testBase64Vectors() throws {
        let rows = try XCTUnwrap(try frameVectors()["base64"] as? [Obj])
        XCTAssertFalse(rows.isEmpty)
        for row in rows {
            let hex = try XCTUnwrap(row["bytes_hex"] as? String)
            let chars = Array(hex.utf8)
            var bytes = Data()
            var i = 0
            while i + 1 < chars.count {
                bytes.append(UInt8(String(decoding: chars[i...(i + 1)], as: UTF8.self), radix: 16)!)
                i += 2
            }
            XCTAssertEqual(RavensightFrameWire.base64(bytes, from: 0, to: bytes.count), row["base64"] as? String, hex)
        }
        // A slice of Data that does not start at index 0.
        let slice = imageBytes(10)[3..<10]
        XCTAssertEqual(RavensightFrameWire.base64(slice, from: 1, to: 4), Data(imageBytes(10)[4..<7]).base64EncodedString())
    }

    func testHelloVectors() throws {
        let rows = try XCTUnwrap(try frameVectors()["hello"] as? [Obj])
        for row in rows {
            let name = row["name"] as? String ?? ""
            let expect = try XCTUnwrap((row["expect"] as? Obj)?["capabilities"] as? [String], name)
            let view = try XCTUnwrap(row["view3d"] as? Bool, name)
            let frame = try XCTUnwrap(row["frame"] as? Bool, name)
            if row["engine_clock"] as? Bool == true {
                // Swift has no engine clock; the engine row is the callback list with frames on.
                XCTAssertEqual(RavensightPlaytestControl.helloMode(hasHandler: true, unscaledTimeStops: false, hasView: view, hasFrame: frame).capabilities, expect, name)
                continue
            }
            let handler = try XCTUnwrap(row["handler"] as? Bool, name)
            let mode = RavensightPlaytestControl.helloMode(hasHandler: handler, unscaledTimeStops: false, hasView: view, hasFrame: frame)
            XCTAssertEqual(mode.capabilities, expect, name)
            // The hello itself says the same.
            let glue = RavensightPlaytestTime()
            glue.setHandler(handler ? { _ in true } : nil, unscaledTimeStops: false)
            glue.setViewProvider(view ? { nil } : nil)
            glue.setFrameProvider(frame ? { $0(nil) } : nil)
            XCTAssertEqual(glue.describe()["capabilities"] as? [String], expect, name)
        }
    }

    func testRequestVectors() throws {
        let rows = try XCTUnwrap(try frameVectors()["requests"] as? [Obj])
        XCTAssertFalse(rows.isEmpty)
        let guardMs = try XCTUnwrap(((try frameVectors()["limits"] as? Obj)?["capture_guard_ms"] as? NSNumber)?.doubleValue)
        for row in rows {
            let name = row["name"] as? String ?? ""
            let later = Later()
            let core = RavensightTimeCore()
            core.frameProvider = provider(for: row, later: later)
            if row["start"] as? String == "paused" {
                XCTAssertNotNil(core.handle(["jsonrpc": "2.0", "id": 999, "method": "pause"])?["result"], name)
            }
            var id: Int64 = 1
            for (i, step) in (row["steps"] as? [Obj] ?? []).enumerated() {
                let where_ = "\(name) step \(i)"
                let req = try XCTUnwrap(step["request"] as? Obj, where_)
                var request: Obj = ["jsonrpc": "2.0", "id": id, "method": req["method"] ?? ""]
                id += 1
                if let params = req["params"] { request["params"] = params }
                let (answer, waited) = exchange(core, later, request, where_)
                guard let answer = answer else { continue }
                XCTAssertEqual(RavensightPlaytestControl.integer(answer["id"]), RavensightPlaytestControl.integer(request["id"]), where_)
                let expect = try XCTUnwrap(step["expect"] as? Obj, where_)
                if let code = expect["error"] as? Int {
                    XCTAssertEqual((answer["error"] as? Obj)?["code"] as? Int, code, where_)
                    XCTAssertNil(answer["result"], where_)
                    continue
                }
                let result = try XCTUnwrap(answer["result"] as? Obj, where_)
                for (k, v) in expect["result"] as? Obj ?? [:] {
                    if RavensightPlaytestControl.isBool(v) {
                        XCTAssertEqual(result[k] as? Bool, v as? Bool, "\(where_) result.\(k)")
                    } else {
                        XCTAssertEqual(RavensightPlaytestControl.number(result[k]), RavensightPlaytestControl.number(v), "\(where_) result.\(k)")
                    }
                }
                XCTAssertTrue(result.keys.contains("frame"), "\(where_): a frame key")
                checkFrame(result["frame"], expect["frame"], capture: req["params"] == nil, where_)
                if row["provider"] as? String == "never" {
                    XCTAssertGreaterThanOrEqual(waited, guardMs, "\(where_): answered at the guard, not before")
                }
                // The answer is a JSON line the channel can send, inside the line cap.
                let line = try XCTUnwrap(RavensightPlaytestControl.encode(answer), where_)
                XCTAssertLessThanOrEqual(line.count, RavensightPlaytestControl.maxLineBytes, where_)
            }
        }
    }

    func testACaptureRearmsTheWatchdogAndALateFrameIsIgnored() {
        var held: ((RavensightFrame?) -> Void)?
        let core = RavensightTimeCore()
        core.frameProvider = { held = $0 }
        _ = core.handle(["jsonrpc": "2.0", "id": 1, "method": "pause", "params": ["timeout_ms": 2500]])
        core.frame(realMs: 800)
        XCTAssertNil(core.handle(["jsonrpc": "2.0", "id": 2, "method": "frame"]))
        XCTAssertTrue(core.busy)
        // Re-armed at 800 ms, so the watchdog is due at 3,300 and the guard (2,000 ms) comes first.
        for _ in 0..<19 { core.frame(realMs: 100) }
        XCTAssertTrue(core.take().isEmpty, "still waiting at 1,900 ms")
        core.frame(realMs: 100)
        let out = core.take()
        XCTAssertEqual(out.count, 1)
        XCTAssertTrue((out.first?["result"] as? Obj)?["frame"] is NSNull)
        XCTAssertEqual((out.first?["result"] as? Obj)?["paused"] as? Bool, true, "without the re-arm the watchdog would have resumed at 2,500")
        XCTAssertFalse(core.busy)
        held?(RavensightFrame(width: 1, height: 1, png: Data([1])))
        core.frame(realMs: 16)
        XCTAssertTrue(core.take().isEmpty, "a late frame is not answered twice")
        XCTAssertEqual(core.frameId, 0, "a late frame is not kept")

        // A chunk re-arms the watchdog too.
        let quick = RavensightTimeCore()
        quick.frameProvider = { $0(RavensightFrame(width: 1, height: 1, png: Data([9]))) }
        _ = quick.handle(["jsonrpc": "2.0", "id": 1, "method": "frame"])
        _ = quick.handle(["jsonrpc": "2.0", "id": 2, "method": "pause", "params": ["timeout_ms": 1000]])
        quick.frame(realMs: 800)
        let chunk = quick.handle(["jsonrpc": "2.0", "id": 3, "method": "frame", "params": ["id": 1, "offset": 0]])
        XCTAssertEqual(((chunk?["result"] as? Obj)?["frame"] as? Obj)?["data"] as? String, "CQ==")
        quick.frame(realMs: 800)
        XCTAssertTrue(quick.paused)
        quick.frame(realMs: 300)
        XCTAssertFalse(quick.paused)
    }

    func testARefusedChunkChangesNothing() {
        let core = RavensightTimeCore()
        core.frameProvider = { $0(RavensightFrame(width: 1, height: 1, png: Data([9]))) }
        _ = core.handle(["jsonrpc": "2.0", "id": 1, "method": "pause", "params": ["timeout_ms": 1000]])
        core.frame(realMs: 800)
        for params: Obj in [["id": 1, "offset": 0], ["id": 1], ["offset": 0], ["id": NSNull(), "offset": 0], ["id": true, "offset": 0]] {
            let answer = core.handle(["jsonrpc": "2.0", "id": 2, "method": "frame", "params": params])
            XCTAssertEqual((answer?["error"] as? Obj)?["code"] as? Int, -32602, "\(params)")
        }
        core.frame(realMs: 300)
        XCTAssertFalse(core.paused, "the refused requests did not re-arm the watchdog")
    }

    func testAFrameFromAnotherThreadAndIntegralFloats() {
        let core = RavensightTimeCore()
        core.frameProvider = { deliver in
            DispatchQueue.global().async { deliver(RavensightFrame(width: 2, height: 1, png: Data([1, 2, 3]))) }
        }
        XCTAssertNil(core.handle(["jsonrpc": "2.0", "id": 1, "method": "frame"]))
        var answer: [String: Any]?
        let deadline = Date().addingTimeInterval(2)
        while answer == nil && Date() < deadline {
            usleep(2000)
            core.frame(realMs: 2)
            answer = core.take().first
        }
        XCTAssertEqual(((answer?["result"] as? Obj)?["frame"] as? Obj)?["data"] as? String, "AQID")
        let chunk = core.handle(["jsonrpc": "2.0", "id": 2, "method": "frame", "params": ["id": 1.0, "offset": 1.0]])
        XCTAssertEqual(((chunk?["result"] as? Obj)?["frame"] as? Obj)?["data"] as? String, "AgM=")
        core.frameProvider = nil
        XCTAssertEqual((core.handle(["jsonrpc": "2.0", "id": 3, "method": "frame"])?["error"] as? Obj)?["code"] as? Int, -32601)
    }

    #if canImport(ImageIO)
    func testFrameFromACGImageIsAPNGOfItsPixelSize() throws {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(data: nil, width: 3, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0.5, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 3, height: 2))
        let image = try XCTUnwrap(context.makeImage())
        let frame = try XCTUnwrap(RavensightFrame(cgImage: image))
        XCTAssertEqual(frame.width, 3)
        XCTAssertEqual(frame.height, 2)
        let png = [UInt8](frame.png)
        XCTAssertEqual(Array(png[0..<8]), [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
        // The IHDR width and height match what the frame says.
        let be = { (i: Int) -> Int in png[i..<(i + 4)].reduce(0) { $0 << 8 | Int($1) } }
        XCTAssertEqual(be(16), 3)
        XCTAssertEqual(be(20), 2)
    }
    #endif

    func testClearingTheProviderStopsOfferingFrames() {
        let glue = RavensightPlaytestTime()
        glue.setHandler({ _ in true }, unscaledTimeStops: false)
        glue.setViewProvider { nil }
        glue.setFrameProvider { $0(nil) }
        XCTAssertEqual(glue.describe()["capabilities"] as? [String], ["pause", "resume", "time_scale", "advance", "state", "view3d", "frame"])
        glue.setFrameProvider(nil)
        XCTAssertEqual((glue.describe()["capabilities"] as? [String])?.last, "view3d")
    }
}
