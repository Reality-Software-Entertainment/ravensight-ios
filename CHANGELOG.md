# Changelog

## [0.9.0] - 2026-12-03

### Added

- Game frames for the playtest, opt in: `Ravensight.setPlaytestFrameProvider`
  hands the local playtest runner the game's own frames as PNG
  (`RavensightFrame`, with `RavensightFrame(cgImage:)` to encode a
  `CGImage`), at once or later through a callback, so the runner needs no
  Screen Recording permission. With a time handler the hello offers
  `frame`; frames go in pieces of 36,864 bytes. A provider that gives
  nothing, throws, gives an image over the limits or nothing within 2,000 ms
  answers no frame. Nothing is sent to Ravensight. Checked against the
  `frame` section of the shared pause hook vectors.
- The 3D view for the playtest, opt in: `Ravensight.setPlaytestViewProvider`
  returns a `RavensightView3d` (camera, optional player and level bounds, in
  metres with Y up) that only the local playtest runner reads through the
  pause hook, to find a stuck player, a fall out of the world or a camera in
  a wall. Offered only with a time handler; nothing is sent to Ravensight.
- The playtest pause hook, macOS only: a playtest runner on the same Mac can
  pause, slow and step the game between its playtester's decisions.
  `Ravensight.setPlaytestTimeHandler(_:unscaledTimeStops:)` gets the scale
  (0 paused) and applies it; `Ravensight.playtestTimeScale` gives the same
  value to read each frame; `Ravensight.playtestTick(realDeltaMs:)` lets the
  game's own loop drive it instead of the SDK's main run loop timer. A game
  without a handler advertises nothing and is played in real time.
- Off unless the runner's launch environment carries its control string,
  token and run id. Loopback only, mutual HMAC-SHA256 challenge and response
  (the secret never crosses the socket), constant-time compares; any
  malformed line, refused proof or lost runner closes it and resumes the
  game, and a pause always times out on its own.
  `RavensightConfiguration.playtestControl = false` switches it off.
- A timed out pause and a lost runner end the pause even when the game's
  handler returns false: the handler is called once with the running scale,
  `playtestTimeScale` goes back to it, and the `auto_resumed` notice says
  `handler_refused`. Without a handler the hello says `pause_mode` `none`.
  The game challenge comes from `SecRandomCopyBytes`.

## [0.8.0] - 2026-11-29

Sampled positions for Level heatmaps. Needs a Ravensight server that
answers `positionSampling` on the settings and session answers; against an
older server nothing is sampled.

### Added

- `samplePositions(_:)` and `stopSamplingPositions()`, on `Ravensight` and
  on `RavensightClient`, plus `isSamplingPositions`. The getter returns a
  `RavensightPosition` (`x`, `y` in the game's units and `level`) or nil
  when there is nothing to sample, and runs on the main thread. The SDK
  samples at the interval the game's settings give
  (`positionSampling.intervalSeconds`: 2, 5, 10, 30 or 60 seconds; absent,
  0, 1 or anything else is off) and sends each sample as one `rs_position`
  event with `rs_kind` `position`, `rs_x`, `rs_y` and `level`, through the
  normal queue. A new interval restarts the timer and 0 stops it.
- At most 3,600 samples a session, counted again for a new session. Nothing
  without consent, without a key, while tracking is off or stopped, or while
  the app is in the background (iOS) or not focused (macOS). A getter that
  throws, or returns a coordinate that is not finite or an empty level,
  sends nothing and warns once.
- `position` is a known `rs_kind`.

Error capture scrub contract version 8.

### Fixed

* A web address joined to the word before it (`1.https://...`,
  `-https://...`, `éhttps://...`) now loses its query and fragment, a query
  or fragment with `(` or `)` in it is removed whole, and a web address
  inside another address's path loses its own user name and password.
* Bearer tokens, `gt_` keys, token-shaped strings and IP addresses next to
  a letter outside ASCII (`égt_live_...`, `ſBearer ...`, an address
  followed by the Kelvin sign) are now scrubbed, upper and lower case are
  matched for plain ASCII letters only, and spaces
  outside ASCII (a no-break space, an ideographic space) are read the way
  the server reads them.
* An email address glued to the end of another (`a@b.com_c@d.com`) is now
  scrubbed too.
* IPv6 short forms are scrubbed whole: `::1`, `fe80::1` and an address that
  ends in an IPv4 address (`::ffff:1.2.3.4` and `::1.2.3.4` become one
  `[ip]`).
* Every scrub rule now runs in time linear in its input, so a long hostile
  log line can no longer stall the thread that logged it. The shared scrub
  vectors are version 8 (132 cases and 51 timing cases).

### Changed

- Screenshot uploads only go to Ravensight's own file host (or today's
  storage host until the switch), and are refused before sending
  otherwise, with the new error code `invalid_upload` (before, a non
  https address failed with `upload_failed`). Uploads never follow a
  redirect; a redirect answer is a failed upload (`upload_failed`).
