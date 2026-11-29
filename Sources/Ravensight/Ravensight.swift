import Foundation
#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif

/// The static facade most games use. Call start once, early, then track from
/// anywhere:
///
///     Ravensight.start(ingestKey: "gt_live_your_key")
///     Ravensight.track("level_completed", data: ["level": 3, "deaths": 2])
///
/// Everything here forwards to a shared RavensightClient. All calls are non
/// blocking and safe from any thread; completion handlers arrive on the main
/// queue. See RavensightClient for the full concurrency contract.
public enum Ravensight {
    private static let lock = NSLock()
    // All three are only touched while holding lock.
    #if compiler(>=5.10)
    nonisolated(unsafe) private static var _shared: RavensightClient?
    /// A runtime setEnabled made before start, for this process only.
    nonisolated(unsafe) private static var pendingEnabled: Bool?
    /// A campaign link set before start, memory only, handed to the client.
    nonisolated(unsafe) private static var pendingCampaignLink: String?
    #else
    private static var _shared: RavensightClient?
    /// A runtime setEnabled made before start, for this process only.
    private static var pendingEnabled: Bool?
    /// A campaign link set before start, memory only, handed to the client.
    private static var pendingCampaignLink: String?
    #endif

    /// The shared client, or nil before start() has been called.
    public static var shared: RavensightClient? {
        lock.lock()
        defer { lock.unlock() }
        return _shared
    }

    /// Boots the SDK with a full configuration. Safe to call more than once:
    /// later calls return the existing client without reconfiguring it.
    @discardableResult
    public static func start(_ configuration: RavensightConfiguration) -> RavensightClient {
        return start(configuration, makeClient: RavensightClient.init(configuration:))
    }

    /// The start path with the client construction injectable, for tests.
    static func start(
        _ configuration: RavensightConfiguration,
        makeClient: (RavensightConfiguration) -> RavensightClient
    ) -> RavensightClient {
        lock.lock()
        if let existing = _shared {
            lock.unlock()
            return existing
        }
        var configuration = configuration
        // A setEnabled(false) made before start (the 0.1 privacy toggle)
        // still holds for this process. It is never saved.
        if pendingEnabled == false {
            configuration.enabled = false
            configuration.stoppedBeforeStart = true
        }
        pendingEnabled = nil
        let client = makeClient(configuration)
        _shared = client
        // Queued before the lock is released, so a setCampaignLink(_:) made on
        // another thread right after start() reaches the client after the
        // link held from before start, and the later call wins.
        if let link = pendingCampaignLink { client.setCampaignLink(link) }
        pendingCampaignLink = nil
        lock.unlock()
        client.start()
        return client
    }

    /// Clears the shared client and any pending runtime value. Tests only.
    static func resetForTesting() {
        lock.lock()
        _shared = nil
        pendingEnabled = nil
        pendingCampaignLink = nil
        lock.unlock()
    }

    /// True while the shared client exists and has an ingest key, and the
    /// game has not switched it off (stopAllTelemetry, setEnabled). False
    /// before start() and while inert. Whether anything is being sent right
    /// now is statusReason (nil) and isReady.
    public static var isEnabled: Bool {
        return shared?.isEnabled ?? false
    }

    /// Boots the SDK with just an ingest key. Only pass apiUrl if you self
    /// host; gameVersion defaults to the app bundle's version.
    @discardableResult
    public static func start(
        ingestKey: String,
        apiUrl: String? = nil,
        gameVersion: String? = nil
    ) -> RavensightClient {
        var configuration = RavensightConfiguration(ingestKey: ingestKey)
        if let apiUrl = apiUrl { configuration.apiUrl = apiUrl }
        if let gameVersion = gameVersion { configuration.gameVersion = gameVersion }
        return start(configuration)
    }

    /// Queues an event. Returns false when tracking is off or the SDK has
    /// not been started.
    @discardableResult
    public static func track(_ name: String, data: [String: Any]? = nil) -> Bool {
        guard let client = shared else { return false }
        return client.track(name, data: data)
    }

