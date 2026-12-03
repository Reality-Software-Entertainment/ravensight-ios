# Ravensight for iOS and macOS

Official Swift SDK for [Ravensight](https://ravensight.io) player analytics.

Sessions, batched events, an offline queue (optionally persisted), rate
limit handling, a server side kill switch, player feedback, Player
Reports with screenshots and automatic error capture, in one Swift package and no third party
dependencies.

* API base: `https://api.ravensight.io` (the SDK appends `/api/v1`)
* Docs: https://ravensight.io/docs/
* Privacy: a random per-install device id, no advertising identifier, a saved player opt-out (`Ravensight.setTrackingEnabled(false)`), an opt-in mode that stores and sends nothing before the player's yes (`consent = .optIn`), a stop that covers everything (`Ravensight.stopAllTelemetry()`), a reset (`Ravensight.resetDeviceId()`), a bundled privacy manifest, no tracking permission prompt needed. What your store label can say: https://ravensight.io/docs/#privacy-label
* iOS 15 or newer, macOS 12 or newer, tvOS 15 or newer (on tvOS the queue lives in Caches, the only folder a tvOS app may keep files in, so the system can purge it under storage pressure; there is no MetricKit crash report on tvOS)
* Swift Package Manager only, URLSession transport, zero dependencies

## Verification status

What has been run, and what has not:

* `swift build` and `swift test` on macOS (Swift 6.4, Xcode 27.0): 153
  tests, the protocol core with a fake clock and the client with a fake
  transport, a fake clock, an isolated `UserDefaults` suite and a temporary
  queue directory. 26 of them cover the 0.4.0 public build rules (see
  "Public builds").
* `xcodebuild test` on the iOS Simulator (iPhone 17, iOS 27.0, Xcode 27.0):
  156 tests, the same 153 plus three `UIImage` screenshot encoding tests
  (size limit, Retina pixels kept, scaled to fit 1600 pixels), which only
  build where UIKit exists.
* `Examples/NarrativeSample`: `swift build` and `swift test` on macOS (8
  tests), and its tests under `xcodebuild test` on the same iOS Simulator.
  The SwiftUI executable has been built on macOS, not launched against a
  live server. The queries in its `QUERIES.md` were run against a local
  copy of the events table's schema and a small hand made dataset,
  not against production data.
* Player Reports were tested against a stub transport that answers the way
  the server's report routes do (`src/routes/v1/playerReports.js`). A
  real upload to report storage has not been run from this SDK.
* The package builds in Swift 5 language mode (tools version 5.9). Its
  thread safety is by design, not proven by the compiler: the client is
  `@unchecked Sendable`, and the state added in 0.3.0 (the persisted queue,
  the delivery counters, the report steps) lives on the client's serial
  work queue and under its snapshot lock, like the rest. The 0.2.0 release
  was built from a Swift 6 language mode app with no diagnostics; that has
  not been repeated for 0.3.0. The lifecycle tests call the client's handlers
  directly; the UIKit notifications that drive them in an app, the
  background task assertion and a real swipe from the app switcher have not
  been exercised.
* It has **not** yet been verified inside a shipping app or on a physical
  device. Read the code before you ship it in a release build, and please
  open an issue with anything you hit.

## Install

Swift Package Manager, add by URL:

```
https://github.com/Reality-Software-Entertainment/ravensight-ios.git
```

In Xcode: File > Add Package Dependencies, paste the URL above, add the
`Ravensight` library to your app target. To keep separate development and
production ingest keys out of source and silence telemetry under tests and
previews, see [docs/XCODE_SETUP.md](docs/XCODE_SETUP.md).

Or add it to your `Package.swift` yourself:

```swift
dependencies: [
    .package(
        url: "https://github.com/Reality-Software-Entertainment/ravensight-ios.git",
        from: "0.8.0"
    ),
],
targets: [
    .target(name: "YourGame", dependencies: ["Ravensight"]),
]
```

## Quickstart

Call `start` once, early, from the main thread (your `App` init or
`application(_:didFinishLaunchingWithOptions:)`), with your publishable
ingest key (`gt_live_...`) from the Ravensight dashboard:

```swift
import Ravensight

Ravensight.start(ingestKey: "gt_live_your_key")
```

That is the whole setup. The SDK queues `game_started`, reads the server
kill switch, opens a session, sends the queue in batches every 5 seconds and
hooks the app lifecycle so queued events are flushed when the player leaves.

Then track from anywhere:

```swift
Ravensight.track("level_completed", data: [
    "level": 3,
    "deaths": 2,
    "seconds": 41.5,
])
```

`track` only adds the event to the queue, and its return value means
exactly that: `true` is "queued", not "delivered". Nothing is sent per
call: the queue goes out in batches of up to 50 on the flush timer, as soon
as 50 events are waiting, on `flush()`, when the app goes to the background
and when it quits. See "Queued versus delivered" for how to know what the
server has.

Prefer full control? Build a configuration instead:

```swift
var configuration = RavensightConfiguration(ingestKey: "gt_live_your_key")
configuration.gameVersion = "1.2.0"
configuration.flushInterval = 5
Ravensight.start(configuration)
```

## API

Everything game code needs is static on `Ravensight`:

| Call | What it does |
| --- | --- |
| `Ravensight.start(ingestKey:)` | Boots the SDK. Also takes a full `RavensightConfiguration`. |
| `Ravensight.track(name, data:)` | Queues an event. `data` is optional. Returns true when the event was queued (not delivered), false when nothing was queued (tracking off, stopped, or not started). |
| `Ravensight.trackPurchase(amount:, currency:, itemType:, itemId:, cart:, transactionId:)` | A typed purchase. `amount` is whole minor units (an `Int`, or a digit `String`). See "Typed events". |
| `Ravensight.trackResource(flow:, resource:, amount:, itemType:, itemId:)` | A typed resource flow, `source` or `sink`. |
| `Ravensight.trackProgression(status:, p1:, p2:, p3:, score:)` | A typed progression step: `start`, `complete` or `fail`. |
| `Ravensight.trackError(severity:, message:, stack:)` | A typed error. The message is cut to 200 characters and the stack to 2000. |
| `Ravensight.samplePositions(_:)` / `stopSamplingPositions()` | Sends where the player is every few seconds for Level heatmaps, once the studio turns it on. See "Sampled positions". |
| `Ravensight.flush(completion:)` | Sends queued events now. The completion fires on the main queue. |
| `Ravensight.submitFeedback(message, category:, rating:, completion:)` | Posts player feedback text. Reports a `RavensightError` on failure. |
| `Ravensight.submitReport(category:, message:, screenshot:, metadata:, completion:)` | Submits a Player Report, with a screenshot only if you pass one. See "Player Reports". |
| `Ravensight.fetchSuggestions(completion)` | EXPERIMENTAL. AI generated design suggestions for your game. |
| `Ravensight.setTrackingEnabled(_:)` | The player's lasting choice. Saved, works before `start`. Does not stop a synthetic session. |
| `Ravensight.stopAllTelemetry()` / `resumeTelemetry()` | Stops everything now, synthetic sessions included, and saves nothing. |
| `Ravensight.resetDeviceId()` | Saves a new durable identity and returns it. Never returns a synthetic id. |
| `Ravensight.identify(_:)` / `resetIdentity()` / `isIdentified` | Links this device to your game's own account after sign-in, and forgets it on sign-out. See "Identify players who sign in". |
| `Ravensight.setCampaignLink(_:)` | Passes the `rs_link` id of the universal link or deep link that brought the player. Returns false for anything but a link id. Works before `start`. See "Campaign links". |
| `Ravensight.deviceId` | The durable device id, safe to mirror. Never a synthetic id. |
| `Ravensight.playtestDeviceId` / `isSynthetic` | The id a synthetic (playtest) run sends, and whether this run is one. |
| `Ravensight.stats` | `queued`, `delivered`, `pending`, `droppedEvents`, `restored`, `lastDelivery`. |
| `Ravensight.isOptedOut` | True when the player turned tracking off, or, with `consent = .optIn`, has not said yes yet. |
| `Ravensight.isEnabled` | False before `start`, while inert (no key) and after `stopAllTelemetry`. |
| `Ravensight.statusReason` | Why the SDK is not sending, or nil when it is ready. |
| `Ravensight.sessionToken` | The current session token, nil until a session opens. |
| `Ravensight.isReady` | True once a session exists. |
| `Ravensight.feedbackCategories` | The six feedback categories the server accepts. |
| `Ravensight.shared` | The underlying `RavensightClient` for anything else (`setEnabled`, `onStatusChange`, `onFlush`, `lastDelivery`, `isPlaytest`). |

`Ravensight.setEnabled(_:)` still exists but is deprecated: it is the
runtime switch below, not saved, and it was never a safe player opt-out.
Called before `start`, its value is held for this process and applied when
`start` runs (with a console line pointing at `setTrackingEnabled`), so a
0.1 integration that called it first keeps its behaviour.

Event values can be strings, numbers, bools, nulls, nested dictionaries or
arrays (`[String: Any]`). Anything else (a `Date`, a custom struct) is
stringified rather than dropped, so a stray value cannot poison a batch.

Feedback, from anywhere. The category is one of `bug`, `suggestion`,
`complaint`, `praise`, `playtest` or `other`, and the rating is 1 to 5, or 0
to leave it out. Anything else fails locally with `invalid_category` or
`invalid_rating` and no request is made:

```swift
Ravensight.submitFeedback("The boss fight drags", category: "suggestion", rating: 3) { result in
    if case .failure(let error) = result {
        print("feedback rejected: \(error.code)")
    }
}
```

## Configuration

| Field | Default | Meaning |
| --- | --- | --- |
| `ingestKey` | none | Your publishable `gt_live_...` key, or a `gt_pub_...` public key. Empty (or only whitespace) makes the SDK inert: see "Public builds". |
| `optional` | `false` | `true` silences the one console line an inert start prints. |
| `consent` | `.optOut` | `.optIn` stores nothing, creates no device id and sends nothing until `setTrackingEnabled(true)`. See "Public builds". |
| `distribution` | nil | A short label for where this build was distributed, such as `"app-store"`, sent when a session opens. At most 40 characters, no control characters; anything else is ignored with one console line. |
| `apiUrl` | `https://api.ravensight.io` | Only change this if you self host. Whitespace and trailing slashes are trimmed and `/api/v1` is appended, so both the bare host and the `/api/v1` form work. Empty means the default. |
| `enabled` | `true` | The game's runtime switch, never saved. `false` means no request of any kind until `shared?.setEnabled(true)`. A saved player opt-out wins over `true`. |
| `gameVersion` | nil | Nil uses your app bundle's version string. |
| `flushInterval` | `5` | Seconds between automatic batch sends. `0` sends only at 50 queued, on `flush()`, on background and on quit. |
| `maxQueueSize` | `500` | Offline queue cap. Oldest events are dropped first. |
| `persistQueue` | `true` | Keeps the queue in a file under Application Support so it survives a lost network, a force quit or a crash. See "Persisted queue". |
| `sendDeviceInfo` | `true` | Sends the device model and OS version on the session. See "Device id and privacy". |
| `requestTimeout` | `15` | Per request timeout in seconds. |
| `trackLifecycleEvents` | `true` | Sends `game_started` and `game_exited` automatically. |
| `performance` | `false` | Opt in to one `health` event per session (frame rate, memory, boot time), sent when the app enters the background. iOS only. See "Typed events". |
| `trackPauseEvents` | `false` | Also sends `game_paused` and `game_resumed` (iOS background and foreground, macOS focus). |
| `sessionTimeout` | `1800` | iOS. Seconds in the background after which the session ends. |
| `playtestToken` | nil | Ravensight Playtest token. Nil reads `RAVENSIGHT_PLAYTEST_TOKEN` from the launch environment. |
| `playtestRunId` | nil | Ravensight Playtest run id. Nil reads `RAVENSIGHT_PLAYTEST_RUN_ID`. |
| `captureErrors` | `true` | Captures crashes automatically. `false` opts this build out. See "Automatic error capture". |
| `verboseLogging` | `false` | Logs SDK activity to the console. |

## Automatic events

With `trackLifecycleEvents` on (the default) the SDK sends exactly two
events of its own:

* **`game_started`**, once per session, queued at the moment `start()` runs
  so it is first in the queue and carries the real start time. It is never
  queued while the SDK is disabled or the player has opted out; if tracking
  is turned on later in the run, it is queued then, once.
* **`game_exited`**, once, when the app terminates normally. The quit is
  held for at most 1.5 seconds while the last batch leaves.

`game_paused` and `game_resumed` are only sent when you set
`trackPauseEvents = true`. On macOS, losing focus is not an exit and sends
nothing by default (the queue is flushed).

### The mobile rule (iOS)

iOS rarely tells an app it is being closed: a player swipes it away from
the app switcher, or the system ends it, while it is suspended in the
background. So on iOS a session ends by time in the background:

* **Going to the background**: the SDK records the time, flushes the queue
  inside a background task, and saves a small marker (the session token,
  its expiry, and when the player left) in `UserDefaults` under
  `ravensight_background_marker`. No event is sent.
* **Coming back within `sessionTimeout`** (30 minutes by default): the
  marker is deleted, the session carries on and nothing is sent.
* **Coming back after `sessionTimeout` or more**: the old session gets its
  `game_exited`, stamped with the time the player left, under its own
  token; then a new session opens with a fresh `game_started`.
* **A cold launch that finds a marker** (the app was swiped away or ended
  while in the background): before anything else, the SDK sends that
  session's `game_exited`, stamped with the time the player left, under
  that session's token, then deletes the marker whatever the answer. One
  attempt, no retry. It is skipped when the player has opted out or the
  session has expired.
* **A launch into the background** (background fetch, a silent push):
  `game_started`, the settings check and the session wait until the app
  first becomes active, and `game_started` is stamped at that moment. A
  scene based app can report the background state while it launches, so it
  usually takes this path for the fraction of a second before its first
  scene is active. A marker left by an earlier swipe is still reported
  first when the app becomes active.

## Opting out, stopping and resetting

There are three controls, and they do different things:

| Call | Saved? | Normal session | Synthetic (playtest) session |
| --- | --- | --- | --- |
| `setTrackingEnabled(false)` | Yes, before it returns | Queue cleared, no request of any kind, on this launch and every later one. | Ignored (one console line). The run carries on. Nothing is saved. |
| `stopAllTelemetry()` | No | Timer stopped, queue cleared (and the persisted queue file deleted), `track` returns false, feedback and reports refused with `disabled`, no request of any kind. The next launch starts normally. | The same: the run stops sending. |
| `resetDeviceId()` | Yes | A new durable id is saved and returned, the queue is cleared and the session ends; the next session opens under the new id. | A new durable id is saved for the next normal launch and returned. The run keeps sending as `pt-<runId>`, untouched. |

`resumeTelemetry()` undoes `stopAllTelemetry()` for the rest of the run. In
a normal session a saved opt-out still wins, so nothing is sent while the
player has opted out. `stopAllTelemetry` and `resumeTelemetry` are the same
switch as `RavensightConfiguration.enabled` and `setEnabled(_:)`; the new
names say what it does.

`setTrackingEnabled` is the player's choice. It is saved in `UserDefaults`
(`ravensight_tracking_opt_out`) before the call returns, works before
`start()`, and wins over `enabled = true` on every later launch. A
synthetic session is driven by an agent on a test build, not by a player,
so it ignores the player's opt-out; when a synthetic run must go quiet,
call `stopAllTelemetry()`.

### Privacy sample

```swift
import Ravensight

// The "Analytics" switch in your settings screen.
func setAnalytics(_ on: Bool) {
    // Saved: holds on this launch and every later one, in a normal session.
    Ravensight.setTrackingEnabled(on)
    if !on {
        // Also stop right now, synthetic (playtest) session included. Not
        // saved; the saved opt-out above is what holds next launch.
        Ravensight.stopAllTelemetry()
    } else {
        Ravensight.resumeTelemetry()
    }
}

// A "Forget me" button.
func forgetMe() {
    // Always a durable id, never a synthetic one: safe to store yourself.
    let newId = Ravensight.resetDeviceId()
    UserDefaults.standard.set(newId, forKey: "my_analytics_id_mirror")
}

// What the app sees in each kind of session.
func describeIdentity() -> String {
    if Ravensight.isSynthetic {
        // deviceId is still the durable id (empty on an install that has
        // never run a normal session); the run sends playtestDeviceId.
        return "synthetic run \(Ravensight.playtestDeviceId ?? ""), durable id \(Ravensight.deviceId)"
    }
    return "player \(Ravensight.deviceId)"
}
```

In a normal session `setAnalytics(false)` saves the opt-out and stops; the
next launch makes no request at all. In a synthetic session the saved
opt-out is ignored, but `stopAllTelemetry()` stops the run, so the switch
still means "nothing more is sent".

## Identify players who sign in

If your game has its own sign-in, tell Ravensight who signed in so one person
on two devices, or before and after sign-in, counts as one player:

```swift
Ravensight.identify(account.analyticsId)   // after your sign-in succeeds: a random id stored with the account
Ravensight.resetIdentity()                 // on sign-out
```

- **What is sent.** Only a hash of the id, keyed with a salt that belongs to
  your game, and the session token, once per session. The raw id and any
  email are never sent and never saved. The same account in two games gives
  two unrelated ids.
- **Pass a random, high-entropy id**, such as a random UUID
  (`UUID().uuidString`) or a random analytics id you make once for each
  account and store with it, never a sequential database key, an email, a
  name or a platform handle. Your game's salt reaches every copy of the game,
  so anyone could hash 1, 2, 3 and onward and match a guessable id; a random
  one cannot be guessed. The hash is still a pseudonymous identifier for the
  player: declare it in your game's privacy notice and your App Store privacy
  answers. `identify` returns false, prints one
  line and does nothing for an id that is empty, longer than 256 UTF-8 bytes
  or contains `@`. The id is used exactly as given, never trimmed.
- **It lasts.** The hash is saved beside the device id (`UserDefaults` key
  `ravensight_identity`) and each later session is identified with no call.
  Calling `identify` again with the same account does nothing.
- **Sign-out.** `resetIdentity()` forgets the saved identity and switches to
  a fresh device id, like `resetDeviceId()`, so the next player on this
  device is not counted as the last one. Identifying a different account
  does this first on its own. `resetDeviceId()` alone keeps the identity.
- **Consent.** Without a key, or with `consent = .optIn` before the
  player's yes, the id is held in memory only and nothing is sent.
  `setTrackingEnabled(false)` forgets the identity.
- **Usage.** Each identified session is one event on your usage. Identify
  never enters the event queue and never delays your events. A synthetic
  (playtest) run never identifies.

Your privacy form: a game that calls `identify` links Ravensight data to the
player's account, so declare the data types as linked to the player (and a
User ID) in your own manifest.

