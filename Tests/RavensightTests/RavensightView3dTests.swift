import XCTest
import Foundation
@testable import Ravensight

/// The 3D view for a playtest (contract section 9) against the view3d section
/// of the shared vectors (Fixtures/pause-hook-vectors.json).
final class RavensightView3dTests: XCTestCase {
    private typealias Obj = [String: Any]
    private struct ProviderFailed: Error {}

    private func view3dVectors() throws -> Obj {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "pause-hook-vectors", withExtension: "json", subdirectory: "Fixtures"))
        let all = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Obj)
        return try XCTUnwrap(all["view3d"] as? Obj)
    }

    /// A vectors number; the strings "NaN", "Infinity" and "-Infinity" stand for those numbers.
    private func number(_ value: Any?) -> Double {
        switch value as? String {
        case "NaN": return .nan
        case "Infinity": return .infinity
        case "-Infinity": return -.infinity
        default: return (value as? NSNumber)?.doubleValue ?? .nan
        }
    }

    private func vector(_ value: Any?) -> [Double] {
        return (value as? [Any] ?? []).map(number)
    }

    /// A vectors view as the typed view a game would give; nil without a camera.
    private func typed(_ value: Any?) -> RavensightView3d? {
        guard let v = value as? Obj, let c = v["camera"] as? Obj else { return nil }
        var view = RavensightView3d(
            camera: .init(position: vector(c["position"]), forward: vector(c["forward"]), up: vector(c["up"]),
                          obstructed: c["obstructed"] as? Bool ?? false, obstructedBy: c["obstructed_by"] as? String),
            gamePaused: v["game_paused"] as? Bool ?? false)
        if let p = v["player"] as? Obj {
            view.player = .init(name: p["name"] as? String ?? "", position: vector(p["position"]), velocity: vector(p["velocity"]),
                                grounded: p["grounded"] as? Bool ?? false, againstWall: p["against_wall"] as? Bool ?? false)
        }
        if let w = v["world"] as? Obj {
            view.world = .init(min: vector(w["min"]), max: vector(w["max"]))
        }
        return view
    }

    /// Exact key sets, numbers within 0.001, and JSON null for nil.
    private func same(_ actual: Any?, _ expected: Any?, _ path: String, _ fails: inout [String]) {
        if expected == nil || expected is NSNull {
            if !(actual == nil || actual is NSNull) { fails.append("\(path): want null, got \(String(describing: actual))") }
            return
        }
        if RavensightPlaytestControl.isBool(expected) {
            if !RavensightPlaytestControl.isBool(actual) || (actual as? Bool) != (expected as? Bool) {
                fails.append("\(path): want \(String(describing: expected)), got \(String(describing: actual))")
            }
            return
        }
        if let e = expected as? NSNumber {
            guard !RavensightPlaytestControl.isBool(actual), let a = actual as? NSNumber, a.doubleValue.isFinite,
                  abs(a.doubleValue - e.doubleValue) <= 0.001 + 1e-9 else {
                fails.append("\(path): want \(e), got \(String(describing: actual))")
                return
            }
            return
        }
        if let e = expected as? String {
            if (actual as? String) != e { fails.append("\(path): want \(e.debugDescription), got \(String(describing: actual))") }
            return
        }
        if let e = expected as? [Any] {
            guard let a = actual as? [Any], a.count == e.count else {
                fails.append("\(path): want \(e), got \(String(describing: actual))")
                return
            }
            for i in 0..<e.count { same(a[i], e[i], "\(path)[\(i)]", &fails) }
            return
        }
        if let e = expected as? Obj {
            guard let a = actual as? Obj else {
                fails.append("\(path): want an object, got \(String(describing: actual))")
                return
            }
            if Set(a.keys) != Set(e.keys) { fails.append("\(path): keys \(a.keys.sorted()) want \(e.keys.sorted())") }
            for (k, v) in e { same(a[k], v, "\(path).\(k)", &fails) }
            return
        }
        fails.append("\(path): unhandled \(String(describing: expected))")
    }

    func testLimits() throws {
        let l = try XCTUnwrap(try view3dVectors()["limits"] as? Obj)
        XCTAssertEqual(l["max_bytes"] as? Int, RavensightView3dWire.maxBytes)
        XCTAssertEqual(l["max_name_chars"] as? Int, RavensightView3dWire.maxNameChars)
        XCTAssertEqual(l["max_abs"] as? Double, RavensightView3dWire.maxAbs)
        XCTAssertEqual(l["min_direction_length"] as? Double, RavensightView3dWire.minDirection)
        XCTAssertEqual(l["decimals"] as? Int, RavensightView3dWire.decimals)
    }

    func testEncodeVectors() throws {
        let rows = try XCTUnwrap(try view3dVectors()["encode"] as? [Obj])
        XCTAssertGreaterThanOrEqual(rows.count, 21)
        for row in rows {
            let name = row["name"] as? String ?? ""
            let got = RavensightView3dWire.encode(typed(row["view"]))
            var fails: [String] = []
            same(got, row["expect"], "view3d", &fails)
            XCTAssertTrue(fails.isEmpty, "\(name): \(fails)")
            if let got = got {
                XCTAssertTrue(JSONSerialization.isValidJSONObject(got), name)
            }
        }
    }

    func testRoundingNeverGivesMinusZero() {
        XCTAssertEqual(RavensightView3dWire.round3(-0.0004).sign, .plus)
        XCTAssertEqual(RavensightView3dWire.round3(-0.0005), -0.001)
        XCTAssertEqual(RavensightView3dWire.round3(0.0005), 0.001)
    }

    func testNamesAreCutByUnicodeScalars() {
        let flags = String(repeating: "\u{1F600}", count: 70)
        let cut = RavensightView3dWire.cleanName(flags)
        XCTAssertEqual(cut.unicodeScalars.count, 64)
        XCTAssertEqual(RavensightView3dWire.cleanName("a\u{7f}b\u{1f}c"), "abc")
    }

    func testRequestVectors() throws {
        let rows = try XCTUnwrap(try view3dVectors()["requests"] as? [Obj])
        XCTAssertEqual(rows.count, 10)
        for row in rows {
            let name = row["name"] as? String ?? ""
            let core = RavensightTimeCore()
            switch row["provider"] as? String {
            case "view":
                let view = typed(row["view"])
                core.viewProvider = { view }
            case "no_view":
                core.viewProvider = { nil }
            case "throws":
                core.viewProvider = { throw ProviderFailed() }
            default:
                core.viewProvider = nil
            }
            if row["start"] as? String == "paused" {
                XCTAssertNotNil(core.handle(["jsonrpc": "2.0", "id": 99, "method": "pause"])?["result"], name)
            }
            let before = core.state()
            let answer = core.handle(row["request"])
            let expect = try XCTUnwrap(row["expect"] as? Obj, name)
            if let code = expect["error"] as? Int {
                let error = try XCTUnwrap(answer?["error"] as? Obj, name)
                XCTAssertEqual(error["code"] as? Int, code, name)
                XCTAssertNil(answer?["result"], name)
                var fails: [String] = []
                for (k, v) in expect["after"] as? Obj ?? [:] { same(core.state()[k], v, k, &fails) }
                XCTAssertTrue(fails.isEmpty, "\(name): \(fails)")
                XCTAssertEqual(core.state()["paused"] as? Bool, before["paused"] as? Bool, "\(name): nothing changes")
                continue
            }
            let result = try XCTUnwrap(answer?["result"] as? Obj, name)
            var fails: [String] = []
            for (k, v) in expect["result"] as? Obj ?? [:] { same(result[k], v, k, &fails) }
            if expect["no_view3d"] as? Bool == true {
                XCTAssertNil(result["view3d"], "\(name): no view3d key")
            } else {
                XCTAssertTrue(result.keys.contains("view3d"), "\(name): a view3d key")
                same(result["view3d"], expect["view3d"], "view3d", &fails)
            }
            XCTAssertTrue(fails.isEmpty, "\(name): \(fails)")
            // The answer is a JSON line the channel can send.
            XCTAssertNotNil(RavensightPlaytestControl.encode(try XCTUnwrap(answer)), name)
        }
    }

    func testAFailingProviderStillRearmsTheWatchdog() {
        let core = RavensightTimeCore()
        core.viewProvider = { throw ProviderFailed() }
        _ = core.handle(["jsonrpc": "2.0", "id": 1, "method": "pause", "params": ["timeout_ms": 1000]])
        core.frame(realMs: 900)
        let answer = core.handle(["jsonrpc": "2.0", "id": 2, "method": "state", "params": ["view3d": true]])
        XCTAssertTrue((answer?["result"] as? Obj)?["view3d"] is NSNull)
        core.frame(realMs: 900)
        XCTAssertTrue(core.paused, "the state request re-armed the watchdog")
        XCTAssertTrue(core.take().isEmpty)
        core.frame(realMs: 200)
        XCTAssertFalse(core.paused)
    }

    func testHelloVectorsForACodeFirstSDK() throws {
        let rows = try XCTUnwrap(try view3dVectors()["hello"] as? [Obj]).filter { $0["engine_clock"] as? Bool == false }
        XCTAssertEqual(rows.count, 3)
        for row in rows {
            let name = row["name"] as? String ?? ""
            let handler = try XCTUnwrap(row["handler"] as? Bool, name)
            let view = try XCTUnwrap(row["view3d"] as? Bool, name)
            let expect = try XCTUnwrap((row["expect"] as? Obj)?["capabilities"] as? [String], name)
            let mode = RavensightPlaytestControl.helloMode(hasHandler: handler, unscaledTimeStops: false, hasView: view)
            XCTAssertEqual(mode.capabilities, expect, name)
            // The hello itself says the same.
            let glue = RavensightPlaytestTime()
            glue.setHandler(handler ? { _ in true } : nil, unscaledTimeStops: false)
            glue.setViewProvider(view ? { nil } : nil)
            XCTAssertEqual(glue.describe()["capabilities"] as? [String], expect, name)
        }
    }

    func testClearingTheProviderStopsOfferingTheView() {
        let glue = RavensightPlaytestTime()
        glue.setHandler({ _ in true }, unscaledTimeStops: false)
        glue.setViewProvider { nil }
        XCTAssertEqual((glue.describe()["capabilities"] as? [String])?.last, "view3d")
        glue.setViewProvider(nil)
        XCTAssertEqual((glue.describe()["capabilities"] as? [String])?.last, "state")
    }
}