    public static func fetchConfig(completion: ((RavensightConfigResult) -> Void)? = nil) {
        guard let client = shared else {
            if let completion = completion { DispatchQueue.main.async { completion(RavensightConfigResult(source: "default", values: [:])) } }
            return
        }
        client.fetchConfig(completion: completion)
    }
    public static func getConfig<T>(_ key: String, default fallback: T) -> T {
        shared?.getConfig(key, default: fallback) ?? fallback
    }

    /// Adds a line to the trail sent with the next captured error, when the
    /// game's trail switch is on. An .error line is also captured as an
    /// error event (rs_source "log", severity "error"). A no-op before
    /// start() and while inert.
    public static func log(_ message: String, level: RavensightLogLevel = .info) {
        shared?.log(message, level: level)
    }

    /// True while automatic error capture is installed. False before start().
    public static var isCapturingErrors: Bool {
        return shared?.isCapturingErrors ?? false
    }

    /// Samples where the player is for Level heatmaps, at the interval the
    /// game's settings give (off until the studio turns it on). getPosition
    /// runs on the main thread and returns nil when there is nothing to
    /// sample. Returns false before start() and while inert. See
    /// RavensightClient.samplePositions.
    @discardableResult
    public static func samplePositions(_ getPosition: @escaping () throws -> RavensightPosition?) -> Bool {
        guard let client = shared else { return false }
        return client.samplePositions(getPosition)
    }

    /// Stops sampling positions. A no-op before start().
    public static func stopSamplingPositions() {
        shared?.stopSamplingPositions()
    }

    /// True while position samples are being taken. False before start().
    public static var isSamplingPositions: Bool {
        return shared?.isSamplingPositions ?? false
    }

    /// Sends queued events now, bypassing the backoff window once.
    public static func flush(completion: (() -> Void)? = nil) {
        guard let client = shared else {
            if let completion = completion { DispatchQueue.main.async(execute: completion) }
            return
        }
        client.flush(completion: completion)
    }

    /// Posts player feedback. The category is one of feedbackCategories;
    /// the rating is 1 to 5, or 0 to omit it.
    public static func submitFeedback(
        _ message: String,
        category: String? = nil,
        rating: Int = 0,
        completion: ((Result<Void, RavensightError>) -> Void)? = nil
    ) {
        guard let client = shared else {
            if let completion = completion {
                DispatchQueue.main.async {
                    completion(.failure(RavensightError(
                        code: "not_started", status: 0,
                        message: "call Ravensight.start before submitting feedback"
                    )))
                }
            }
            return
        }
        client.submitFeedback(message, category: category, rating: rating, completion: completion)
    }

    /// Submits a Player Report (text, metadata, optional screenshot). See
    /// RavensightClient.submitReport(_:completion:) for the steps, usage,
    /// retry rules and error codes. Resubmit the same value to retry.
    public static func submitReport(
        _ report: RavensightReport,
        completion: ((Result<RavensightReportReceipt, RavensightError>) -> Void)? = nil
    ) {
        guard let client = shared else {
            if let completion = completion {
                DispatchQueue.main.async {
                    completion(.failure(RavensightError(
                        code: "not_started", status: 0,
                        message: "call Ravensight.start before submitting a report"
                    )))
                }
            }
            return
        }
        client.submitReport(report, completion: completion)
    }

    /// Text and metadata with optional JPEG, PNG or WebP screenshot bytes.
    /// Returns the report so a failure can be retried with submitReport(_:).
    @discardableResult
    public static func submitReport(
        category: String = "other",
        message: String,
        screenshotData: Data?,
        metadata: [String: RavensightMetadataValue] = [:],
        completion: ((Result<RavensightReportReceipt, RavensightError>) -> Void)? = nil
    ) -> RavensightReport {
        let report = RavensightReport(category: category, message: message, screenshotData: screenshotData, metadata: metadata)
        submitReport(report, completion: completion)
        return report
    }