## Campaign links

A Ravensight campaign link (`https://go.ravensight.io/...`) that points at
your own https page adds `rs_link=<link id>` to the address it redirects to.
When that page opens your app as a universal link, pass the `rs_link` value
to the SDK. The player and the session are then counted on the Campaign
links page, by link, and the players it brought open in Player insights.

```swift
import Ravensight

/// The rs_link value of the link that opened the app, or nil.
func campaignLink(in url: URL) -> String? {
    return URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first { $0.name == "rs_link" }?.value
}

// SwiftUI: universal links arrive here.
WindowGroup {
    ContentView()
        .onOpenURL { url in Ravensight.setCampaignLink(campaignLink(in: url)) }
}

// UIKit, in your scene delegate.
func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    if let url = userActivity.webpageURL { Ravensight.setCampaignLink(campaignLink(in: url)) }
}
```

A UIKit app opened from a cold start by the link gets it in
`scene(_:willConnectTo:options:)`, in `connectionOptions.userActivities`;
pass it on the same way. If your app already resolves the link id another
way, such as a deferred deep link or an install referrer it reads, pass that
value instead.

- **Once.** The id goes as `campaignLink` with the next session the SDK
  opens, so call it as soon as your link handler runs. Before `start` is
  fine: the id is held for this process and goes with the first session. A
  session that fails to open keeps it for the next attempt; later sessions
  do not send it unless you call again.