- A transport you supply must not follow redirects, and must send a
  screenshot upload only to the address the SDK passes in. See "Custom
  transports" in the README.

## [0.7.1] - 2026-11-28

Error capture scrub contract version 7 and the log severity of contract
version 7. No API change.

### Fixed

- The scrub catches long secrets with no digit. A run of 32 or more
  characters from `A-Z a-z 0-9 + / = _ -` is kept only when it is a name
  or a path; on doubt it becomes `[token]`. A word part is lowercase,
  CamelCase or up to 6 capitals and digits, always under 32 characters,
  with its digits one run of at most 4 at its end (and a capitals part
  with a digit at most 3 characters, as in `UE5`). A name has no digit and
  no `/`, every `_` or `-` part is a word, and it reads as code: followed
  by `(` or ` (`, or right after `.` or `::`. A digit-free mixed-case,
  base64 or passphrase key now becomes `[token]`, quoted or not.
- A path is kept only with evidence: it starts with `/`, or is followed by
  a real file extension (a dot, 1 to 6 letters or digits, then the end or
  a character outside the run). Every piece is under 32 characters and
  made of words. `ab12cd/ef34gh/...`, `/v1/download/abc123def456/...` and
  `/AB12/CD34/...` now become `[token]`. A long name with no call or member
  context, a name part of 32 or more characters and a relative folder with
  no extension are scrubbed too; that is the accepted cost.
- A call counts only when no combining mark follows the `(`, a path piece
  has no doubled, leading or trailing `_` or `-`, and a Windows home is
  scrubbed after a digit too (`1C:\Users\ann` becomes `1~`). Each only
  scrubs more.
- A URL loses its user info up to the last `@` (`user:pa@ss@host`), and an
  empty home folder name (`C:\Users\/...`) still becomes `~`.
- `Ravensight.log(_:level: .error)` is captured at severity `error`, as
  the Godot SDK sends `push_error()`. 0.7.0 and earlier sent `warning`. A
  full boot hold still drops a log line, never a crash, to make room.
- The shared scrub vectors are version 7.

## [0.7.0] - 2026-11-21

Needs a Ravensight server that offers identify (the session answer carries
`identify.salt`). Against an older server identify does nothing.

### Added

- `Ravensight.identify(_:)`, `Ravensight.resetIdentity()` and
  `Ravensight.isIdentified` (also on `RavensightClient`), for games with
  their own sign-in. The id is checked on the device (not empty, at most
  256 UTF-8 bytes, no `@`, never trimmed) and refused with `false` and one
  console line. Only an HMAC-SHA256 of the id, keyed with the game's salt
  from the session answer, is sent to `POST /api/v1/identify`, once per
  session, with the key and the session token. The raw id is held in memory
  until the salt is known and is never saved: `ravensight_identity` holds
  `{ salt, accountHash }`.
- A stored identity made under another salt is deleted, never sent. A
  different account runs `resetIdentity()` first. `resetIdentity()` deletes
  the identity and switches to a fresh device id as `resetDeviceId()` does;
  `resetDeviceId()` alone keeps it. Opting out deletes it.
- Answers: 200 is done for the session; 404 and `invalid_account_hash` stop
  identify for the launch, and a second `no_session` in a row stops it until
  `resetIdentity()`; every other
  answer, offline included, waits for the next session. No retry loop.
  Identify never enters the event queue or the queue file, never opens a
  session while a Retry-After or backoff holds sending, and never becomes the
  delivery record.
- Called before this launch's salt is known, the id is held and hashed under
  the salt the session answer brings, even when it matches the stored
  identity; the last call before the salt wins.
- `Ravensight.setCampaignLink(_:)` (also on `RavensightClient`): pass the
  `rs_link` id of the universal link or deep link that brought the player.
  A link id (24 hex characters, any case) is sent lower case, once, as
  `campaignLink` on the next `POST /session`, and kept for the next attempt
  until a session opens; anything else returns `false` and changes nothing.
  Memory only, held before `start`, never sent by a playtest run, and under
  the same key and consent rules as everything else. A server that does not
  know the field ignores it.