    #if canImport(UIKit) && !os(watchOS)
    /// Text and metadata with an optional screenshot the game captured. The
    /// SDK never captures the screen itself. Returns the report so a failure
    /// can be retried with submitReport(_:).
    @discardableResult
    public static func submitReport(
        category: String = "other",
        message: String,
        screenshot: UIImage? = nil,
        metadata: [String: RavensightMetadataValue] = [:],
        completion: ((Result<RavensightReportReceipt, RavensightError>) -> Void)? = nil
    ) -> RavensightReport {
        let report = RavensightReport(category: category, message: message, screenshot: screenshot, metadata: metadata)
        submitReport(report, completion: completion)
        return report
    }
    #else
    /// A text report (no UIKit here: pass screenshotData for an image).
    @discardableResult
    public static func submitReport(
        category: String = "other",
        message: String,
        metadata: [String: RavensightMetadataValue] = [:],
        completion: ((Result<RavensightReportReceipt, RavensightError>) -> Void)? = nil
    ) -> RavensightReport {
        let report = RavensightReport(category: category, message: message, metadata: metadata)
        submitReport(report, completion: completion)
        return report
    }
    #endif

    /// EXPERIMENTAL. AI generated design suggestions for your game. An
    /// empty list while tracking is off.
    public static func fetchSuggestions(_ completion: @escaping (Result<[[String: Any]], RavensightError>) -> Void) {
        guard let client = shared else {
            DispatchQueue.main.async {
                completion(.failure(RavensightError(
                    code: "not_started", status: 0,
                    message: "call Ravensight.start before fetching suggestions"
                )))
            }
            return
        }
        client.fetchSuggestions(completion)
    }

    /// The player's choice, for a privacy toggle. Saved to UserDefaults
    /// before this returns, and safe to call before start(): the client
    /// reads it when it is created, and a saved opt-out wins over
    /// configuration.enabled. Turning off clears the queue and stops sending.
    public static func setTrackingEnabled(_ enabled: Bool) {
        if let client = shared {
            client.setTrackingEnabled(enabled)
        } else if launchedForPlaytest {
            print("Ravensight: setTrackingEnabled is ignored during a playtest run")
        } else {
            RavensightClient.saveTrackingEnabled(enabled, defaults: .standard, consent: nil)
        }
    }

    /// True when the player opted out with setTrackingEnabled(false), or,
    /// with consent = .optIn, has not said yes yet. Reads the saved opt-out
    /// when the SDK has not been started.
    public static var isOptedOut: Bool {
        if let client = shared { return client.isOptedOut }
        return UserDefaults.standard.bool(forKey: RavensightClient.optOutKey)
    }

    /// Forgets this install's durable identity and returns the new device
    /// id, never a synthetic one. See RavensightClient.resetDeviceId. Before
    /// start() it saves a fresh id for the client to pick up.
    @discardableResult
    public static func resetDeviceId() -> String {
        if let client = shared { return client.resetDeviceId() }
        let fresh = RavensightClient.mintDeviceId()
        // Queued events on disk belong to the forgotten id.
        RavensightQueueStore.deleteAll()
        UserDefaults.standard.set(fresh, forKey: RavensightClient.deviceIdKey)
        UserDefaults.standard.removeObject(forKey: RavensightClient.markerKey)
        return fresh
    }

    /// Links this device to the game's own account after the player signs
    /// in. Only a salted hash of the id is sent, once per session; the id is
    /// never sent or saved. Returns false, with one warning line, for an id
    /// that is empty, over 256 UTF-8 bytes or contains "@", and before
    /// start(). See RavensightClient.identify(_:).
    @discardableResult
    public static func identify(_ accountId: String) -> Bool {
        guard let client = shared else {
            if let reason = RavensightIdentity.refusal(accountId) {
                RavensightClient.warnIdentifyRefused(reason)
            } else {
                print("Ravensight: identify needs Ravensight.start first; nothing was kept.")
            }
            return false
        }
        return client.identify(accountId)
    }

    /// For sign-out: forgets the stored identity and switches to a fresh
    /// device id, as resetDeviceId() does. Does nothing when no identity is
    /// stored. Before start() it forgets a saved identity for the client to
    /// find gone.
    public static func resetIdentity() {
        if let client = shared {
            client.resetIdentity()
            return
        }
        guard UserDefaults.standard.object(forKey: RavensightClient.identityKey) != nil else { return }
        UserDefaults.standard.removeObject(forKey: RavensightClient.identityKey)
        resetDeviceId()
    }