- **Only a link id.** `setCampaignLink` returns false and changes nothing
  for anything but 24 hex characters. A valid call replaces one still
  waiting. The server keeps it only when it names a link of the same game,
  and never refuses or slows a session because of it.
- **Nothing stored.** The id is held in memory only, never saved. It is one
  you created, not personal data, and nothing else from the address is read.
- **Same rules.** Without a key nothing is sent. With `consent = .optIn` it
  waits and goes with the first session after the player's yes. An opted
  out or stopped player sends nothing, and a synthetic (playtest) run never
  sends it.

Needs SDK 0.7.0 or later.

## Telling players

You do not need a permission prompt, but saying what the game sends is good
manners. A paragraph your game can show, in a settings screen or on its
store page:

> This game sends anonymous gameplay events (what happens in the game, never
> who you are) to Ravensight so we can improve it. You can turn this off in
> Settings at any time.

The toggle behind "turn this off" is the `setAnalytics` example in the
privacy sample above, and "Forget me" is `resetDeviceId`.

## Levels and deaths

Ravensight reads deaths, level starts and level completions from event
names (`player_died`, `level_start`, `level_complete`). When a name would be
read wrongly, set `rs_kind` in the event data to `level_start`,
`level_complete`, `death` or `none`, and it is read before the name
(`position` is the SDK's own sampled positions, below). `none`
opts an event out, so `checkout_started` is not counted as a level start. An
unknown value falls through to the name match. Keys that start with `rs_`
are reserved for Ravensight.

```swift
Ravensight.track("boss_phase_begin", data: ["level": "castle", "rs_kind": "none"])
Ravensight.track("run_over", data: ["level": "castle", "rs_kind": "death"])
```

### Sampled positions

`Ravensight.samplePositions(_:)` sends where the player is every few
seconds, so Level heatmaps can show where players spend their time, not only
where they die or quit. The closure returns a `RavensightPosition` with `x`
and `y` in your game's own units and the level's name, or `nil` when there
is nothing to sample (a menu, a cutscene, a loading screen). The SDK calls it
on the main thread.

```swift
Ravensight.samplePositions {
    guard !inMenu, let player = scene.player else { return nil }
    return RavensightPosition(x: Double(player.position.x), y: Double(player.position.y), level: levelName)
}
```

Sampling is off by default. Nothing is sent until the studio turns it on in
the game's settings and picks how often (every 2, 5, 10, 30 or 60 seconds).
The SDK reads the interval from the server when it starts and when it opens
a session, so a change reaches builds already shipped, and turning it off
stops the samples. `Ravensight.stopSamplingPositions()` stops it from the
game's side.

Each sample is one `rs_position` event with `rs_kind: "position"`, and it is
one event on the event meter like any other. At 5 seconds an hour of play is
720 events. The SDK sends at most 3,600 samples a session, nothing without
consent or while tracking is off, and nothing while the app is in the
background (iOS) or not focused (macOS). A closure that throws, or returns a
coordinate that is not finite or an empty level, sends nothing and warns
once; it never breaks the game.

## Typed events

The typed helpers build the reserved `rs_*` properties for you and call
`Ravensight.track`, so queueing, batching, retries, opt-out and the playtest
path are unchanged. Each returns what `track` returns. Each takes an optional
`extra:` dictionary (merged first, so the reserved keys win) and an optional
`name:` to replace the default event name. They never throw: a wrong value is
sent as given and the server marks the event invalid, which shows on the
Implementation health card.

An unknown `flow` or `status` is sent as given; only the default event name falls
back to `resource_source` or `progression_start`.

```swift
// 499 is 4.99 in the currency's minor units. The currency is upper-cased.
Ravensight.trackPurchase(amount: 499, currency: "usd", itemType: "gems", itemId: "pack_small",
                         transactionId: "t-1001")

// flow is "source" (gained) or "sink" (spent). Default name resource_source or resource_sink.
Ravensight.trackResource(flow: "sink", resource: "gold", amount: 250, itemType: "potion", itemId: "heal")

// status is "start", "complete" or "fail". Default name progression_start, _complete or _fail.
Ravensight.trackProgression(status: "complete", p1: "world1", p2: "level3", score: 1200)

// severity is debug, info, warning, error or critical. Default name error.
Ravensight.trackError(severity: "error", message: "save failed", stack: "SaveStore.write...")
```

Performance health is off until you opt in:

```swift
var configuration = RavensightConfiguration(ingestKey: "gt_live_your_key")
configuration.performance = true
Ravensight.start(configuration)
```

On iOS a `CADisplayLink` samples the frame rate once a second (at most 600
samples kept). When the app enters the background the SDK sends one `health`
event for the session with `rs_fps_median`, `rs_fps_p10`, `rs_memory_mb` (the
process footprint) and `rs_boot_ms` (process start to `start`). iOS has no
reliable exit callback, so background entry is the send point. With no
samples nothing is sent, and it is never sent per second. On macOS the option
does nothing.

## Automatic error capture

Unreleased. Errors in a live game are easy to miss, so the SDK reports
crashes on its own. It is on by default and installs nothing until there
is an ingest key, the player's consent (with `consent = .optIn`, their
yes), and the game's error capture switch is not off.

What is captured, each as one ordinary `error` event on your event meter:

* **An Objective-C exception that ends the app** (`NSRangeException` and
  the like). A handler chained to any handler installed before it saves
  the exception's name, reason and call stack symbols, scrubbed, to a small
  file under Application Support, then always calls the earlier handler.
  The next launch sends it with `rs_source` `crash`, `rs_severity`
  `critical`, the name as `rs_error_type`, and the time it happened.
* **Swift traps, bad memory access and other crashes** never reach that
  handler. The system records them, and on iOS 15 or newer delivers its
  crash report through MetricKit on the next launch. The SDK sends each one
  once, as a short description (`Crashed with SIGTRAP (EXC_BREAKPOINT)`,
  the signal as `rs_error_type`) and at most 12 frames of the crashed
  thread as `binary +offset`, never the full call stack tree. The SDK
  installs no signal handler.
* **`Ravensight.log(message, level: .error)`** is captured with `rs_source`
  `log` at `error` (0.7.0 and earlier sent `warning`).

`Ravensight.trackError` is unchanged: it sends what you wrote, with no
`rs_source`, and is never blocked by the switch.

### What is never sent

Before anything is saved or queued, messages, stacks and the trail are
scrubbed on the device with the server's rules: emails become `[email]`,
bearer tokens, JWTs, `gt_` keys and long token-like runs of 32 or more
characters become `[token]`. Only two kinds of long run are kept: a code
name with no digit, followed by `(` or right after `.` or `::`, and a file
path that starts with `/` or ends in a real extension. In both, every
part between `_`, `-` or `/` is under 32 characters. IP addresses become `[ip]`
(IPv6 short forms too: `::1`, `fe80::1`, `::ffff:1.2.3.4`), home
folders (the whole name, spaces included) become `~`, and a URL loses its query, fragment and any user and
password, even when it is joined to the word before it. Messages are cut to 200 characters and stacks to 2,000. The
SDK's own requests and log lines are never captured. A long name outside a
call or member place is scrubbed even with no digit, and Swift symbol names
of 32 or more characters (with a digit, or one part that long) read as
tokens under these rules and are scrubbed too; symbol files are a later step.

### Limits on the device

Per session: at most 30 captures, 3 of the same error, 6 a minute, and 10
with a trail. Over a limit the capture is dropped silently. Captures made
before Ravensight's first answer (at most 5) are held in memory and sent
only once the answer says capture is on; a `.error` log line never pushes a
crash out of them. A saved crash older than 30 days is deleted unsent. Gameplay events keep their place
in the queue ahead of errors.

### The trail

When the game's trail switch is on in the dashboard (off by default), an
error carries the last 20 lines before it as `rs_trail`: your `track` calls
by name and your `Ravensight.log` lines, each with the milliseconds since
the session started. iOS gives an app no way to read its own other logs,
so those two are the whole trail. It is kept in memory only and sent only
with an error.

```swift
Ravensight.log("loading boss arena")              // .info by default
Ravensight.log("save failed", level: .error)      // also captured
```

### Turning it off

* For one build: `config.captureErrors = false`.
* For the whole game, without a new build: switch error capture off in the
  game's settings on the dashboard. The SDK reads it from Ravensight's
  answer and removes its hooks.
* The player's opt-out, `stopAllTelemetry()` and `resetDeviceId()` remove
  or reset it too; an opt-out or a reset deletes a saved crash file unsent.

A synthetic (Playtest) run does not install the crash handlers, since it
never writes a file. Verified so far: unit tests with the handler called
directly and the MetricKit payload faked. A real crash on a device against
a local API has not been run yet.

## Startup outcome

`Ravensight.statusReason` (and `RavensightClient.statusReason`) says why the
SDK is not sending, or is nil when it is ready. Set
`Ravensight.shared?.onStatusChange` to be told on the main queue when it
changes.

| Reason | Meaning |
| --- | --- |
| `no_key` | `start` was given an empty ingest key. The SDK is inert for the run: nothing is stored, no file is written, no request is made and no timer runs. |
| `disabled` | `enabled` is false, or the player opted out (or, with `consent = .optIn`, has not opted in). Nothing is sent. |
| `invalid_key` | The server refused the ingest key on the settings check or when opening a session (`401`, or a `403` other than the ones below). The run ends: the queue is cleared (and the persisted queue file deleted), nothing is retried, not even by `flush()`, and nothing is saved at quit. A `403` of this kind on a batch stops automatic sending and lets an explicit `flush()` try again, which then reaches the session open. |
| `tracking_disabled` | The kill switch: `GET /settings` said tracking is off, or any endpoint answered `403 tracking_disabled`. The queue is cleared and nothing more is sent this run. |
| `offline` | The network failed or timed out. The SDK backs off from 10 seconds, doubling to 5 minutes, and keeps the events. |
| `rate_limited` | A `429`. The SDK waits exactly `Retry-After` and keeps the events. |
| `session_failed` | The server failed to open a session (a `5xx`), or a playtest token was refused or arrived without a run id. |
| `playtest_job_closed` | The playtest job this run belongs to has finished. Nothing more is sent this run. |

`invalid_key`, `tracking_disabled` and the playtest stops are printed once
to the console, whatever `verboseLogging` says. For a refused key the line
is: `Ravensight: ingest key refused (invalid_key), sending stopped for this
run. Check your gt_live_ or gt_pub_ key.`

## About your ingest key

The `gt_live_...` key is publishable. It is safe to ship inside a build: it
can open sessions, read the tracking kill switch and read this game's design
suggestions. It cannot read analytics, read feedback or touch your account.
Rotate it from the dashboard at any time.

## Public builds

For a game whose build or source anyone can download (an open source
project, a demo on a public page, a build shared with testers):

* **Use a public key.** Create a `gt_pub_...` key in the dashboard. It can
  open sessions and send events under the limits its policy sets (event
  names, origins, versions, sizes), and nothing else.
* **Inject it at build time, never commit it.** Read it from an xcconfig
  file kept out of version control and an Info.plist entry, as in
  [docs/XCODE_SETUP.md](docs/XCODE_SETUP.md), so a fork or a clone builds
  without one.
* **Without a key the SDK is inert.** `start` with an empty key stores
  nothing in `UserDefaults`, writes no file (not even with
  `persistQueue`), makes no request and starts no timer or lifecycle
  observer. `track` returns false, `isEnabled` is false and `statusReason`
  is `no_key`. It prints one console line; set `optional = true` to
  silence it. `resetDeviceId()` forgets any saved id and returns `""`.
* **Opt-in mode.** With `consent = .optIn` nothing happens before the
  player's yes: no device id is created, no queue is saved, no settings
  check is made and no session opens. Events tracked before the yes are
  dropped, not held for later (`track` returns false). `setTrackingEnabled(true)`
  is the yes: it is saved in `UserDefaults` under `ravensight_optin`
  before the call returns, creates the device id and starts the SDK;
  events tracked right after it are queued while the settings check runs.
  `setTrackingEnabled(false)` withdraws it and keeps the device id;
  `resetDeviceId()` is the separate "forget me", and before a yes it
  forgets the saved id without making a new one. The default,
  `consent = .optOut`, behaves as every earlier release did.
* **Distribution.** `distribution = "testflight"` (or `"app-store"`, or
  your own label, at most 40 characters) is sent when a session opens, so
  the dashboard can tell builds apart.

```swift
var configuration = RavensightConfiguration(
    ingestKey: Bundle.main.object(forInfoDictionaryKey: "RAVENSIGHT_INGEST_KEY") as? String ?? ""
)
configuration.optional = true          // a build without a key is fine
configuration.consent = .optIn         // ask first
configuration.distribution = "public-demo"
Ravensight.start(configuration)

// Later, from your consent screen:
Ravensight.setTrackingEnabled(playerSaidYes)
```

`Ravensight.setTrackingEnabled` called before `start` does not know the
consent mode yet, so it saves the choice both ways: the opt-out key, and
`ravensight_optin` on a yes (removed on a no).

What 0.4.0 adds to every build, public or not:

* **`rs_event_id`.** Every event's data carries one, so the server can
  drop a resend it already has. It is the first 16 characters of the
  device id, the start time in hex, 8 hex characters from
  `SecRandomCopyBytes` minted once per launch, and a counter, for example
  `dev_3f9c0a1b2c3d-6720f1a0-9b1e44c2-12`. It always matches
  `^[A-Za-z0-9_-]{1,64}$`, is written into the event when it is queued,
  survives the persisted queue and a relaunch, and a resend after a
  failure carries the same ids. A value of your own under that key is
  replaced.
* **An 8 KB event cap.** An event whose data is larger than 8,192 bytes as
  JSON (an error event's message, stack and trail counted one byte a
  character, as the server counts) is dropped before it is queued, never sent: `track` returns false,
  it counts in `stats.droppedEvents`, one console line is printed for the
  run and `onFlush` is called with the error `event_too_large`.