## [0.6.0] - 2026-11-06

Implements the Ravensight delivery, ads and attribution, exposure and
device field contracts. Needs a Ravensight server that accepts origins, signatures, gzip bodies,
`rs_exposure` and the `rs_ad_*` and `rs_attr_*` keys; the hosted service at
ravensight.io runs one.

### Added

- tvOS 15 or newer in `Package.swift`. The whole test suite passes on a
  tvOS simulator. On tvOS the saved queue and pending crash records live in
  Caches, the only folder a tvOS app may keep files in.
- Queue format version 2: each group carries its session's `origin` as the
  session answer gave it; events tracked under an earlier session are sent
  under the current one with that origin. Version 1 files are still read.
- gzip of batch bodies of 1,024 bytes or more; a `415` resends plain.
- Request signing when the session answer carries `signing`: HMAC-SHA256
  over the uncompressed body, clock corrected by `serverTime`, secret in
  memory only. Passes every vector in `delivery-vectors.json`.
- `trackAd`, `trackAdRevenue`, `setAttribution`, `RavensightAd` (micros from
  decimal text and doubles without multiplying, format mapping) and
  adapters for AdMob, AppLovin MAX, ironSource LevelPlay and TopOn that take
  callback values (no mediation SDK is linked).
- `sendDeviceInfo` (on): the model and OS version on the session.

### Changed

- `persistQueue` is on by default.
- Event timestamps are unix milliseconds.
- Restored events are sent under the current session with their origin,
  no longer under the old session's token.
- Exposure tagging follows the exposure contract: no tag until the first
  `getConfig` in a run, one `rs_exposure` then, stopped experiments
  untagged, and a well-formed `rs_exp_` value from the game kept.
- Response handling follows the delivery contract: `400` with `index` drops
  that event, another non-split `400` drops the request's events, `413`
  splits, one session reopen per `401`, a batch `403` keeps the events.
- Gameplay events now queue ahead of automatic error captures, not only
  outlive them at the cap, and never inside a batch in flight. Capture
  times (`atSec`) are sent in milliseconds like every other event.
- A capture saved by the last launch is restored into the live queue and
  sent under the current session, like every saved event.
- On a full queue an incoming capture now evicts the oldest queued capture
  (it was dropped before); with no capture queued it is still dropped, and a
  capture never evicts a gameplay event.
- An error's `rs_trail` is never written to the queue file; a capture
  restored from it is sent without its trail.
- Fixed: an event tracked right after the player's yes (or after
  `setEnabled(true)`) could be refused and lost when a work queue task
  republished the client state before the yes reached the core. The
  caller's choice now wins until the core has applied it.
- The queue file is written through one temporary file that is excluded
  from backups before it is renamed into place; the exclusion is checked
  and retried once (one warning, no contents, if it still fails), applied
  to an existing file on load, and a leftover temporary file is deleted on
  load, a failed write, an empty queue, opt-out and id reset.
- Backoff jitter is a factor in [0.5, 1) (was plus or minus 20 percent);
  `flush()` no longer cuts a `Retry-After` wait short.
- The 8 KB event check counts an error event's message, stack and trail
  one byte a character, as the server does, in `track()` as well as in the
  queue (`track()` measured the raw JSON and could drop such an event).

## 0.4.1 (held)

- Stop in-flight Player Reports after session changes, including identity reset during screenshot upload.
- Add session-start config fetching, scoped persistent cache, ETags and thread-safe typed getters.
- Deliver readiness callbacks on the main queue; discard late responses after identity or consent changes.
- Attach active experiment labels to newly tracked events with event-size checks.


All notable changes to this package are documented here.

## [0.5.0] - 2026-11-06

### Added

- Automatic error capture, on by default (`captureErrors`, default `true`).
  Installed only with a key, the player's consent and the game's error
  capture switch not off; the switch comes from the settings and session
  answers (`errorCapture: { enabled, trail }`).
- An Objective-C exception that ends the app is saved, scrubbed, by an
  uncaught exception handler chained to the earlier one, and sent on the
  next launch as one `error` event (`rs_source` `crash`, `critical`).
- Swift traps and other crashes are read from MetricKit crash diagnostics
  on the next launch and sent once each, as a short description and at most
  12 frames. No signal handler is installed.
- `Ravensight.log(_:level:)`: a trail line, and at `.error` a captured
  `warning` with `rs_source` `log`. `isCapturingErrors`.