    /// True while an identity is stored or held. False before start().
    public static var isIdentified: Bool {
        return shared?.isIdentified ?? false
    }

    /// Passes the rs_link value of the universal link, deep link or install
    /// referrer that brought this player, so the next session counts on the
    /// Campaign links page. Returns false for anything but a link id (24 hex
    /// characters). Safe before start(): the id is held in memory for this
    /// process and goes with the first session. Never saved. See
    /// RavensightClient.setCampaignLink(_:).
    @discardableResult
    public static func setCampaignLink(_ id: String?) -> Bool {
        guard let link = RavensightCore.validCampaignLink(id) else { return false }
        lock.lock()
        guard let client = _shared else {
            pendingCampaignLink = link
            lock.unlock()
            return true
        }
        lock.unlock()
        return client.setCampaignLink(link)
    }

    /// Stops everything now, normal and synthetic (playtest) sessions alike:
    /// timer stopped, queue cleared, track, feedback and reports refused,
    /// nothing saved. See RavensightClient.stopAllTelemetry. Before start()
    /// it holds for this process and start() comes up stopped.
    public static func stopAllTelemetry() {
        lock.lock()
        let client = _shared
        if client == nil { pendingEnabled = false }
        lock.unlock()
        client?.stopAllTelemetry()
    }

    /// Undoes stopAllTelemetry() for this run. A saved player opt-out still
    /// wins in a normal session.
    public static func resumeTelemetry() {
        lock.lock()
        let client = _shared
        if client == nil { pendingEnabled = nil }
        lock.unlock()
        client?.resumeTelemetry()
    }

    /// The durable device id, never a synthetic one. Empty before start().
    public static var deviceId: String {
        return shared?.deviceId ?? ""
    }

    /// The id a synthetic (playtest) run sends, pt-<runId>; nil in a normal
    /// session or before start().
    public static var playtestDeviceId: String? {
        return shared?.playtestDeviceId
    }

    /// True when this run is a synthetic (playtest) session.
    public static var isSynthetic: Bool {
        return shared?.isSynthetic ?? false
    }

    /// Counters for this run (queued, delivered, droppedEvents, lastDelivery).
    /// Zeros before start().
    public static var stats: RavensightStats {
        return shared?.stats ?? RavensightStats()
    }

    /// The runtime switch on the shared client, not the player's choice.
    /// Before 0.2.0 this was the documented privacy toggle; it is not saved,
    /// so use setTrackingEnabled for a player's opt-out.
    @available(*, deprecated, message: "Use Ravensight.setTrackingEnabled(_:) for the player's choice, or Ravensight.shared?.setEnabled(_:) for a runtime switch.")
    public static func setEnabled(_ enabled: Bool) {
        lock.lock()
        let client = _shared
        if client == nil { pendingEnabled = enabled }
        lock.unlock()
        if let client = client {
            client.setEnabled(enabled)
        } else {
            // Held until start() for this process only, never saved.
            print("Ravensight: setEnabled(_:) is deprecated and not saved; use Ravensight.setTrackingEnabled(_:) for the player's choice.")
        }
    }

    /// True when the launch environment carries a playtest token, for the
    /// calls made before start().
    private static var launchedForPlaytest: Bool {
        let token = ProcessInfo.processInfo.environment["RAVENSIGHT_PLAYTEST_TOKEN"] ?? ""
        return !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The feedback categories the server accepts.
    public static let feedbackCategories = RavensightClient.feedbackCategories

    /// This SDK's version.
    public static let sdkVersion = RavensightClient.sdkVersion

    /// True once a session exists and events can leave the queue.
    public static var isReady: Bool {
        return shared?.isReady ?? false
    }

    /// Why the shared client is not sending, or nil when it is ready (or not
    /// started). See RavensightClient.statusReason for the values.
    public static var statusReason: String? {
        return shared?.statusReason
    }

    /// The current session token, nil until a session opens. Pass it to your
    /// game server as joinToken.
    public static var sessionToken: String? {
        return shared?.sessionToken
    }
}
