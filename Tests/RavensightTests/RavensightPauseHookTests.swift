import XCTest
import Foundation
#if canImport(Darwin)
import Darwin
#endif
@testable import Ravensight

/// The playtest pause hook against the shared vectors
/// (Fixtures/pause-hook-vectors.json, a byte-identical copy of the
/// platform's file), plus a real loopback socket against a small fake runner.
final class RavensightPauseHookTests: XCTestCase {
    private typealias Obj = [String: Any]
    private let nonce = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    private func vectors() throws -> Obj {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "pause-hook-vectors", withExtension: "json", subdirectory: "Fixtures"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Obj)
    }

    private func same(_ a: Any?, _ b: Any?) -> Bool {
        if RavensightPlaytestControl.isBool(b) {
            return RavensightPlaytestControl.isBool(a) && (a as? Bool) == (b as? Bool)
        }
        if let x = RavensightPlaytestControl.number(b) {
            guard let y = RavensightPlaytestControl.number(a) else { return false }
            return abs(x - y) < 1e-6
        }
        if let x = b as? String { return (a as? String) == x }
        if let x = b as? Obj, let y = a as? Obj { return contains(y, x) }
        return false
    }

    /// Every key in expected matches actual.
    private func contains(_ actual: Obj, _ expected: Obj) -> Bool {
        for (key, value) in expected where !same(actual[key], value) { return false }
        return true
    }

    // MARK: Vectors

    func testVectorFileVersionAndLimits() throws {
        let v = try vectors()
        XCTAssertEqual(v["version"] as? Int, 1)
        let l = try XCTUnwrap(v["limits"] as? Obj)
        XCTAssertEqual(l["protocol"] as? Int, RavensightPlaytestControl.protocolVersion)
        XCTAssertEqual(l["max_line_bytes"] as? Int, RavensightPlaytestControl.maxLineBytes)
        XCTAssertEqual(l["connect_attempts"] as? Int, RavensightPlaytestControl.connectAttempts)
        XCTAssertEqual(l["connect_interval_ms"] as? Double, RavensightPlaytestControl.connectIntervalMs)
        XCTAssertEqual(l["timeout_ms_default"] as? Int, RavensightTimeCore.timeoutDefault)
        XCTAssertEqual(l["timeout_ms_min"] as? Int, RavensightTimeCore.timeoutMin)
        XCTAssertEqual(l["timeout_ms_max"] as? Int, RavensightTimeCore.timeoutMax)
        XCTAssertEqual(l["advance_ms_min"] as? Int, RavensightTimeCore.advanceMin)
        XCTAssertEqual(l["advance_ms_max"] as? Int, RavensightTimeCore.advanceMax)
        XCTAssertEqual(l["advance_guard_extra_ms"] as? Double, RavensightTimeCore.guardExtra)
    }

    func testControlStrings() throws {
        let cases = try XCTUnwrap(try vectors()["control_strings"] as? [Obj])
        XCTAssertGreaterThanOrEqual(cases.count, 18)
        for c in cases {
            let value = c["value"] as? String ?? ""
            let parsed = RavensightPlaytestControl.parse(value)
            if c["valid"] as? Bool == true {
                XCTAssertEqual(parsed?.port, c["port"] as? Int, value)
                XCTAssertEqual(parsed?.nonce, c["nonce"] as? String, value)
            } else {
                XCTAssertNil(parsed, "invalid: \(value.debugDescription)")
            }
        }
    }

    func testActivation() throws {
        let cases = try XCTUnwrap(try vectors()["activation"] as? [Obj])
        XCTAssertEqual(cases.count, 8)
        for c in cases {
            let env = c["env"] as? [String: String] ?? [:]
            XCTAssertEqual(
                RavensightPlaytestControl.shouldActivate(
                    environment: env, platform: c["platform"] as? String ?? "", switchedOff: c["switched_off"] as? Bool ?? false),
                c["active"] as? Bool, c["name"] as? String ?? "")
        }
        #if os(macOS)
        XCTAssertEqual(RavensightPlaytestControl.currentPlatform, "desktop")
        #elseif !targetEnvironment(macCatalyst)
        XCTAssertEqual(RavensightPlaytestControl.currentPlatform, "mobile")
        #endif
    }

    func testRequests() throws {
        let cases = try XCTUnwrap(try vectors()["requests"] as? [Obj])
        XCTAssertEqual(cases.count, 30)
        for c in cases {
            let name = c["name"] as? String ?? ""
            let core = RavensightTimeCore()
            if c["start"] as? String == "paused" {
                XCTAssertNotNil(core.handle(["jsonrpc": "2.0", "id": 99, "method": "pause"]))
            }
            let answer = core.handle(c["request"])
            let expect = try XCTUnwrap(c["expect"] as? Obj)
            if let result = expect["result"] as? Obj {
                let got = try XCTUnwrap(answer?["result"] as? Obj, name)
                XCTAssertTrue(contains(got, result), "\(name): \(got)")
            } else {
                let error = try XCTUnwrap(answer?["error"] as? Obj, name)
                XCTAssertEqual(error["code"] as? Int, expect["error"] as? Int, name)
                XCTAssertNil(answer?["result"], name)
                if let after = expect["after"] as? Obj {
                    XCTAssertTrue(contains(core.state(), after), "\(name): \(core.state())")
                }
            }
        }
    }

    func testSessions() throws {
        let sessions = try XCTUnwrap(try vectors()["sessions"] as? [Obj])
        XCTAssertEqual(sessions.count, 11)
        XCTAssertEqual(sessions.filter { $0["handler"] as? Bool == true }.count, 3)
        for s in sessions {
            let name = s["name"] as? String ?? ""
            // Every session runs with a recording handler; one with
            // "handler": true lets handler_refuses steps make it refuse.
            let hooked = s["handler"] as? Bool == true
            var applied = 1.0
            var lastAsked: Double?
            var refuses = false
            let core = RavensightTimeCore(apply: { scale in
                lastAsked = scale
                if refuses { return false }
                applied = scale
                return true
            })
            var pending: [Obj] = []
            for step in try XCTUnwrap(s["steps"] as? [Obj]) {
                if let f = step["frame"] as? Obj {
                    core.frame(realMs: RavensightPlaytestControl.number(f["real_ms"]) ?? 0,
                               scaledMs: RavensightPlaytestControl.number(f["scaled_ms"]))
                    pending += core.take()
                } else if let request = step["request"] {
                    let answer = core.handle(request)
                    if step["expect"] as? String == "deferred" {
                        XCTAssertNil(answer, name)
                    } else if let expect = step["expect"] as? Obj, let result = expect["result"] as? Obj {
                        let got = try XCTUnwrap(answer?["result"] as? Obj, name)
                        XCTAssertTrue(contains(got, result), "\(name): \(got) vs \(result)")
                    } else if let expect = step["expect"] as? Obj, let code = RavensightPlaytestControl.integer(expect["error"]) {
                        let got = RavensightPlaytestControl.integer((answer?["error"] as? Obj)?["code"])
                        XCTAssertEqual(got, code, name)
                    }
                } else if let expected = step["expect_state"] as? Obj {
                    XCTAssertTrue(contains(core.state(), expected), "\(name): \(core.state()) vs \(expected)")
                } else if step["expect_no_answer"] != nil {
                    XCTAssertTrue(pending.filter { $0["id"] != nil }.isEmpty, name)
                } else if let expected = step["expect_answer"] as? Obj {
                    let id = RavensightPlaytestControl.integer(expected["id"])
                    let found = try XCTUnwrap(pending.first { RavensightPlaytestControl.integer($0["id"]) == id }, name)
                    XCTAssertTrue(contains(found["result"] as? Obj ?? [:], expected["result"] as? Obj ?? [:]), "\(name): \(found)")
                    pending.removeAll { RavensightPlaytestControl.integer($0["id"]) == id }
                } else if let expected = step["expect_notification"] as? Obj {
                    let found = try XCTUnwrap(pending.first { $0["method"] as? String == expected["method"] as? String }, name)
                    XCTAssertTrue(contains(found["params"] as? Obj ?? [:], expected["params"] as? Obj ?? [:]), name)
                    XCTAssertNotNil(RavensightPlaytestControl.number((found["params"] as? Obj)?["clock_ms"]), name)
                    pending.removeAll { $0["method"] != nil }
                } else if step["disconnect"] != nil {
                    core.disconnectRunner()
                } else if let scale = RavensightPlaytestControl.number(step["expect_engine_scale"]) {
                    XCTAssertEqual(core.engineScale, scale, accuracy: 1e-9, name)
                    if !refuses {
                        XCTAssertEqual(applied, scale, accuracy: 1e-9, "\(name): the handler saw the same scale")
                    }
                } else if let refuse = step["handler_refuses"] as? Bool {
                    XCTAssertTrue(hooked, "\(name): handler_refuses needs a handler session")
                    refuses = refuse
                } else if let scale = RavensightPlaytestControl.number(step["expect_handler_scale"]) {
                    XCTAssertTrue(hooked, "\(name): expect_handler_scale needs a handler session")
                    let asked = try XCTUnwrap(lastAsked, name)
                    XCTAssertEqual(asked, scale, accuracy: 1e-9, name)
                } else {
                    XCTFail("\(name): unknown step \(step)")
                }
            }
        }
    }

    func testProofs() throws {
        let hs = try XCTUnwrap(try vectors()["handshake"] as? Obj)
        let proofs = try XCTUnwrap(hs["proofs"] as? [Obj])
        XCTAssertFalse(proofs.isEmpty)
        for p in proofs {
            XCTAssertEqual(
                RavensightPlaytestControl.proof(nonce: p["nonce"] as! String, label: p["label"] as! String, challenge: p["challenge"] as! String),
                p["proof"] as? String)
        }
        XCTAssertTrue(RavensightPlaytestControl.sameHex(String(repeating: "a", count: 64), String(repeating: "a", count: 64)))
        XCTAssertFalse(RavensightPlaytestControl.sameHex(String(repeating: "a", count: 64), String(repeating: "A", count: 64)))
        XCTAssertFalse(RavensightPlaytestControl.sameHex(String(repeating: "a", count: 63), String(repeating: "a", count: 63)))
        let a = try XCTUnwrap(RavensightPlaytestControl.newChallenge())
        let b = try XCTUnwrap(RavensightPlaytestControl.newChallenge())
        XCTAssertTrue(RavensightPlaytestControl.isHex64(a))
        XCTAssertNotEqual(a, b)
    }

    func testGameHandshakeVerifier() throws {
        let g = try XCTUnwrap((try vectors()["handshake"] as? Obj)?["game"] as? Obj)
        let n = try XCTUnwrap(g["nonce"] as? String)
        let gc = try XCTUnwrap(g["game_challenge"] as? String)
        let accept = try XCTUnwrap(g["accept"] as? Obj)
        XCTAssertEqual(RavensightPlaytestControl.verifyRunnerAnswer(accept["answer"], nonce: n, gameChallenge: gc), accept["game_proof"] as? String)
        let rejects = try XCTUnwrap(g["rejects"] as? [Obj])
        XCTAssertEqual(rejects.count, 21)
        for r in rejects {
            let line = Array((r["line"] as! String).utf8)
            let parsed = RavensightPlaytestControl.parseLine(line[...])
            XCTAssertNil(RavensightPlaytestControl.verifyRunnerAnswer(parsed, nonce: n, gameChallenge: gc), r["name"] as? String ?? "")
        }
    }

    // MARK: The channel without a socket

    private func channel(challenge: String, applied: @escaping (Double) -> Void = { _ in }, refuse: Bool = false,
                         describe: @escaping () -> Obj = { ["capabilities": RavensightPlaytestControl.capabilities, "pause_mode": "callback"] }) -> RavensightPlaytestChannel {
        let core = RavensightTimeCore(apply: { s in applied(s); return !refuse })
        return RavensightPlaytestChannel(port: 1, nonce: nonce, runId: "run_1", core: core, gameChallenge: challenge, describe: describe)
    }

    private func lines(_ bytes: [UInt8]) -> [Obj] {
        return bytes.split(separator: 10).compactMap { RavensightPlaytestControl.parseLine($0) }
    }

    func testHelloNeverCarriesTheNonce() throws {
        let gc = String(repeating: "a1", count: 32)
        let ch = channel(challenge: gc)
        ch.didConnect()
        let out = ch.takeOutbox()
        XCTAssertNil(String(decoding: out, as: UTF8.self).range(of: nonce))
        let hello = try XCTUnwrap(lines(out).first)
        XCTAssertEqual(hello["method"] as? String, "hello")
        XCTAssertEqual(RavensightPlaytestControl.integer(hello["id"]), 0)
        let p = try XCTUnwrap(hello["params"] as? Obj)
        XCTAssertEqual(p["game_challenge"] as? String, gc)
        XCTAssertEqual(p["run_id"] as? String, "run_1")
        XCTAssertEqual(RavensightPlaytestControl.integer(p["protocol"]), 1)
        XCTAssertNil(p["nonce"])
    }

    func testEveryGameRejectClosesAndResumes() throws {
        let g = try XCTUnwrap((try vectors()["handshake"] as? Obj)?["game"] as? Obj)
        let gc = try XCTUnwrap(g["game_challenge"] as? String)
        for r in try XCTUnwrap(g["rejects"] as? [Obj]) {
            let name = r["name"] as? String ?? ""
            var last = -1.0
            let ch = channel(challenge: gc, applied: { last = $0 })
            ch.didConnect()
            _ = ch.takeOutbox()
            // Simulate a held clock so the close visibly gives it back.
            _ = ch.core.handle(["jsonrpc": "2.0", "id": 9, "method": "pause"])
            XCTAssertFalse(ch.receive(Array((r["line"] as! String).utf8) + [10]), name)
            XCTAssertTrue(ch.closed, name)
            XCTAssertFalse(ch.authenticated, name)
            XCTAssertFalse(ch.core.paused, name)
            XCTAssertEqual(last, 1, name)
            XCTAssertTrue(ch.takeOutbox().isEmpty, "\(name): no answer and no proof")
            XCTAssertFalse(ch.receive(Array("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"pause\"}\n".utf8)), "\(name): never again")
        }
    }

    private func accepted() throws -> RavensightPlaytestChannel {
        let g = try XCTUnwrap((try vectors()["handshake"] as? Obj)?["game"] as? Obj)
        let accept = try XCTUnwrap(g["accept"] as? Obj)
        let ch = channel(challenge: g["game_challenge"] as! String)
        ch.didConnect()
        _ = ch.takeOutbox()
        let answer = try JSONSerialization.data(withJSONObject: accept["answer"]!)
        XCTAssertTrue(ch.receive(Array(answer) + [10]))
        XCTAssertTrue(ch.authenticated)
        let proof = try XCTUnwrap(lines(ch.takeOutbox()).first)
        XCTAssertEqual(proof["method"] as? String, "hello_proof")
        XCTAssertNil(proof["id"])
        XCTAssertEqual((proof["params"] as? Obj)?["game_proof"] as? String, accept["game_proof"] as? String)
        return ch
    }

    func testAcceptThenRequestsInOrderHeldBehindAdvance() throws {
        let ch = try accepted()
        let batch = """
        {"jsonrpc":"2.0","id":1,"method":"pause"}
        {"jsonrpc":"2.0","id":2,"method":"advance","params":{"ms":50}}
        {"jsonrpc":"2.0","id":3,"method":"state"}

        """
        XCTAssertTrue(ch.receive(Array(batch.utf8)))
        ch.step(realMs: 20, scaledMs: nil)
        var got = lines(ch.takeOutbox())
        XCTAssertEqual(got.map { RavensightPlaytestControl.integer($0["id"]) }, [1])
        ch.step(realMs: 20, scaledMs: nil)
        ch.step(realMs: 20, scaledMs: nil)
        ch.step(realMs: 20, scaledMs: nil)
        got = lines(ch.takeOutbox())
        XCTAssertEqual(got.map { RavensightPlaytestControl.integer($0["id"]) }, [2, 3])
        let advanced = try XCTUnwrap(got.first?["result"] as? Obj)
        XCTAssertEqual(advanced["paused"] as? Bool, true)
        XCTAssertGreaterThanOrEqual(RavensightPlaytestControl.number(advanced["advanced_ms"]) ?? 0, 50)
    }

    func testNotJsonOversizedAndBadUtf8CloseAfterAuth() throws {
        let bad: [[UInt8]] = [
            Array("{not json\n".utf8),
            [UInt8](repeating: 32, count: RavensightPlaytestControl.maxLineBytes + 1),
            [0x7b, 0xff, 0xfe, 0x7d, 10],
            Array("[1]\n".utf8),
        ]
        for bytes in bad {
            let ch = try accepted()
            XCTAssertTrue(ch.receive(Array("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"pause\"}\n".utf8)))
            ch.step(realMs: 1, scaledMs: nil)
            XCTAssertTrue(ch.core.paused)
            XCTAssertFalse(ch.receive(bytes))
            XCTAssertTrue(ch.closed)
            XCTAssertFalse(ch.core.paused)
            XCTAssertEqual(ch.core.engineScale, 1)
        }
    }

    func testRefusingHandlerAnswersMinus32000() throws {
        let core = RavensightTimeCore(apply: { _ in false })
        let answer = try XCTUnwrap(core.handle(["jsonrpc": "2.0", "id": 1, "method": "pause"]))
        XCTAssertEqual((answer["error"] as? Obj)?["code"] as? Int, -32000)
        XCTAssertFalse(core.paused)
        // Disconnect still gives the game back its own state.
        core.disconnectRunner()
        XCTAssertEqual(core.engineScale, 1)
    }

    func testIntegralFloatsAreIntegersAndBooleansAreNot() {
        let core = RavensightTimeCore()
        let viaFloat = core.handle(try! JSONSerialization.jsonObject(with: Data("{\"jsonrpc\":\"2.0\",\"id\":1.0,\"method\":\"pause\",\"params\":{\"timeout_ms\":2000.0}}".utf8)))
        XCTAssertNotNil(viaFloat?["result"])
        let viaBool = core.handle(try! JSONSerialization.jsonObject(with: Data("{\"jsonrpc\":\"2.0\",\"id\":true,\"method\":\"pause\"}".utf8)))
        XCTAssertEqual((viaBool?["error"] as? Obj)?["code"] as? Int, -32600)
    }

    func testHelloModesForACodeFirstSDK() throws {
        let modes = try XCTUnwrap(try vectors()["hello_modes"] as? Obj)
        let rows = try XCTUnwrap(modes["cases"] as? [Obj]).filter { $0["engine_clock"] as? Bool == false }
        XCTAssertFalse(rows.isEmpty)
        for row in rows {
            let name = row["name"] as? String ?? ""
            let handler = try XCTUnwrap(row["handler"] as? Bool, name)
            let stops = try XCTUnwrap(row["unscaled_time_stops"] as? Bool, name)
            let expect = try XCTUnwrap(row["expect"] as? Obj, name)
            let mode = RavensightPlaytestControl.helloMode(hasHandler: handler, unscaledTimeStops: stops)
            XCTAssertEqual(mode.pauseMode, expect["pause_mode"] as? String, name)
            XCTAssertEqual(mode.unscaledTime, expect["unscaled_time"] as? String, name)
            XCTAssertEqual(mode.capabilities, expect["capabilities"] as? [String], name)
            // The hello itself says the same.
            let glue = RavensightPlaytestTime()
            if handler { glue.setHandler({ _ in true }, unscaledTimeStops: stops) } else { glue.setHandler(nil, unscaledTimeStops: stops) }
            let p = glue.describe()
            XCTAssertEqual(p["pause_mode"] as? String, expect["pause_mode"] as? String, name)
            XCTAssertEqual(p["unscaled_time"] as? String, expect["unscaled_time"] as? String, name)
            XCTAssertEqual(p["capabilities"] as? [String], expect["capabilities"] as? [String], name)
        }
    }

    func testWatchdogEndsAPauseTheHandlerRefusesAndDoesNotRetry() throws {
        var calls: [Double] = []
        let core = RavensightTimeCore(apply: { scale in calls.append(scale); return scale == 0 })
        XCTAssertNotNil(core.handle(["jsonrpc": "2.0", "id": 1, "method": "pause", "params": ["timeout_ms": 1000]])?["result"])
        core.frame(realMs: 1000)
        let note = try XCTUnwrap(core.take().first)
        XCTAssertEqual(note["method"] as? String, "auto_resumed")
        XCTAssertEqual((note["params"] as? Obj)?["handler_refused"] as? Bool, true)
        XCTAssertFalse(core.paused)
        XCTAssertEqual(core.engineScale, 1)
        core.frame(realMs: 1000)
        XCTAssertTrue(core.take().isEmpty)
        XCTAssertEqual(calls, [0, 1], "asked once, no retry")
        // Without a handler the notice says handler_refused false.
        let plain = RavensightTimeCore()
        _ = plain.handle(["jsonrpc": "2.0", "id": 1, "method": "pause", "params": ["timeout_ms": 1000]])
        plain.frame(realMs: 1000)
        let plainNote = try XCTUnwrap(plain.take().first)
        XCTAssertEqual((plainNote["params"] as? Obj)?["handler_refused"] as? Bool, false)
    }

    func testHelloAdvertisesOnlyWithAHandler() {
        let glue = RavensightPlaytestTime()
        var p = glue.describe()
        XCTAssertEqual(p["capabilities"] as? [String], [])
        XCTAssertEqual(p["pause_mode"] as? String, "none")
        XCTAssertEqual(p["unscaled_time"] as? String, "unknown")
        glue.setHandler({ _ in true }, unscaledTimeStops: true)
        p = glue.describe()
        XCTAssertEqual(p["capabilities"] as? [String], ["pause", "resume", "time_scale", "advance", "state"])
        XCTAssertEqual(p["pause_mode"] as? String, "callback")
        XCTAssertEqual(p["unscaled_time"] as? String, "stops")
        XCTAssertEqual(p["sdk"] as? String, "ios")
    }

    func testInertOutsideAPlaytestOrOnMobile() {
        let env = ["RAVENSIGHT_PLAYTEST_CONTROL": "tcp://127.0.0.1:47123/" + nonce,
                   "RAVENSIGHT_PLAYTEST_TOKEN": "pt_x", "RAVENSIGHT_PLAYTEST_RUN_ID": "run_1"]
        let mobile = RavensightPlaytestTime()
        mobile.startOnce(switchedOff: false, environment: env, platform: "mobile")
        XCTAssertFalse(mobile.isActive)
        XCTAssertEqual(mobile.timeScale, 1)
        let off = RavensightPlaytestTime()
        off.startOnce(switchedOff: true, environment: env, platform: "desktop")
        XCTAssertFalse(off.isActive)
        let none = RavensightPlaytestTime()
        none.startOnce(switchedOff: false, environment: [:], platform: "desktop")
        XCTAssertFalse(none.isActive)
        // The first call decides: a later valid start does nothing.
        none.startOnce(switchedOff: false, environment: env, platform: "desktop")
        XCTAssertFalse(none.isActive)
    }

    // MARK: A real loopback socket

    /// A tiny blocking runner on 127.0.0.1 for one connection.
    private final class FakeRunner: @unchecked Sendable {
        let listener: Int32
        let port: Int
        var conn: Int32 = -1
        private var buffer: [UInt8] = []

        init() throws {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            listener = fd
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr.s_addr = in_addr_t(UInt32(0x7f00_0001).bigEndian)
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard bound == 0, listen(fd, 1) == 0 else { throw NSError(domain: "fake", code: 1) }
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
            }
            port = Int(UInt16(bigEndian: addr.sin_port))
        }

        func accept() -> Bool {
            conn = Darwin.accept(listener, nil, nil)
            guard conn >= 0 else { return false }
            var tv = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(conn, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var one: Int32 = 1
            setsockopt(conn, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            return true
        }

        /// One line, or nil on close or timeout.
        func readLine() -> [String: Any]? {
            while true {
                if let end = buffer.firstIndex(of: 10) {
                    let line = Array(buffer[0..<end])
                    buffer.removeSubrange(0...end)
                    return (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any]
                }
                var chunk = [UInt8](repeating: 0, count: 4096)
                let n = chunk.withUnsafeMutableBytes { recv(conn, $0.baseAddress, $0.count, 0) }
                if n <= 0 { return nil }
                buffer += chunk[0..<n]
            }
        }

        func write(_ message: [String: Any]) {
            var data = Array(try! JSONSerialization.data(withJSONObject: message)) + [10]
            _ = data.withUnsafeMutableBytes { send(conn, $0.baseAddress, $0.count, 0) }
        }

        func close() {
            if conn >= 0 { Darwin.close(conn) }
            Darwin.close(listener)
        }
    }

    private func env(_ port: Int, nonce: String) -> [String: String] {
        return ["RAVENSIGHT_PLAYTEST_CONTROL": "tcp://127.0.0.1:\(port)/\(nonce)",
                "RAVENSIGHT_PLAYTEST_TOKEN": "pt_x", "RAVENSIGHT_PLAYTEST_RUN_ID": "run_1"]
    }

    /// Ticks the glue in 5 ms frames until done() or the deadline.
    private func pump(_ glue: RavensightPlaytestTime, seconds: Double, until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() && Date() < deadline {
            glue.tick(realDeltaMs: 5, scaledDeltaMs: nil, manual: true)
            usleep(5000)
        }
    }

    func testLoopbackHandshakePauseAdvanceAndClose() throws {
        let runner = try FakeRunner()
        defer { runner.close() }
        let key = try XCTUnwrap(RavensightPlaytestControl.newChallenge())
        let glue = RavensightPlaytestTime()
        var scales: [Double] = []
        glue.setHandler({ scales.append($0); return true }, unscaledTimeStops: false)
        glue.startOnce(switchedOff: false, environment: env(runner.port, nonce: key), platform: "desktop")
        XCTAssertTrue(glue.isActive)

        let results = Results()
        let nonce = key
        Thread.detachNewThread {
            defer { results.finish() }
            guard runner.accept(), let hello = runner.readLine(), let p = hello["params"] as? [String: Any],
                  let gc = p["game_challenge"] as? String else { return results.fail("no hello") }
            results.hello = p
            let rc = RavensightPlaytestControl.newChallenge()!
            runner.write(["jsonrpc": "2.0", "id": 0, "result": [
                "protocol": 1, "runner_proof": RavensightPlaytestControl.proof(nonce: nonce, label: "runner", challenge: gc),
                "runner_challenge": rc]])
            guard let proofLine = runner.readLine(),
                  (proofLine["params"] as? [String: Any])?["game_proof"] as? String
                    == RavensightPlaytestControl.proof(nonce: nonce, label: "game", challenge: rc) else { return results.fail("bad game proof") }
            runner.write(["jsonrpc": "2.0", "id": 1, "method": "pause"])
            results.pause = runner.readLine()?["result"] as? [String: Any]
            runner.write(["jsonrpc": "2.0", "id": 2, "method": "advance", "params": ["ms": 50]])
            results.advance = runner.readLine()?["result"] as? [String: Any]
            Darwin.shutdown(runner.conn, SHUT_RDWR)
        }
        pump(glue, seconds: 15) { results.isFinished && !glue.isActive }
        XCTAssertNil(results.failure)
        XCTAssertEqual(results.hello?["pause_mode"] as? String, "callback")
        XCTAssertEqual(results.hello?["capabilities"] as? [String], RavensightPlaytestControl.capabilities)
        XCTAssertNil(results.hello?["nonce"])
        XCTAssertEqual(results.pause?["paused"] as? Bool, true)
        XCTAssertEqual(results.advance?["paused"] as? Bool, true)
        XCTAssertGreaterThanOrEqual(RavensightPlaytestControl.number(results.advance?["advanced_ms"]) ?? 0, 50)
        // The runner left: the game runs at its own scale again.
        XCTAssertFalse(glue.isActive)
        XCTAssertEqual(glue.timeScale, 1)
        XCTAssertEqual(scales.first, 0)
        XCTAssertEqual(scales.last, 1)
    }

    func testLoopbackBadRunnerProofClosesWithoutAProof() throws {
        let runner = try FakeRunner()
        defer { runner.close() }
        let key = try XCTUnwrap(RavensightPlaytestControl.newChallenge())
        let glue = RavensightPlaytestTime()
        glue.setHandler({ _ in true }, unscaledTimeStops: false)
        glue.startOnce(switchedOff: false, environment: env(runner.port, nonce: key), platform: "desktop")
        let results = Results()
        Thread.detachNewThread {
            defer { results.finish() }
            guard runner.accept(), runner.readLine() != nil else { return results.fail("no hello") }
            runner.write(["jsonrpc": "2.0", "id": 0, "result": [
                "protocol": 1, "runner_proof": String(repeating: "0", count: 64),
                "runner_challenge": RavensightPlaytestControl.newChallenge()!]])
            // The game must close without a hello_proof.
            if runner.readLine() != nil { results.fail("the game answered a bad proof") }
        }
        pump(glue, seconds: 15) { results.isFinished && !glue.isActive }
        XCTAssertNil(results.failure)
        XCTAssertFalse(glue.isActive)
        XCTAssertEqual(glue.timeScale, 1)
    }

    func testNoRunnerGivesUpAfterTheRetryBudget() throws {
        // A port nobody listens on: 40 attempts 250 ms apart, then off for good.
        let runner = try FakeRunner()
        let port = runner.port
        runner.close()
        let glue = RavensightPlaytestTime()
        glue.startOnce(switchedOff: false, environment: env(port, nonce: nonce), platform: "desktop")
        XCTAssertTrue(glue.isActive)
        for _ in 0..<(39 * 250 / 50) { glue.tick(realDeltaMs: 50, scaledDeltaMs: nil, manual: true) }
        XCTAssertTrue(glue.isActive, "still inside the 10 second budget")
        for _ in 0..<40 { glue.tick(realDeltaMs: 50, scaledDeltaMs: nil, manual: true) }
        XCTAssertFalse(glue.isActive)
    }

    func testLoopbackFramesInChunks() throws {
        let runner = try FakeRunner()
        defer { runner.close() }
        let key = try XCTUnwrap(RavensightPlaytestControl.newChallenge())
        let glue = RavensightPlaytestTime()
        let png = Data((0..<80000).map { UInt8(($0 * 7 + 3) % 256) })
        glue.setHandler({ _ in true }, unscaledTimeStops: false)
        // Delivered on a later tick, as a game that reads its screen after drawing would.
        var wanted: ((RavensightFrame?) -> Void)?
        glue.setFrameProvider { wanted = $0 }
        glue.startOnce(switchedOff: false, environment: env(runner.port, nonce: key), platform: "desktop")
        let results = Results()
        let nonce = key
        Thread.detachNewThread {
            defer { results.finish() }
            guard runner.accept(), let hello = runner.readLine(), let p = hello["params"] as? [String: Any],
                  let gc = p["game_challenge"] as? String else { return results.fail("no hello") }
            results.hello = p
            let rc = RavensightPlaytestControl.newChallenge()!
            runner.write(["jsonrpc": "2.0", "id": 0, "result": [
                "protocol": 1, "runner_proof": RavensightPlaytestControl.proof(nonce: nonce, label: "runner", challenge: gc),
                "runner_challenge": rc]])
            guard runner.readLine()?["method"] as? String == "hello_proof" else { return results.fail("no game proof") }
            runner.write(["jsonrpc": "2.0", "id": 1, "method": "pause"])
            results.pause = runner.readLine()?["result"] as? [String: Any]
            // A capture and a state request behind it: the state waits for the capture.
            runner.write(["jsonrpc": "2.0", "id": 2, "method": "frame"])
            runner.write(["jsonrpc": "2.0", "id": 3, "method": "state"])
            guard let first = runner.readLine(), RavensightPlaytestControl.integer(first["id"]) == 2,
                  let f = (first["result"] as? [String: Any])?["frame"] as? [String: Any],
                  let data = f["data"] as? String, var bytes = Data(base64Encoded: data) else { return results.fail("no capture") }
            results.frames.append(f)
            guard RavensightPlaytestControl.integer(runner.readLine()?["id"]) == 3 else { return results.fail("state not held") }
            var id = 4
            var offset = RavensightFrameWire.chunkBytes
            while offset < 80000 {
                runner.write(["jsonrpc": "2.0", "id": id, "method": "frame", "params": ["id": 1, "offset": offset]])
                id += 1
                guard let c = (runner.readLine()?["result"] as? [String: Any])?["frame"] as? [String: Any],
                      let d = c["data"] as? String, let more = Data(base64Encoded: d) else { return results.fail("no chunk") }
                results.frames.append(c)
                bytes.append(more)
                offset += RavensightFrameWire.chunkBytes
            }
            results.assembled = bytes
            runner.write(["jsonrpc": "2.0", "id": id, "method": "frame", "params": ["id": 2, "offset": 0]])
            results.refused = runner.readLine()?["error"] as? [String: Any]
            Darwin.shutdown(runner.conn, SHUT_RDWR)
        }
        pump(glue, seconds: 15) {
            if let deliver = wanted {
                wanted = nil
                deliver(RavensightFrame(width: 320, height: 200, png: png))
            }
            return results.isFinished && !glue.isActive
        }
        XCTAssertNil(results.failure)
        XCTAssertEqual(results.hello?["capabilities"] as? [String], ["pause", "resume", "time_scale", "advance", "state", "frame"])
        let first = try XCTUnwrap(results.frames.first)
        XCTAssertEqual(first["width"] as? Int, 320)
        XCTAssertEqual(first["height"] as? Int, 200)
        XCTAssertEqual(first["bytes"] as? Int, 80000)
        XCTAssertEqual(results.frames.count, 3)
        XCTAssertEqual(results.assembled, png, "the runner put the same bytes back together")
        XCTAssertEqual(results.refused?["code"] as? Int, -32602)
        XCTAssertEqual(glue.timeScale, 1)
    }

    private final class Results: @unchecked Sendable {
        var failure: String?
        var frames: [[String: Any]] = []
        var assembled: Data?
        var refused: [String: Any]?
        var hello: [String: Any]?
        var pause: [String: Any]?
        var advance: [String: Any]?
        private let lock = NSLock()
        private var finished = false
        func fail(_ why: String) { failure = why }
        func finish() { lock.lock(); finished = true; lock.unlock() }
        var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return finished }
    }
}