* **A refused key ends the run** (see `invalid_key` under "Startup
  outcome").
* **Retry jitter.** A retry wait without a `Retry-After` is multiplied by a
  random factor in [0.5, 1); a `Retry-After` is still obeyed exactly.

## How delivery works

The SDK follows the Ravensight delivery contract, so an event survives a
lost connection, a crash, a kill and a build update.

* **Batching.** Up to 50 events per request, the server hard limit, on the
  flush timer, at 50 queued, on `flush()`, on background and on quit. A
  flush keeps sending batches until the queue drains.
* **Offline queue.** Events accumulate up to `maxQueueSize`. Past that the
  oldest are dropped so the newest are always kept, except that the oldest
  automatic error capture (`rs_kind: error` with an `rs_source` other than
  `manual`) always goes first, and a capture never pushes out a gameplay
  event (with no capture queued, an incoming capture is dropped). Gameplay
  events, your own `trackError` included, queue ahead of automatic
  captures.
* **Original session, build and platform.** Every event carries its own
  timestamp in milliseconds, set when it was tracked, and the `origin` the
  session answer gave (an opaque signed stamp of that session, build and
  platform). An event sent under a later session carries that origin, so
  the server files it under the run it happened in. The stamp is kept only
  with the queue, never logged or sent anywhere else.
* **Kept on failure.** An event leaves the queue on a `2xx` answer, when the
  queue cap pushes it out, when tracking is turned off, or when the server
  refuses it (below). The queue is mirrored to disk by default (see
  "Persisted queue").
* **Answers.** `400` with an `index` drops that event; `400
  batch_too_large` and `413` halve the batch, down to one event, which is
  then dropped; any other `400` drops the request's events. A `401`
  (including `signature_required`, `signature_invalid` and
  `signature_expired`) opens a new session once and resends with the same
  ids; a second `401` in a row waits for the backoff. A `403` on a batch
  stops sending and keeps the events, on disk, for the next launch. A `415`
  on a compressed body resends uncompressed.
* **Answers that no longer apply.** A session or batch answer that arrives
  after `resetDeviceId`, an opt-out or `setEnabled(false)` is ignored, so an
  old identity's session is never adopted and newer events are never
  removed by an older batch's `202`.
* **Rate limits.** A `429` honors `Retry-After` in seconds, on the settings
  check as on every other request, and so does a `503`. No flush cuts it
  short. With no such header the SDK backs off exponentially from 10
  seconds to a 5 minute ceiling, each wait multiplied by a random factor in
  [0.5, 1) so many players who failed together do not retry together. An
  explicit `flush()` cuts a backoff short. The queue is held.
* **Compression.** A batch body of 1,024 bytes or more is sent gzip
  compressed (`Content-Encoding: gzip`).
* **Signed requests.** When the session answer carries `signing` (public
  `gt_pub_` keys), every batch is signed: `X-Ravensight-Timestamp` and
  `X-Ravensight-Signature: v1=<HMAC-SHA256>` over the uncompressed body,
  with the device clock corrected by the server's time. The secret is kept
  in memory only. Signing proves the request came from code holding that
  session's secret; it does not prove the build is unmodified.
* **Kill switch.** `GET /settings` is read once at boot; if it says tracking
  is off, the queue is cleared and nothing is sent for the run. A `403
  tracking_disabled` on a batch stops sending and keeps the queue.

The background flush runs under a `UIApplication` background task
assertion on iOS. The quit flush holds the quit for at most 1.5 seconds on
both platforms. Both are best effort. The SDK deliberately does not use
`BGTaskScheduler`; flush at points you control (the end of a level) if the
last events matter to you.

## Queued versus delivered

`track` returning `true` means the event is in the queue. Delivery is a
separate fact, reported three ways:

* `Ravensight.stats` (and `client.stats`): `queued` (events accepted into
  the queue this run), `delivered` (events the server answered `202` for),
  `pending` (waiting now), `droppedEvents` (left the queue undelivered: the
  cap, a `400` on a single event, or discarded by an opt-out,
  `stopAllTelemetry`, `resetDeviceId`, the kill switch or a playtest stop),
  `restored` (loaded from the persisted queue), `flushes`, `sessions` and
  `lastDelivery`. Restored events were queued by an earlier launch, so they
  count in `restored` and, once sent, in `delivered`, but not in `queued`.
  Restored events older than 89 days, or beyond the file's 500, count in
  `droppedEvents`.
* `client.lastDelivery`: `.accepted`, `.failed(status:)` or `.offline`,
  with the time it happened.
* `client.onFlush`: called on the main queue with a
  `RavensightFlushOutcome` (`sent`, `status`, `error`, `pending`) after
  every request that carried events, and after a failed session open that
  held queued events back.

```swift
Ravensight.shared?.onFlush = { outcome in
    if outcome.succeeded {
        print("delivered \(outcome.sent), \(outcome.pending) still queued")
    } else {
        print("not delivered (status \(outcome.status), \(outcome.error ?? "")), will retry")
    }
}
```

## Persisted queue

By default (`persistQueue`, set it to `false` to keep the queue in memory
only) the queue is mirrored to one JSON file under Application Support
(`Ravensight/queue-<key hash>.json`, the key hash being 64-bit FNV-1a,
excluded from backups), in queue format version 2:

* at most 500 events, the newest, whatever `maxQueueSize` says;
* every write is atomic (a temporary file renamed over the old one);
* because writes are coalesced, events tracked in the last quarter of a
  second before a crash or a force quit may not be in the file yet;
* the file is read on the SDK's work queue right after the client is
  created, and each write is coalesced over a quarter of a second (a
  background, a quit and anything that empties the queue write at once);
  events from it go out under the current session, each carrying the
  origin of the session it was tracked in, with its original timestamp;
  version 1 files from earlier releases are read as events without an
  origin;
* session tokens, signing secrets and an error's `rs_trail` are never
  written;
* it is deleted when the player opts out (also at launch, when a saved
  opt-out is found), on `stopAllTelemetry`, on `resetDeviceId` (before
  `start()` too, where every queue file is removed), on the kill switch,
  when the queue drains, and at launch when `persistQueue` is off. A client
  built with `enabled = false` leaves the file until it is enabled (then
  loads it) or stopped or opted out (then deletes it), so a stop before
  `start()` never lets `resumeTelemetry()` send an earlier launch's events;
* a synthetic (playtest) session never reads or writes it;
* events older than 89 days are not restored (the server ignores events
  older than 90 days).

It narrows the window in which events can be lost; it does not close it.
An event tracked a moment before a crash may not have been written yet.

## Player Reports

A Player Report is what a player writes about a problem, with optional
detail fields, developer chosen metadata and, only if you pass one, a
screenshot. It uses the server's report routes and shows up in the
dashboard's report inbox.

```swift
// A screenshot is sent only when you pass one. The SDK never captures
// the screen; capture it yourself, after the player chose to attach it,
// with anything private hidden.
// The session this attempt runs under, taken before submitting. A retry is
// only the same submission while the session is unchanged; nil (no session
// had opened yet) means do not retry.
let sessionAtSubmit = Ravensight.sessionToken
let report = RavensightReport(
    category: "bug",
    message: "The ferry never arrives",
    screenshot: capturedImage,          // UIImage? (iOS); nil for text only
    metadata: ["zone": "harbour", "attempt": 3, "hard_mode": true]
)
Ravensight.submitReport(report) { result in
    switch result {
    case .success(let receipt):
        print("report \(receipt.reportId ?? receipt.id) saved")
    case .failure(let error)
        where error.code != "invalid_upload"
            && (["upload_failed", "report_processing"].contains(error.code) || error.status == 0):
        // Retry later, but only under the session it was submitted in.
        // Not invalid_upload: a retry gets the same refused address.
        pendingReport = (report, sessionAtSubmit)
    case .failure(let error):
        print("report refused: \(error.code)")
    }
}

// Later, for example from a "Try again" button:
if let pending = pendingReport, let session = pending.1, session == Ravensight.sessionToken {
    Ravensight.submitReport(pending.0) { _ in }   // the same submission
} else {
    pendingReport = nil   // the session changed: a resubmission would be a new, separately charged report
}
```

On macOS (no UIKit) pass `screenshotData:` with JPEG, PNG or WebP bytes,
or leave it out for a text report.

What is sent: `POST /api/v1/reports` with the session token and a JSON body
(`clientId`, `message`, `category`, `context` from your metadata,
`capturedAt`, the optional `level`, `expected`, `steps` and `frequency`,
and for a screenshot `image`, `bytes` and `sha256`). A text report is
complete on that one request. A screenshot report then asks
`POST /reports/:id/upload` for a one-time upload form, uploads the bytes to
report storage as `multipart/form-data` (no key, session token or playtest
header goes to storage), calls `POST /reports/:id/finalize`, and checks
`GET /reports/:id` every 2 seconds until the server has processed the image.
The checks are bounded: at most 35 (about 70 seconds), then the report
fails with `report_processing`. Only `stopAllTelemetry`, an opt-out or the
kill switch ends them sooner, with `disabled`.

Screenshot uploads only go to Ravensight's own file host (or today's
storage host until the switch). Any other upload address is refused before
anything is sent, and the report fails with `invalid_upload`. The upload
never follows a redirect: a redirect answer is a failed upload
(`upload_failed`).