- Device caps per session (30 captures, 3 per error, 6 a minute, 10
  trails), a boot hold of 5 until the first answer, and the server's scrub
  rules on the device, checked against the shared scrub vectors.
- A home folder scrubs as the whole name, spaces included, and
  `C:\Documents and Settings\<name>` is a home folder (scrub contract 5).
- Privacy manifest: Crash Data and Other Diagnostic Data, not linked, not
  tracking, purposes Analytics and App Functionality.

### Changed

- A `413` on a batch is handled like a `400` (split, then drop the one bad
  event) instead of being retried as is.
- A full queue drops an automatic error before any gameplay event.

## [0.4.0] - 2026-10-16

For games whose builds or source anyone can download. A game that passes
only a key behaves as on 0.3.1, except for the changes listed first.

### Changed for 0.3 games

- A `401` or `403` on the settings check or when opening a session (other
  than `403 tracking_disabled` and a refused playtest token) now ends the
  run: the queue is cleared, the persisted queue file is deleted, nothing
  is retried (an explicit `flush()` included) and nothing is saved at
  quit. It used to keep the queue and let `flush()` try again. A batch
  `401` still opens a fresh session first, and `statusReason` is still
  `invalid_key`. `isTrackingEnabled` is now false after a refused key.
- Every event's data gains an `rs_event_id` (a value of your own under that
  key is replaced). Events restored from a 0.3 queue file get one on load.
- Retry waits without a `Retry-After` carry plus or minus 20 percent
  jitter. `Retry-After` is still obeyed exactly.
- An event whose data is over 8,192 bytes as JSON is dropped before it is
  queued instead of being sent and refused by the server: `track` returns
  false, it counts in `droppedEvents`, one console line is printed for the
  run and `onFlush` reports `event_too_large`.
- `Ravensight.setTrackingEnabled` before `start` also writes
  `ravensight_optin` on a yes (and removes it on a no), since the consent
  mode is not known yet.

### Added

- **Inert without a key.** `start` with an empty ingest key stores
  nothing, writes no file, makes no request and installs no timer or
  observer. `statusReason` is `no_key`, `isEnabled` is false, `track`
  returns false, and one console line is printed unless
  `configuration.optional` is true. `RavensightClient.isInert` and
  `Ravensight.isEnabled` are new.
- **`consent = .optIn`** (`RavensightConsent`): no device id, saved queue,
  settings check or session before `setTrackingEnabled(true)`, which saves
  the yes under `ravensight_optin`. Events tracked before the yes are
  dropped; events right after it are queued while the settings check
  runs. Saying no again keeps the device id; `resetDeviceId()` before a
  yes forgets it and returns `""`. `.optOut` stays the default.
- **`distribution`**: a label of at most 40 characters sent on
  `POST /session`. An invalid one is ignored with one console line.
- **`rs_event_id`**: device id prefix, start time, a launch nonce from
  `SecRandomCopyBytes` and a counter, matching `^[A-Za-z0-9_-]{1,64}$`. It
  survives the persisted queue and a relaunch, and a resend carries the
  same ids.
- A "Public builds" section in the README, and `RavensightPublicBuildTests`
  (26 tests).

### Documentation

- [docs/XCODE_SETUP.md](docs/XCODE_SETUP.md): the startup check accepts a
  `gt_pub_` key, and notes that an empty key is now inert.

- [docs/XCODE_SETUP.md](docs/XCODE_SETUP.md): separate development and production ingest keys through xcconfig files and an explicit Info.plist template, reading the key at startup, suppressing telemetry under XCTest and SwiftUI previews, and checking the built bundle (proven on Xcode 27.0).
- A "Timing and privacy" note in the narrative sample section and its `QUERIES.md`: an app that reads `ProcessInfo.systemUptime` for its own clock needs its own privacy manifest entry, and should send elapsed in-app intervals, never raw uptime.

### Typed events and performance sampling (included in this release)

### Added

- Typed event helpers over `Ravensight.track`: `trackPurchase` (an `Int` or digit `String` amount), `trackResource`, `trackProgression` and `trackError`. They set the reserved `rs_*` properties, upper-case the currency, cut an error message to 200 characters and a stack to 2000, let the reserved keys win over `extra:`, and accept a `name:` override.
- Opt-in `performance` configuration flag. On iOS a `CADisplayLink` samples the frame rate once a second (at most 600 samples), and one `health` event per session (`rs_fps_median`, `rs_fps_p10`, `rs_memory_mb`, `rs_boot_ms`) is sent on `didEnterBackground`. Nothing is sent without samples. A no-op on macOS. Sampling stops with stopAllTelemetry, setEnabled(false) and an opt-out, and restarts when tracking resumes.
- The session request now carries `"sdk": "ios/<version>"`.

