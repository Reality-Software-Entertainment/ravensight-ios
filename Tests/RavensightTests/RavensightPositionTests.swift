import XCTest
@testable import Ravensight

/// Sampled positions for Level heatmaps: samplePositions(), the game's
/// positionSampling interval from the settings and session answers, the cap,
/// the gates and the rs_position event. A fake transport whose answers carry
/// the interval the test sets.
final class RavensightPositionTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var directory: URL!
    private let clock = FakeClock()

    /// What the fake server answers, changed by the test between requests.
    private final class Answers {
        private let lock = NSLock()
        private var _settings: Any?
        private var _session: Any?
        private var sessions = 0
        var settings: Any? {
            get { lock.lock(); defer { lock.unlock() }; return _settings }
            set { lock.lock(); _settings = newValue; lock.unlock() }
        }
        var session: Any? {
            get { lock.lock(); defer { lock.unlock() }; return _session }
            set { lock.lock(); _session = newValue; lock.unlock() }
        }
        func nextToken() -> String {
            lock.lock(); defer { lock.unlock() }
            sessions += 1
            return "sess_\(sessions)"
        }
    }

    override func setUp() {
        super.setUp()
        suiteName = "io.ravensight.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func interval(_ seconds: Any) -> [String: Any] {
        return ["intervalSeconds": seconds]
    }

    /// A transport whose settings and session answers carry
    /// answers.settings and answers.session as positionSampling (absent when nil).
    private func transport(_ answers: Answers) -> FakeTransport {
        let transport = FakeTransport()
        transport.override = { request in
            func json(_ object: [String: Any]) -> Data? { try? JSONSerialization.data(withJSONObject: object) }
            if request.url.hasSuffix("/settings") {
                var body: [String: Any] = ["trackingEnabled": true]
                if let value = answers.settings { body["positionSampling"] = value }
                return RavensightResponse(status: 200, body: json(body))
            }
            if request.url.hasSuffix("/session") {
                var body: [String: Any] = ["token": answers.nextToken(), "expiresIn": 86_400]
                if let value = answers.session { body["positionSampling"] = value }
                return RavensightResponse(status: 201, body: json(body))
            }
            return nil
        }
        return transport
    }

    private func makeClient(
        _ transport: FakeTransport,
        ingestKey: String = "gt_live_test",
        configure: (inout RavensightConfiguration) -> Void = { _ in }
    ) -> RavensightClient {
        var configuration = RavensightConfiguration(ingestKey: ingestKey)
        configuration.apiUrl = "https://fake.test"
        configuration.trackLifecycleEvents = false
        configuration.flushInterval = 0
        configure(&configuration)
        let clock = self.clock
        return RavensightClient(
            configuration: configuration,
            transport: transport,
            now: { clock.nowMs },
            defaults: defaults,
            environment: [:],
            isBackgroundLaunch: { false },
            installsLifecycleObservers: false,
            queueDirectory: directory,
            random: { 0.5 }
        )
    }

    private func settle(_ client: RavensightClient) {
        for _ in 0..<25 {
            let done = expectation(description: "barrier")
            client.onWorkQueue { done.fulfill() }
            wait(for: [done], timeout: 2)
        }
    }

    private func flush(_ client: RavensightClient) {
        let done = expectation(description: "flush")
        client.flush { done.fulfill() }
        wait(for: [done], timeout: 2)
        settle(client)
    }

    /// Reads a value on the work queue.
    private func read<T>(_ client: RavensightClient, _ block: @escaping () -> T) -> T {
        var value: T?
        let done = expectation(description: "read")
        client.onWorkQueue {
            value = block()
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
        return value!
    }

    /// One tick, as the timer would run it, then the main thread hop and back.
    private func tick(_ client: RavensightClient) {
        // The tick hops to the main thread for the getter and back to the
        // work queue to queue the sample. A main block queued after the
        // tick's, then a work block after that, runs once both are done.
        let done = expectation(description: "tick")
        client.onWorkQueue {
            client.samplePositionTick()
            DispatchQueue.main.async { client.onWorkQueue { done.fulfill() } }
        }
        wait(for: [done], timeout: 5)
        settle(client)
    }

    /// Drops the session so the next request opens a new one with the
    /// current answers.
    private func newSession(_ client: RavensightClient) {
        client.onWorkQueue {
            client.core.invalidateSession()
            client.stateChanged()
        }
        client.track("again")
        flush(client)
    }

    private func samples(_ transport: FakeTransport) -> [[String: Any]] {
        return transport.sentPayloads()
            .filter { $0["event"] as? String == "rs_position" }
            .compactMap { $0["data"] as? [String: Any] }
    }

    private let here: () throws -> RavensightPosition? = { RavensightPosition(x: 10.5, y: -2, level: "cave_2") }

    // MARK: The answer

    func testOnlyTheContractIntervalsAreOn() throws {
        XCTAssertEqual(RavensightCore.positionSampleIntervals, [2, 5, 10, 30, 60])
        XCTAssertEqual(RavensightCore.maxPositionSamples, 3600)
        func seconds(_ json: String) throws -> Int {
            let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
            return RavensightCore.positionSampleSeconds(in: object)
        }
        for on in [2, 5, 10, 30, 60] {
            XCTAssertEqual(try seconds("{\"positionSampling\":{\"intervalSeconds\":\(on)}}"), on)
        }
        XCTAssertEqual(try seconds("{\"positionSampling\":{\"intervalSeconds\":5.0}}"), 5)
        for off in ["0", "1", "3", "0.5", "5.5", "-5", "120", "\"5\"", "true", "null"] {
            XCTAssertEqual(try seconds("{\"positionSampling\":{\"intervalSeconds\":\(off)}}"), 0, off)
        }
        XCTAssertEqual(try seconds("{\"positionSampling\":\"yes\"}"), 0)
        XCTAssertEqual(try seconds("{\"positionSampling\":{}}"), 0)
        XCTAssertEqual(try seconds("{}"), 0)
        XCTAssertEqual(RavensightCore.positionSampleSeconds(in: nil), 0)
    }

    func testOffByDefault() {
        let answers = Answers()
        let transport = transport(answers)
        let client = makeClient(transport)
        client.start()
        XCTAssertTrue(client.samplePositions(here), "the getter is kept for when the studio turns it on")
        client.track("opened")
        flush(client)
        XCTAssertEqual(read(client) { client.core.positionSampleSeconds }, 0)
        XCTAssertFalse(client.isSamplingPositions)
        tick(client)
        flush(client)
        XCTAssertTrue(samples(transport).isEmpty)
    }

    func testOneSecondIsOff() {
        let answers = Answers()
        answers.settings = interval(1)
        answers.session = interval(1)
        let transport = transport(answers)
        let client = makeClient(transport)
        client.start()
        client.samplePositions(here)
        client.track("opened")
        flush(client)
        XCTAssertFalse(client.isSamplingPositions)
        tick(client)
        flush(client)
        XCTAssertTrue(samples(transport).isEmpty)
    }

    func testTheSessionAnswerTurnsItOnAndATickSendsTheEventExactly() {
        let answers = Answers()
        answers.session = interval(5)
        let transport = transport(answers)
        let client = makeClient(transport)
        client.start()
        client.samplePositions(here)
        settle(client)
        XCTAssertFalse(client.isSamplingPositions, "the settings answer had no interval")
        client.track("opened")
        flush(client)
        XCTAssertTrue(client.isSamplingPositions)
        XCTAssertEqual(read(client) { client.positionTimerSeconds }, 5)
        tick(client)
        flush(client)
        let sent = samples(transport)
        XCTAssertEqual(sent.count, 1)
        var data = sent.first ?? [:]
        XCTAssertNotNil(data.removeValue(forKey: "rs_event_id") as? String, "every event carries an id")
        XCTAssertEqual(data.count, 4)
        XCTAssertEqual(data["rs_kind"] as? String, "position")
        XCTAssertEqual(data["rs_x"] as? Double, 10.5)
        XCTAssertEqual(data["rs_y"] as? Double, -2)
        XCTAssertEqual(data["level"] as? String, "cave_2")
        XCTAssertEqual(read(client) { client.positionSampleCount }, 1)
    }

    func testTheTimerFiresAtTheIntervalFromTheSettingsAnswer() {
        let answers = Answers()
        answers.settings = interval(2)
        let transport = transport(answers)
        let client = makeClient(transport)
        client.positionIntervalScale = 0.01 // 2 seconds becomes 20 ms
        client.start()
        client.samplePositions(here)
        settle(client)
        XCTAssertTrue(client.isSamplingPositions)
        let deadline = Date().addingTimeInterval(5)
        while read(client, { client.positionSampleCount }) < 3 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertGreaterThanOrEqual(read(client) { client.positionSampleCount }, 3)
        client.stopSamplingPositions()
        settle(client)
        flush(client)
        XCTAssertGreaterThanOrEqual(samples(transport).count, 3)
    }

    func testANewAnswerRestartsTheTimerAndZeroOrAbsentStopsIt() {
        let answers = Answers()
        answers.settings = interval(10)
        answers.session = interval(10)
        let transport = transport(answers)
        let client = makeClient(transport)
        client.start()
        client.samplePositions(here)
        client.track("opened")
        flush(client)
        XCTAssertEqual(read(client) { client.positionTimerSeconds }, 10)

        answers.session = interval(30)
        newSession(client)
        XCTAssertEqual(read(client) { client.core.positionSampleSeconds }, 30)
        XCTAssertEqual(read(client) { client.positionTimerSeconds }, 30, "a new interval restarts the timer")
        XCTAssertTrue(client.isSamplingPositions)

        answers.session = interval(0)
        newSession(client)
        XCTAssertEqual(read(client) { client.core.positionSampleSeconds }, 0)
        XCTAssertFalse(client.isSamplingPositions, "0 stops it")
        tick(client)
        flush(client)
        XCTAssertTrue(samples(transport).isEmpty)

        answers.session = interval(5)
        newSession(client)
        XCTAssertTrue(client.isSamplingPositions)
        answers.session = nil
        newSession(client)
        XCTAssertFalse(client.isSamplingPositions, "an answer without the field is off")
    }

    // MARK: The cap

    func testAtMost3600SamplesASessionCountedAgainForANewSession() {
        let answers = Answers()
        answers.settings = interval(5)
        answers.session = interval(5)
        let transport = transport(answers)
        let client = makeClient(transport)
        client.start()
        client.samplePositions(here)
        client.track("opened")
        flush(client)
        tick(client)
        XCTAssertEqual(read(client) { client.positionSampleCount }, 1)
        client.onWorkQueue { client.positionSampleCount = RavensightCore.maxPositionSamples - 1 }
        tick(client)
        XCTAssertEqual(read(client) { client.positionSampleCount }, 3600, "the 3,600th sample")
        tick(client)
        tick(client)
        flush(client)
        XCTAssertEqual(samples(transport).count, 2, "none past the cap")

        newSession(client)
        tick(client)
        flush(client)
        XCTAssertEqual(read(client) { client.positionSampleCount }, 1, "a new session starts a new count")
        XCTAssertEqual(samples(transport).count, 3)
    }

    // MARK: Gates

    func testNothingWithoutConsent() {
        let answers = Answers()
        answers.settings = interval(5)
        answers.session = interval(5)
        let transport = transport(answers)
        let client = makeClient(transport) { $0.consent = .optIn }
        client.start()
        client.samplePositions(here)
        settle(client)
        XCTAssertFalse(client.isSamplingPositions)
        tick(client)
        flush(client)
        XCTAssertTrue(samples(transport).isEmpty)
        XCTAssertTrue(transport.requests.isEmpty, "no request before the player's yes")

        client.setTrackingEnabled(true)
        settle(client)
        flush(client)
        XCTAssertTrue(client.isSamplingPositions, "the player's yes starts it")
        client.setTrackingEnabled(false)
        settle(client)
        XCTAssertFalse(client.isSamplingPositions, "withdrawing consent stops it")
        tick(client)
        flush(client)
        XCTAssertTrue(samples(transport).isEmpty)
    }

    func testNothingWithoutAKey() {
        let answers = Answers()
        answers.settings = interval(5)
        let transport = transport(answers)
        let client = makeClient(transport, ingestKey: "  ") { $0.optional = true }
        client.start()
        XCTAssertFalse(client.samplePositions(here))
        tick(client)
        XCTAssertFalse(client.isSamplingPositions)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testNothingWhileInactive() {
        let answers = Answers()
        answers.settings = interval(5)
        answers.session = interval(5)
        let transport = transport(answers)
        let client = makeClient(transport)
        client.start()
        client.samplePositions(here)
        client.track("opened")
        flush(client)
        XCTAssertTrue(client.isSamplingPositions)
        client.stopAllTelemetry()
        settle(client)
        XCTAssertFalse(client.isSamplingPositions)
        tick(client)
        client.resumeTelemetry()
        settle(client)
        XCTAssertTrue(client.isSamplingPositions)
        flush(client)
        XCTAssertTrue(samples(transport).isEmpty, "nothing was sampled while stopped")
    }

    func testNothingWhileTheServerSwitchedTrackingOff() {
        let answers = Answers()
        answers.settings = interval(5)
        let transport = FakeTransport()
        transport.trackingEnabled = false
        let client = makeClient(transport)
        client.start()
        client.samplePositions(here)
        settle(client)
        XCTAssertFalse(client.isSamplingPositions)
        tick(client)
        XCTAssertEqual(read(client) { client.positionSampleCount }, 0)
    }

    func testNothingWhileInTheBackground() {
        let answers = Answers()
        answers.settings = interval(5)
        answers.session = interval(5)
        let transport = transport(answers)
        let client = makeClient(transport)
        client.start()
        client.samplePositions(here)
        client.track("opened")
        flush(client)
        XCTAssertTrue(client.isSamplingPositions)

        client.handleDidEnterBackground()
        settle(client)
        XCTAssertFalse(client.isSamplingPositions)
        tick(client)
        client.handleWillEnterForeground()
        settle(client)
        XCTAssertTrue(client.isSamplingPositions)

        client.handleFocusLost()
        settle(client)
        XCTAssertFalse(client.isSamplingPositions, "macOS: not focused")
        tick(client)
        client.handleFocusGained()
        settle(client)
        XCTAssertTrue(client.isSamplingPositions)
        flush(client)
        XCTAssertTrue(samples(transport).isEmpty, "nothing was sampled in the background")
        tick(client)
        flush(client)
        XCTAssertEqual(samples(transport).count, 1)
    }

    // MARK: The getter

    func testANilPositionSendsNothingAndDoesNotWarn() {
        let answers = Answers()
        answers.settings = interval(5)
        let transport = transport(answers)
        let client = makeClient(transport)
        client.start()
        client.samplePositions { nil }
        settle(client)
        tick(client)
        flush(client)
        XCTAssertTrue(samples(transport).isEmpty)
        XCTAssertFalse(read(client) { client.warned.contains("position_shape") || client.warned.contains("position_threw") })
    }

    func testAThrowingGetterIsCaughtWarnsOnceAndSendsNothing() {
        struct NoPlayer: Error {}
        let answers = Answers()
        answers.settings = interval(5)
        let transport = transport(answers)
        let client = makeClient(transport)
        client.start()
        var calls = 0
        client.samplePositions {
            calls += 1
            throw NoPlayer()
        }
        settle(client)
        tick(client)
        tick(client)
        flush(client)
        XCTAssertEqual(calls, 2, "called on each tick, on the main thread")
        XCTAssertTrue(samples(transport).isEmpty)
        XCTAssertTrue(read(client) { client.warned.contains("position_threw") })
    }

    func testABadPositionWarnsOnceAndSendsNothing() {
        let answers = Answers()
        answers.settings = interval(5)
        let transport = transport(answers)
        let client = makeClient(transport)
        client.start()
        let bad = [
            RavensightPosition(x: .nan, y: 2, level: "a"),
            RavensightPosition(x: 1, y: .infinity, level: "a"),
            RavensightPosition(x: 1, y: 2, level: ""),
            RavensightPosition(x: 1, y: 2, level: "  "),
        ]
        settle(client)
        for position in bad {
            client.samplePositions { position }
            tick(client)
        }
        flush(client)
        XCTAssertTrue(samples(transport).isEmpty)
        XCTAssertTrue(read(client) { client.warned.contains("position_shape") })
        XCTAssertEqual(read(client) { client.positionSampleCount }, 0)
    }

    func testTheGetterRunsOnTheMainThread() {
        let answers = Answers()
        answers.settings = interval(5)
        let transport = transport(answers)
        let client = makeClient(transport)
        client.start()
        var onMain = false
        client.samplePositions {
            onMain = Thread.isMainThread
            return RavensightPosition(x: 0, y: 0, level: "hub")
        }
        settle(client)
        tick(client)
        XCTAssertTrue(onMain)
    }

    // MARK: Stop

    func testStopSamplingPositionsStopsAndReleasingTheClientCancelsTheTimer() {
        let answers = Answers()
        answers.settings = interval(5)
        let transport = transport(answers)
        var client: RavensightClient? = makeClient(transport)
        client?.start()
        client?.samplePositions(here)
        settle(client!)
        XCTAssertTrue(client!.isSamplingPositions)
        client?.stopSamplingPositions()
        settle(client!)
        XCTAssertFalse(client!.isSamplingPositions)
        tick(client!)
        XCTAssertEqual(read(client!) { client!.positionSampleCount }, 0)

        client?.samplePositions(here)
        settle(client!)
        XCTAssertTrue(client!.isSamplingPositions)
        weak var gone = client
        client = nil
        let deadline = Date().addingTimeInterval(2)
        while gone != nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertNil(gone, "the timer holds no reference, so the client and its timer go away")
    }

    func testTheFacadeIsANoOpBeforeStart() {
        Ravensight.resetForTesting()
        XCTAssertFalse(Ravensight.samplePositions(here))
        Ravensight.stopSamplingPositions()
        XCTAssertFalse(Ravensight.isSamplingPositions)
    }
}