Custom transports: a transport you supply must not follow redirects. Return a 3xx answer as it is, and the upload fails. Send a screenshot upload only to the address the SDK passes in, which the SDK has already checked against Ravensight's own file host; never rewrite or replace that address.

Limits, checked on the device before any request (the server checks them
again): a message of 1 to 500 characters; a category from
`feedbackCategories` (default `other`); metadata keys that start with a
letter and use letters, digits and underscores (at most 40 characters),
scalar values of at most 500 characters, at most 8 KB in all; a capture
time within the last day; a screenshot of at most 1,000,000 bytes and
4,000,000 pixels, a still JPEG, PNG or WebP. A `UIImage` is scaled to fit
1600 by 1600 and encoded as JPEG once, when the report is built.

Usage: a text report draws one shared usage event. A screenshot adds
20,000, reserved when the report is accepted.

Retries: the SDK makes one attempt per step and never retries a report on
its own, because a screenshot reserves usage. The `RavensightReport` value
fixes the `clientId`, the capture time and the screenshot bytes. The server
deduplicates a submission by `clientId` **within one session only**:

* Same value, same session token: the same submission. The server returns
  it and the SDK carries on from where it stopped. This is the only safe
  retry, and what the example above checks.
* Same value after the session changed (a `401`, the session timing out,
  `resetDeviceId`, a relaunch): the server sees a new submission. It is
  stored again, and a screenshot reserves another 20,001 usage events.

The server allows two upload attempts per submission and releases an
unfinished screenshot submission's reservation after 15 minutes. A
different message under the same `clientId` in the same session is refused
with `submission_conflict`.

Refusals: `disabled` while tracking is off (opted out, stopped, disabled or
switched off by the server), with no request. Local: `empty_message`,
`message_too_long`, `invalid_category`, `invalid_metadata`,
`invalid_report`, `invalid_capture_time`, `invalid_image`,
`image_too_large`. `no_session` when no session opened within 10 seconds.
From the server: `report_limit`, `event_limit`, `attachments_unavailable`
(send text instead), `feature_disabled`, `submission_conflict`,
`upload_limit`, `upload_closed`. `invalid_upload` when the upload address
was refused before sending, `upload_failed` when the upload to storage
failed (any answer outside 2xx, a redirect included), `report_canceled`, and `report_processing` when the image was
still being checked after the last status check (submit the same value
again later to see the result). A `403 tracking_disabled` or
`playtest_job_closed` stops the SDK like any other endpoint.

`submitFeedback` stays as the lighter text only call (`POST /feedback`, a
message, a category and a rating).

## Session hand-off

`Ravensight.sessionToken` is the current session token, nil until a session
opens. If your game server also sends events for this player, pass the token
to it and have it open its session with `joinToken`, so server events land
in the player's session. The SDK never computes a session id itself.

## Playtest

A Ravensight Playtest run identifies itself with a token and a run id, from
`RavensightConfiguration.playtestToken` and `playtestRunId`, or else from
the `RAVENSIGHT_PLAYTEST_TOKEN` and `RAVENSIGHT_PLAYTEST_RUN_ID` launch
environment variables. On the Simulator, `xcrun simctl launch` passes a
variable through when you prefix it with `SIMCTL_CHILD_`; an automation
server can set it in the app's launch environment. With a token:

* the run sends the device id `pt-<runId>`, in memory only, exposed as
  `playtestDeviceId`. It is never saved and the saved id is never
  overwritten by it. `deviceId` keeps returning the durable id (empty on an
  install that has never run a normal session), so an app that mirrors
  `deviceId` never stores a synthetic id;
* every request carries `X-Ravensight-Playtest: <token>`;
* the saved player opt-out is ignored and `setTrackingEnabled` only logs a
  line. `resetDeviceId` saves a new durable id for the next normal launch
  and returns it; the run keeps its `pt-<runId>`. `stopAllTelemetry` stops
  the run;
* the persisted queue is not used;
* a token without a run id never runs as a real player: nothing is sent and
  the reason is `session_failed`;
* `403 playtest_job_closed` (reason `playtest_job_closed`) or `403
  invalid_playtest_token` (reason `session_failed`) stops the run and
  clears the queue.

`RavensightClient.isPlaytest` (also `isSynthetic`) says whether a token was
found. Leave both unset in a build for real players.

## Playtest pause hook (macOS)

A playtest runner on the same Mac can pause your game while its playtester
decides, slow it down, or run it for an exact stretch of game time. Swift has
no global game clock, so this SDK cannot pause your game by itself: it holds
the scale the runner asks for and tells your game. **A game that does not
register the handler below is not paused**; the runner then plays it in real
time, as before.

```swift
Ravensight.start(ingestKey: "gt_live_your_key")
Ravensight.setPlaytestTimeHandler { scale in
    // 0 is paused, below 1 is slow motion, 1 is normal speed.
    gameSpeed = scale
    return true // false refuses, and the runner is told
}

// In your update, scale your game time:
let dt = realDelta * Ravensight.playtestTimeScale
```

* It starts only on macOS, only when the runner's launch environment holds
  `RAVENSIGHT_PLAYTEST_CONTROL`, `RAVENSIGHT_PLAYTEST_TOKEN` and
  `RAVENSIGHT_PLAYTEST_RUN_ID`, checked once in `start()`. A player's build
  never has them, so it never opens a socket. iOS and tvOS builds never start
  it. `RavensightConfiguration.playtestControl = false` switches it off.
  Command line arguments never turn it on. It needs no ingest key.
* Register the handler before `start()` or right after it, in the same main
  thread turn, so the runner sees it. `unscaledTimeStops: true` tells the
  report that nothing in your game moves on real time while paused.
* The SDK ticks the hook from a main run loop timer, so the handler runs on
  the main thread. If you call `Ravensight.playtestTick(realDeltaMs:)` once a
  frame from your own loop, the timer stops and the handler runs on the
  thread that calls it. The handler must not wait on another thread.
* It connects only to `127.0.0.1`, and both sides prove they hold the run's
  secret before any command is obeyed; the secret itself is never sent,
  logged or saved. Nothing on the channel reaches Ravensight's servers.
* A pause always ends: with no word from the runner for its timeout (30
  seconds by default) the game resumes on its own. A lost runner, a refused
  proof or anything malformed closes the channel, gives the game its own
  speed back and never reconnects.

### 3D view for the playtest

A 3D game can also let the runner read its camera, its player and its level
bounds, so the playtest can spot a player stuck on geometry or fallen out of
the world, a camera inside a wall or upside down, and moves that get nowhere.
It is opt in: register a view provider next to the time handler.

```swift
Ravensight.setPlaytestViewProvider {
    guard let camera = activeCamera else { return nil } // a menu, a loading screen
    return RavensightView3d(
        camera: .init(position: camera.position, forward: camera.forward, up: camera.up,
                      obstructed: camera.isInsideGeometry, obstructedBy: camera.blockerName),
        player: .init(name: "Player", position: player.position, velocity: player.velocity,
                      grounded: player.isOnFloor, againstWall: player.hitWallSinceLastRead),
        world: .init(min: level.boundsMin, max: level.boundsMax),
        gamePaused: pauseMenu.isOpen)
}
```

* Units are metres and Y is up. Each vector is three `Double`s. `forward`
  and `up` need not be unit length; the SDK scales them. `player` and
  `world` are optional. `gamePaused` is your own pause menu, never the
  playtest's pause.
* The view is offered only together with a time handler, and only when the
  provider is registered by the time the runner connects (register both
  before or right after `start()`). Pass `nil` to remove it.
* Return `nil` when there is no 3D view right now. A provider that throws, or
  a view with a number that is not finite or is more than 1,000,000 in size,
  answers "no view" for that read, never an error. Names lose control
  characters and are cut to 64 characters.