## [0.3.1] - 2026-10-15

### Fixed

- The coalesced queue write test waited a fixed time and could fail on a slow runner; it now waits on the write itself. No library behaviour changed.
- The README retry sample built the report inside its own initializer and did not compile; it now builds the report first and submits it.

## [0.3.0] - 2026-10-14

From the feedback of a native SwiftUI game on 0.2.0.

### Breaking

* `deviceId` is always the durable id. During a synthetic (playtest)
  session it used to return `pt-<runId>`; it now returns the saved durable
  id (empty on an install that has never run a normal session), and the
  synthetic id is `playtestDeviceId`.
* `resetDeviceId()` during a synthetic session used to do nothing and
  return `pt-<runId>`. It now saves a new durable id for the next normal
  launch and returns it; the synthetic run keeps its id and carries on.
  `Ravensight.resetDeviceId()` before `start()` under a playtest launch
  environment does the same instead of returning an empty string.

### Added

* `stopAllTelemetry()` and `resumeTelemetry()` on the client and the
  facade: one documented control that stops normal and synthetic sessions
  alike (timer stopped, queue cleared, track, feedback and reports refused,
  nothing saved). It is the same switch as `enabled` and `setEnabled(_:)`.
* `isSynthetic` and `playtestDeviceId`, and `Ravensight.deviceId`,
  `Ravensight.playtestDeviceId`, `Ravensight.isSynthetic`.
* `RavensightConfiguration.persistQueue` (default false): the queue in a
  bounded file under Application Support (at most 500 events, atomic
  writes, read at creation, deleted on opt-out, stop, reset and the kill
  switch, never used by a synthetic session). Restored events go out under
  the session they were queued in while it is still valid. Reads and
  coalesced writes happen on the SDK's work queue. With `persistQueue = false`, any
  queue file an earlier launch left is deleted at launch.
* `stats` (`RavensightStats`: `queued`, `delivered`, `pending`,
  `droppedEvents`, `restored`, `flushes`, `sessions`, `lastDelivery`),
  `lastDelivery` (`accepted`, `failed(status:)`, `offline`, with a
  timestamp) and `onFlush` with a `RavensightFlushOutcome` (`sent`,
  `status`, `error`, `pending`).
* Player Reports: `submitReport(category:message:screenshot:metadata:)`
  (a `UIImage` on iOS, `screenshotData:` bytes anywhere) and
  `submitReport(_ report:)` for a retry. It follows the server's report
  routes: `POST /reports`, then for a screenshot the upload form, the
  upload to report storage, finalize and at most 35 status checks. Limits
  are checked on the device first. One attempt per step, no automatic
  retry; the same `RavensightReport` value is the same submission only
  within the same session (a new session is a new, separately charged
  submission). Refused with
  `disabled` while tracking is off. A screenshot is only sent when the game
  passes one.
* `Examples/NarrativeSample`: run and encounter ids, a monotonic foreground
  clock with an idle estimate, save and resume, reroll with rollback,
  earned versus loaded progression, and `QUERIES.md`. CI runs its tests.
* README: the three privacy controls side by side for normal and synthetic
  sessions, a privacy sample, "Queued versus delivered", "Persisted
  queue", "Player Reports" and a table of what this SDK supports.

### Fixed

* The docs no longer leave `track()`'s return value open to reading as
  delivery: it is queue acceptance, and delivery is in `stats`,
  `lastDelivery` and `onFlush`.
* `setEnabled(_:)` updates `track()`'s answer before it returns, so a
  `track` right after a stop returns false.

## [0.2.0] - 2026-10-10

### Breaking

* `game_paused` and `game_resumed` are no longer sent by default. Set
  `trackPauseEvents = true` to keep them. On macOS a focus change sends
  nothing by default.
* `Ravensight.setEnabled(_:)` is deprecated in favour of
  `Ravensight.setTrackingEnabled(_:)`, which saves the player's choice. The
  old call still works as an unsaved runtime switch.
* `start()` makes no request while the SDK is disabled or the player has
  opted out, and an iOS launch into the background waits for the first
  foreground before `game_started`, the settings check and the session.
* `track()` no longer sends a request per call: the queue goes out on the
  flush timer, at 50 queued, on `flush()`, on background and on quit.