* The provider runs only when the runner asks, on the thread that ticks the
  hook. Nothing reads your game on its own.
* Only the runner that launched the game on the same Mac reads the view. It
  is not sent to Ravensight; only the findings the runner draws from it join
  the playtest report.

### Game frames for the playtest

The runner has to see your game. It can take a screenshot of the window,
but on a Mac that needs the Screen Recording permission, which the person
running the playtest may not have given. Your game can hand the runner its
own frames instead: register a frame provider next to the time handler.

The provider gets a `deliver` function and calls it once with a
`RavensightFrame` (the PNG's width and height in pixels and its bytes) or
`nil`. It may call it at once, or later from any thread, for example right
after the next frame is drawn. `RavensightFrame(cgImage:)` encodes a
`CGImage` as PNG at its pixel size.

An AppKit view:

```swift
Ravensight.setPlaytestFrameProvider { deliver in
    let bounds = gameView.bounds
    guard let rep = gameView.bitmapImageRepForCachingDisplay(in: bounds) else { return deliver(nil) }
    gameView.cacheDisplay(in: bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { return deliver(nil) }
    deliver(RavensightFrame(width: rep.pixelsWide, height: rep.pixelsHigh, png: png))
}
```

A Metal game (`MTKView` with `framebufferOnly = false`), after drawing:

```swift
var frameWanted: ((RavensightFrame?) -> Void)?
Ravensight.setPlaytestFrameProvider { deliver in frameWanted = deliver }

func draw(in view: MTKView) {
    // ... encode the frame, commit its command buffer and call waitUntilCompleted() ...
    if let deliver = frameWanted, let texture = view.currentDrawable?.texture {
        frameWanted = nil
        let image = CIImage(mtlTexture: texture, options: nil)?.oriented(.downMirrored) // Metal's rows run top down
        let cg = image.flatMap { ciContext.createCGImage($0, from: $0.extent) }
        deliver(cg.flatMap { RavensightFrame(cgImage: $0) })
    }
}
```

* Send the whole drawable area at its pixel size, as the player sees it: on
  a Retina display a 640 by 360 point window is 1280 by 720 pixels.
* Your game keeps drawing while the runner holds it paused, so frames work
  while paused, and taking one does not run game time or change the pause.
* No frame is sent when the provider gives `nil`, throws, gives a side
  outside 1 to 16,384 pixels, no bytes or more than 16,777,216 bytes, or has
  not delivered within 2,000 ms. A later or second call of `deliver` is
  ignored.
* Frames are offered only together with a time handler, and only when the
  provider is registered by the time the runner connects. Pass `nil` to
  remove it.
* The provider runs only when the runner asks, on the thread that ticks the
  hook. Only the runner that launched the game on the same Mac reads the
  frames, over the same local channel, in pieces of 36,864 bytes. Nothing is
  sent to Ravensight.

## What this SDK supports

| Platform surface | In this SDK |
| --- | --- |
| Events, sessions, batching, kill switch | Yes. |
| Feedback text (`POST /feedback`) | Yes: `submitFeedback`. |
| Player Reports with a screenshot | Yes, since 0.3.0: `submitReport`. A screenshot is sent only when you pass one; the SDK has no screen capture and no report form UI. |
| Playtest tagging | Yes: token and run id from the configuration or the launch environment, the `X-Ravensight-Playtest` header, `pt-<runId>` in memory. Not from command line arguments. |
| Player opt-out | Yes: `setTrackingEnabled`, saved. Plus `stopAllTelemetry` for a stop that also covers synthetic sessions. |
| Persisted queue | Yes, on by default: `persistQueue`. Each event keeps its `rs_event_id` and origin through it. |
| Public builds | Yes, since 0.4.0: `gt_pub_` keys, inert without a key (`optional`), `consent = .optIn`, `distribution`, `rs_event_id`, the 8 KB cap and a refused key ending the run. See "Public builds". |
| Journeys | Not in this SDK. There is no journey API here; when your Ravensight project has journeys enabled, the server builds them from the level events you track (see "Levels and deaths"). |
| Design suggestions | Experimental: `fetchSuggestions`. |
| Error capture | Yes, unreleased: Objective-C exceptions and system crash reports, sent on the next launch, plus `Ravensight.log`. See "Automatic error capture". |
| Sampled positions | Yes, since 0.8.0: `samplePositions`, off until the studio turns it on. See "Sampled positions". |
| Playtest pause hook | Yes, unreleased, macOS only: `setPlaytestTimeHandler` and `playtestTimeScale`. The game applies the scale; without a handler it is not paused. Optional 3D view with `setPlaytestViewProvider` and game frames with `setPlaytestFrameProvider`. See "Playtest pause hook (macOS)". |
| Screen capture, a report form, push, purchases | Not in this SDK. |

## Narrative sample

`Examples/NarrativeSample` is a small Swift package for a narrative game:
persisted run and encounter ids, a monotonic foreground clock with an
explicit idle estimate, save and resume keeping the run id, a reroll as a
separate attempt that rolls the story back, and earned versus loaded
progression (one snapshot event on load, an unlock event only for a new
earning). Its `QUERIES.md` has the matching queries: time per run as the
MAX of a cumulative total, never a SUM, and choices grouped by game version
and a stable key.

```bash
cd Examples/NarrativeSample
swift test                                   # the rules, no network
RAVENSIGHT_INGEST_KEY=gt_live_your_key swift run   # the SwiftUI front end on macOS
```

### Timing and privacy

If your app reads `ProcessInfo.systemUptime`, or another API Apple lists as
required-reason, for its own clock, the app needs its own
`PrivacyInfo.xcprivacy` declaration for that API. The Ravensight package's
manifest covers only the SDK's own use. For `systemUptime`, add this to the
app's manifest:

```xml
<key>NSPrivacyAccessedAPITypes</key>
<array>
    <dict>
        <key>NSPrivacyAccessedAPIType</key>
        <string>NSPrivacyAccessedAPICategorySystemBootTime</string>
        <key>NSPrivacyAccessedAPITypeReasons</key>
        <array>
            <string>35F9.1</string>
        </array>
    </dict>
</array>
```

`35F9.1` is the reason for measuring time elapsed within the app. Confirm the
reason against Apple's current list for your use. Transmit elapsed in-app
intervals (the sample's `foreground_seconds_total`), never the raw uptime,
which is time since boot and reveals more about the device than the analysis
needs.

## Concurrency contract

Every public call is non blocking and safe from any thread. All SDK state is
owned by one private serial dispatch queue; public methods forward onto it
and return immediately. The read only properties (`isReady`,
`isTrackingEnabled`, `isEnabled`, `isOptedOut`, `statusReason`,
`sessionToken`, `deviceId`, `queuedEventCount`) read a lock protected
snapshot and never wait on network work. Completion handlers and
`onStatusChange` are always delivered on the main queue. This is a design
contract, not a compiler proof: the package is built in Swift 5 language
mode and the client is `@unchecked Sendable`. The SDK never
throws into game code. The one place it blocks is the quit path, for at most
1.5 seconds.

## Architecture

```
Sources/Ravensight/
  Core/                              no URLSession dependency
    RavensightCore.swift             the whole protocol as a pure state machine
    RavensightTransport.swift        transport protocol plus request and response
  RavensightClient.swift             serial queue driver, timers, lifecycle handlers
  RavensightReports.swift            Player Reports: the report value and its requests
  RavensightQueueStore.swift         the opt-in persisted queue file
  RavensightStats.swift              stats, delivery status and flush outcome types
  RavensightPlaytestControl.swift    the playtest pause hook (macOS): core, channel, glue
  RavensightView3d.swift             the optional 3D view for the playtest and its encoder
  Ravensight.swift                   the static facade
  RavensightConfiguration.swift      configuration and error types
  RavensightLifecycle.swift          UIKit and AppKit notifications to the handlers
  RavensightURLSessionTransport.swift  the production transport
  PrivacyInfo.xcprivacy              the privacy manifest
```

`RavensightCore` is a pure, clock injected state machine: it never performs
I/O and never reads a clock. A driver asks it what to do next, performs the
request it was handed and feeds the response back, passing the current time
into every call. The lifecycle handlers live on `RavensightClient`, so the
tests call them directly without UIKit or AppKit notifications.

## Running the tests

```bash
swift build
swift test
```

The suite needs no network and no app: `RavensightCoreTests` drives the
state machine with a fake clock and hand built responses, and
`RavensightClientTests` drives the client over a fake transport, a fake
clock and a throwaway `UserDefaults` suite (opt-out in every order, reset,
key refusal, kill switch, batching, feedback, the 30 minute rule, the cold
launch marker, background launches and playtest runs),
`RavensightControlTests` covers the stop-all control, synthetic identity,
the persisted queue in a temporary directory and the delivery counters,
`RavensightPublicBuildTests` covers the public build rules (inert without
a key, opt-in before and after the yes, distribution, a refused key, jitter
bounds, `rs_event_id` shape and persistence, the 8 KB cap),
`RavensightCampaignLinkTests` covers the campaign link (sent once, kept
after a failed session, consent, playtest runs, nothing saved), and
`RavensightReportTests` checks every Player Reports request shape and
refusal against a stub transport, `RavensightPauseHookTests` runs the pause
hook's shared vectors (`Fixtures/pause-hook-vectors.json`, a byte-identical
copy of the platform's file) and a real loopback handshake against a fake
runner, and `RavensightPositionTests` covers
sampled positions (the interval from both answers, the cap, consent, the
background, the getter's errors and the event as sent). To run the same suite on the iOS
Simulator:

```bash
xcodebuild test -scheme Ravensight -destination 'platform=iOS Simulator,name=iPhone 17,OS=27.0'
```

Pick any simulator `xcodebuild -showdestinations -scheme Ravensight` lists.

## Device id and privacy

The SDK generates a random device id on first run (`dev_` plus 32 hex
characters, from 16 bytes of the system's secure random generator) and
stores it in `UserDefaults` under `ravensight_device_id`. An id saved by an
earlier version is kept as it is. With `consent = .optIn` it is created at
the player's first yes, not before, and without a key it is never created. No hardware identifier, advertising id,
IP based fingerprint or personal data is collected by the SDK itself. Only
the events you choose to send leave the device, plus two device fields on
the session (turn them off with `sendDeviceInfo = false`):

| Field | What | Source |
| --- | --- | --- |
| `device.model` | the model identifier, such as `iPhone15,2`, never a serial | `utsname.machine` |
| `device.osVersion` | the OS version only, such as `17.4.1` | `ProcessInfo.operatingSystemVersion` |

No GPU name is sent. Country is never sent by the SDK. Each value is
trimmed, kept to printable characters and cut to 128 characters. When you
call `setCampaignLink`, one session also carries that link id (see
"Campaign links"); it is never saved. These are
device information, not a device identifier, so the privacy manifest needs
no new category; check this against Apple's categories before release.

See "Opting out and resetting" for the player's controls.

### Privacy manifest

The package ships `PrivacyInfo.xcprivacy`, which Xcode merges into your
app's privacy report. It declares:

* `NSPrivacyTracking`: false, with no tracking domains.
* `NSPrivacyAccessedAPITypes`: `NSPrivacyAccessedAPICategoryUserDefaults`
  with reason `CA92.1`. The SDK reads and writes its own keys (device id,
  opt-out, opt-in, background marker, the crash reports already sent, the
  identify hash) and
  nothing else. The persisted queue file is
  written and read without any API that needs a declared reason.
* `NSPrivacyCollectedDataTypes`: Device ID and Product Interaction, each not
  linked to the player, not used for tracking, purpose Analytics. Crash Data
  and Other Diagnostic Data (error capture's messages, stacks and trail),
  each not linked to the player, not used for tracking, purposes Analytics
  and App Functionality.

Why not linked: the only identifier the SDK sends is the random per-install
`dev_` id. It is not an account, email, or any id your app or another
company holds, and the SDK never joins it to one. If your game links
Ravensight data to a player's account (for example by sending an account id
in event data), declare these types as linked in your own manifest.
Turn off `captureErrors` and you can drop Crash Data and Other Diagnostic
Data from your store form.

A game that sends gameplay events and nothing else can declare Device ID and
Product Interaction as not linked to the player and not used for tracking,
and needs no tracking permission prompt. If your events carry anything more
(a player name, purchases), declare that yourself. The same goes for
Player Reports: if your game sends them, declare the player's text and any
screenshot as the data types your store form asks for. The row by row answers
for the App Store and Google Play forms are at
https://ravensight.io/docs/#privacy-label.

If your own code reads a required-reason API such as `ProcessInfo.systemUptime`
for timing, it needs its own manifest entry; see "Timing and privacy" under
"Narrative sample". For build configuration and keeping test and preview
runs out of your data, see [docs/XCODE_SETUP.md](docs/XCODE_SETUP.md).

## License

MIT. Copyright 2026 Reality Software Entertainment.

## Remote configuration and experiments

Held release: deploy the platform config endpoint before enabling this SDK.
Config is public game data, never credentials. A successful session starts a
background config fetch using the existing ingest key.

```swift
let client = Ravensight.start(ingestKey: "YOUR_PUBLISHABLE_INGEST_KEY")
client.onConfigReady = { result in
    let speed = client.getConfig("movement_speed", default: 4.0)
    print(result.source, speed)
}
Ravensight.fetchConfig { result in print(result.source) }
```

Readiness and fetch completions run on the main queue. Sources are `network`,
`cache` and `default`. Concurrent requests share a fetch; after five seconds the
SDK resolves with cached values or defaults and discards any late response.
Getters are thread-safe and support Bool, Int, Double, String, dictionaries and
arrays, without coercing booleans or strings. Container values are copied.

One persistent cache is scoped to endpoint, key, device, platform and build.
Offline/malformed responses preserve it. Playtests do not persist config.
Consent and identity changes discard late results.

Exposure: a fetch alone is not an exposure. The first `getConfig` call in a
run (any key) marks every experiment the last fetch assigned as exposed:
one `rs_exposure` event is queued then, and every event queued after it
carries `rs_exp_<key>` = `<variant>`. Events queued before carry no tag, and
an event stored offline keeps the tag it was queued with. An experiment
missing from a later fetch is no longer tagged. A well-formed `rs_exp_`
value your game sets itself is kept; a malformed one is replaced. A run is
one launch of the client; `resetDeviceId` starts a new one. Do not log or
display the device id beside config values: anyone holding the build's key
and a device id can fetch that device's config. A fresh config response uses one ordinary
event; an unchanged ETag is free. Keep safe defaults for first launch and offline
play. Config calls and cached values are unavailable while tracking is disabled.

## Ads and attribution

```swift
// An impression with revenue, in micros of the currency: 0.0015 USD.
client.trackAdRevenue(network: "admob", format: "rewarded", placement: "level_end",
                      revenueMicros: "1500", currency: "USD")

// From a mediation callback's values; the mediation SDK is never linked here.
client.trackAd(.fromAppLovinMax(revenue: ad.revenue, networkName: ad.networkName,
                                format: ad.format.label, placement: ad.placement))
client.trackAd(.fromAdMob(valueMicros: value.value.int64Value, currencyCode: value.currencyCode,
                          adSourceName: sourceName, format: "rewarded", placement: "shop"))
client.trackAd(.fromIronSource(revenue: revenue, adNetwork: network, adUnit: adUnit, placement: placement))
client.trackAd(.fromTopOn(publisherRevenue: revenue, currency: currency, networkName: network,
                          adType: adType, placement: scenario))

// Clicks, rewards and failures carry no revenue.
client.trackAd(RavensightAd(network: "admob", format: "rewarded", result: "rewarded", placement: "level_end"))

// Where the install came from, once per install.
client.setAttribution(RavensightAttribution(source: "store_referrer", campaign: "spring"))
```

* Revenue is a digit string of micros, never a float. A mediation double
  is formatted to decimal text and converted on its digits, rounding half
  up (`RavensightAd.microsFromDouble`, `RavensightAd.microsFromDecimalString`).
* One currency per event, as the mediation SDK reported it. Never converted.
* Revenue is sent only on `shown`. Revenue without a three letter currency,
  or on another result, is refused locally and nothing is queued.
* Mediation format labels map to `banner`, `interstitial`, `rewarded`,
  `native`, `app_open` or `other` (`RavensightAd.mapFormat`).
* `setAttribution` sends one `rs_attribution` event per install and saves a
  flag in `UserDefaults` (`ravensight_attribution_sent`); `resetDeviceId`
  forgets it. Pass `client.deviceId` to an attribution partner as its
  customer user id if you use one.

The server must know the `rs_ad_` and `rs_attr_` keys before a public key
accepts them: use these helpers only with a server release that has them.

## Contributing

Install the local checks once per clone: `git config core.hooksPath .githooks`. The pre-push hook then runs this repository's tests before every push, with a time limit, and refuses the push if they fail. CI runs nightly and on demand, not on pushes or pull requests, so this hook is where a change is checked first.