* The default `apiUrl` is the bare host `https://api.ravensight.io`; the SDK
  appends `/api/v1` and strips a trailing one.
* A `401`, or a `403` other than `tracking_disabled` or a playtest refusal,
  now stops automatic sending for the run (`invalid_key`) instead of being
  retried forever; a settings `401` no longer means "assume tracking on".
* Feedback with a category outside `feedbackCategories` or a rating outside
  1 to 5 fails locally (`invalid_category`, `invalid_rating`), and feedback
  while tracking is off fails with `disabled` (was `tracking_disabled`).
* The package now ships a `PrivacyInfo.xcprivacy` resource.

### Added

* `RavensightConfiguration.enabled` (default true, never saved),
  `trackPauseEvents`, `sessionTimeout` (1800 seconds), `playtestToken` and
  `playtestRunId`.
* `setTrackingEnabled(_:)`, saved in `UserDefaults` before it returns and
  callable before `start()`; `isOptedOut`; `resetDeviceId()`, which returns
  the new id. On the client and the facade.
* The iOS session rule: a marker on background, `game_exited` stamped at
  the background time after `sessionTimeout` and a new session, the cold
  launch marker reported once for an app swiped away in the background.
* `statusReason` and `onStatusChange` with the reasons `disabled`,
  `invalid_key`, `tracking_disabled`, `offline`, `rate_limited`,
  `session_failed` and `playtest_job_closed`.
* Ravensight Playtest support: token and run id from the configuration or
  the launch environment, `pt-<runId>` device id in memory only, the
  `X-Ravensight-Playtest` header on every request, `isPlaytest`.
* Public `sessionToken` for handing the session to a game server, and
  `feedbackCategories` and `sdkVersion`.
* `Sendable` on `RavensightClient` (checked by design: one serial queue and
  a lock), `RavensightConfiguration`, `RavensightRequest`,
  `RavensightResponse`, `RavensightError` and the URLSession transport, so a
  Swift 6 app builds against the package without diagnostics.
* `PrivacyInfo.xcprivacy`: `UserDefaults` with reason `CA92.1`, Device ID and
  Product Interaction (not linked, not tracking, Analytics), no tracking.
* Client tests over a fake transport, clock and storage for every opt-out
  order, reset, key refusal, the kill switch, batching, feedback, the 30
  minute rule, the cold launch marker, background launches and playtest.

### Fixed

* `Ravensight.setEnabled(false)` called before `start()` was silently
  ignored, so a player who opted out was still tracked. It is now held for
  the process and applied at `start()` (never saved, with a console line
  pointing at `setTrackingEnabled`).
* A session or batch answer that arrives after `resetDeviceId()`, an
  opt-out or `setEnabled(false)` is ignored, so the old identity's session
  is not adopted and a stale `202` cannot remove newer events.
* `game_exited` was only sent on `willTerminate`, which iOS rarely delivers,
  and a session survived any length of time in the background.
* A `403 tracking_disabled` from the session or batch endpoint is now the
  kill switch instead of a retry.
* `Retry-After` is honoured on `503` as well as `429`, and on the settings
  check.
* A batch `401` re-opens the session twice in a row before backing off.
* Fetching suggestions while tracking is off no longer makes a request.
* New device ids take 16 bytes from the system's secure random generator.

## [0.1.0] - 2026-08-29

First public beta.

### Added

* `Ravensight` static facade with `start`, `track`, `flush`, `submitFeedback`,
  `fetchSuggestions`, `setEnabled`, `isReady` and `shared`.
* `RavensightCore`, the complete protocol implementation as a pure, clock
  injected state machine with no URLSession dependency: sessions, batching at
  the 50 event server limit, the offline queue with a drop oldest cap of 500,
  re authentication on 401, `Retry-After` on 429, exponential backoff from 10
  seconds to 5 minutes, and oversize batch splitting on 400.
* `RavensightTransport` with a `RavensightURLSessionTransport` implementation
  over URLSession.
* Server side kill switch honored at boot via `GET /settings`.
* Device id persisted in `UserDefaults`.
* Automatic flush on a 5 second interval, on resign active, on entering the
  background (under a `UIApplication` background task assertion on iOS, a
  `ProcessInfo` activity on macOS) and on termination.
* XCTest suite driving the state machine with a fake clock and a fake
  transport; GitHub Actions CI running `swift test` on macOS.

### Known limitations

* Not yet verified inside a shipping app. See the beta notice in the README.
* The final flush on termination is best effort. A process that exits
  immediately can lose the last batch, since the queue lives in memory only.
