import Foundation

// Automatic error capture: the pure pieces (scrub, caps, trail, the event
// shape) and the two crash sources (an Objective-C exception persisted by a
// chained uncaught exception handler, and MetricKit crash diagnostics), both
// sent on the next launch. Nothing here performs network I/O.

/// One automatic capture, before the scrub and the caps.
struct RavensightCapture: Equatable {
    var source: String
    var severity: String
    var message: String
    var stack: String?
    var type: String?
    /// Unix seconds the error happened, when earlier than now (a crash from
    /// the last launch). Nil means now.
    var atSec: Int64?
}

/// The level of a line sent with Ravensight.log.
public enum RavensightLogLevel: String, Sendable {
    case debug
    case info
    case warning
    case error
}

/// The contract's on-device text rules.
enum RavensightErrorText {
    static let maxMessage = 200
    static let maxStack = 2000
    static let maxType = 100
    static let maxTrail = 1500
    static let maxTrailLine = 120
    static let trailLines = 20

    private static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        // The patterns are constants; a bad one is a programming error.
        return try! NSRegularExpression(pattern: pattern, options: options)
    }

    /// The server's rules (src/services/errorScrub.js), in its order: a URL
    /// loses its query, fragment and any user:password@; bearer tokens,
    /// JWT-shaped strings and gt_ keys become [token]; emails become
    /// [email]; home directories become ~; IPv4, full IPv6, and short IPv6
    /// with a digit in it, become [ip]; a run of 32 or more [A-Za-z0-9+/=_-] characters
    /// becomes [token] unless it is a name or a path (see scrubLongRuns);
    /// an IPv6 short form ending in an IPv4 address becomes [ip]; then the
    /// last URL passes. Contract version 8; the binding cases are
    /// docs/errors/scrub-vectors.json, copied into the tests.
    //
    // ICU's \b, \d and \s are Unicode and differ from the server's, so every
    // boundary is an explicit ASCII lookaround, every digit [0-9] and every
    // whitespace the JS set spelled out. Every pattern that starts with a
    // repeated class has a lookbehind for that class, so a match is tried
    // only where a run starts: linear time.
    private static let asciiBefore = #"(?<![A-Za-z0-9_])"#
    private static let asciiAfter = #"(?![A-Za-z0-9_])"#
    /// The JS whitespace set, for use inside a class.
    private static let ws = #"\t\n\u000B\f\r    -     　﻿"#
    /// A word character of the last URL passes: ASCII letters and digits,
    /// _ + . -, and every code point outside ASCII that is not whitespace.
    private static let schemeWord = #"A-Za-z0-9_+.\-\u0080-\u009F¡-ᙿᚁ-῿​-‧‪-‮‰-⁞⁠-⿿、-﻾＀-\x{10FFFF}"#
    /// Version 7's URL rule, unchanged (its case-insensitive scheme is spelled as both ASCII cases).
    private static let url = regex(#"(?<![a-zA-Z0-9+.-])([a-zA-Z][a-zA-Z0-9+.-]*://)(?:[^"# + ws + #"/?#'"<>]*@)?([^"# + ws + #"?#'"<>]*)(?:[?#][^"# + ws + #"'"<>]*)?"#)
    // No pattern takes .caseInsensitive: ICU folds case the Unicode way
    // (the long s and the Kelvin sign fold into ASCII letters), so both
    // ASCII cases are spelled out (contract version 8).
    private static let bearer = regex(asciiBefore + #"[Bb][Ee][Aa][Rr][Ee][Rr]["# + ws + #"]+[A-Za-z0-9\-._~+/]+=*"#)
    private static let gtKey = regex(asciiBefore + #"gt_[A-Za-z0-9_]+"#)
    private static let email = regex(#"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#)
    /// Contract version 8: an address glued to the end of the one before it
    /// (a@b.com_c@d.com) starts inside a run, where the lookbehind hides it.
    /// The email rule is version 7's; a pass after the long runs turns every
    /// address that starts right after an "[email]" into "[email]" too.
    private static let emailAt = regex(#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#)
    private static let rulesAfterEmail: [(NSRegularExpression, String)] = [
        // A home folder is the whole segment up to the next slash, quote, <,
        // >, ':' or end of line, spaces included (contract 5).
        (regex(#"[A-Za-z]:[\\/](?:[Uu][Ss][Ee][Rr][Ss]|[Dd][Oo][Cc][Uu][Mm][Ee][Nn][Tt][Ss] [Aa][Nn][Dd] [Ss][Ee][Tt][Tt][Ii][Nn][Gg][Ss])[\\/][^/\\'"<>:\r\n]*"#), "~"),
        (regex(#"/(?:Users|home)/[^/\\'"<>:\r\n]*"#), "~"),
        (regex(asciiBefore + #"(?:[0-9]{1,3}\.){3}[0-9]{1,3}"# + asciiAfter), "[ip]"),
        (regex(asciiBefore + #"(?:[0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}"# + asciiAfter), "[ip]"),
    ]
    private static let ipv6Short = regex(
        "(?:" + asciiBefore + #"[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{1,4}){0,6})?::(?:[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{1,4}){0,6}"# + asciiAfter + ")?")
    /// A short form that ends in an IPv4 address (::ffff:1.2.3.4, already
    /// ::ffff:[ip] here): hex digits and colons holding "::" right before
    /// ":[ip]". After the long runs, so it never starts inside one.
    private static let ipv6Mapped = regex(#"(?<![0-9A-Fa-f:])[0-9A-Fa-f:]*:\[ip\]"#)
    /// The last URL passes, after the long runs, so they only remove more
    /// than version 7: the scheme is the whole word before "://" (maybe
    /// empty) from a word boundary. Userinfo after every "://" first (the
    /// path is not consumed, so a nested URL loses it too), then the query
    /// and fragment, which run through ( and ).
    private static let urlUserinfoLast = regex(#"(?<!["# + schemeWord + #"])(["# + schemeWord + #"]*://)[^"# + ws + #"/?#'"<>]*@"#)
    private static let urlQueryLast = regex(#"(?<!["# + schemeWord + #"])(["# + schemeWord + #"]*://)([^"# + ws + #"?#'"<>]*)(?:[?#][^"# + ws + #"'"<>]*)?"#)
    private static let longRun = regex("(?<![A-Za-z0-9+/=_-])[A-Za-z0-9+/=_-]{32,}")
    // Contract version 7, ported from the server's errorScrub.js rule 6.
    // Scrubbing wins on doubt. A word part is lowercase, CamelCase or an
    // acronym (1 to 6 capitals or digits), always under 32 characters; its
    // digits are one run of at most 4 at its end, and an acronym with both
    // a capital and a digit is at most 3 characters (slot2, 2026, UE5; not
    // abc123def456 or AB12).
    private static let wordParts = [
        regex("^[a-z0-9]+$"),
        regex("^[A-Z][a-z0-9]*(?:[A-Z][a-z0-9]+)*$"), regex("^[A-Z0-9]{1,6}$"),
    ]
    private static let trailingNumber = regex("^[^0-9]*[0-9]{0,4}$")
    private static let capital = regex("[A-Z]")
    /// A real file extension: "." and 1 to 6 letters or digits, then the end
    /// or a character outside the run alphabet.
    private static let fileExtension = regex("^\\.[A-Za-z0-9]{1,6}(?![A-Za-z0-9+/=_-])")
    private static let maxWord = 32

    private static func hasDigit<S: StringProtocol>(_ text: S) -> Bool {
        return text.unicodeScalars.contains { $0.value >= 48 && $0.value <= 57 }
    }

    private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
        return pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func isWordPart(_ part: String) -> Bool {
        guard (part as NSString).length < maxWord,
              wordParts.contains(where: { matches($0, part) }),
              matches(trailingNumber, part) else { return false }
        let capsWithDigit = matches(wordParts[2], part) && matches(capital, part) && hasDigit(part)
        return !(capsWithDigit && (part as NSString).length > 3)
    }

    /// Made of words: split on "_" or "-", every part is empty or a word part.
    private static func isWords<S: StringProtocol>(_ text: S) -> Bool {
        return text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "_" || $0 == "-" }).allSatisfy { part in
            part.isEmpty || isWordPart(String(part))
        }
    }

    /// A path piece has no empty part (no doubled, leading or trailing "_"
    /// or "-"), as in version 6.
    private static func isPathWords<S: StringProtocol>(_ text: S) -> Bool {
        return text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "_" || $0 == "-" }).allSatisfy { part in
            !part.isEmpty && isWordPart(String(part))
        }
    }

    /// A combining mark in U+0300-036F, U+1AB0-1AFF, U+1DC0-1DFF,
    /// U+20D0-20FF or U+FE20-FE2F.
    private static func isCombiningMark(_ unit: UInt16) -> Bool {
        return (0x0300...0x036F).contains(unit) || (0x1AB0...0x1AFF).contains(unit) ||
            (0x1DC0...0x1DFF).contains(unit) || (0x20D0...0x20FF).contains(unit) || (0xFE20...0xFE2F).contains(unit)
    }

    /// A "(" at `at` with no combining mark right after it (fails closed).
    private static func callAt(_ a: [UInt16], _ at: Int) -> Bool {
        guard at < a.count, a[at] == 0x28 else { return false }
        return at + 1 >= a.count || !isCombiningMark(a[at + 1])
    }

    /// A name: no digit, no "/", made of words, and it reads as code: the
    /// text after starts with "(" or " (" (and no combining mark follows
    /// the "("), or the text before ends with "." or is "::". Quotes are
    /// not enough. The context is read in UTF-16 code units, as the
    /// server's JavaScript reads it.
    static func isName(_ run: String, before: String, after: String) -> Bool {
        guard !hasDigit(run), !run.contains("/"), isWords(run) else { return false }
        let a = Array(after.utf16), b = Array(before.utf16)
        let space: UInt16 = 0x20, dot: UInt16 = 0x2E, colon: UInt16 = 0x3A
        return callAt(a, 0) || (a.first == space && callAt(a, 1)) || b.last == dot || b == [colon, colon]
    }

    /// A path: a "/", every piece empty or under 32 characters and made of
    /// words, and evidence: it starts with "/" or `after` (up to eight
    /// characters after the run) starts with a real file extension.
    static func isPath(_ run: String, after: String) -> Bool {
        guard run.contains("/"), run.hasPrefix("/") || matches(fileExtension, after) else { return false }
        return run.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { piece in
            piece.isEmpty || ((String(piece) as NSString).length < maxWord && isPathWords(piece))
        }
    }

    /// Each long run becomes [token] unless it is a name or a path. Context
    /// is two UTF-16 units before and eight after, like the server.
    private static func scrubLongRuns(_ text: String) -> String {
        let ns = text as NSString
        let result = NSMutableString(string: ns)
        for match in longRun.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let run = ns.substring(with: match.range)
            let start = max(0, match.range.location - 2)
            let before = ns.substring(with: NSRange(location: start, length: match.range.location - start))
            let end = match.range.location + match.range.length
            let after = ns.substring(with: NSRange(location: end, length: min(8, ns.length - end)))
            if !(isName(run, before: before, after: after) || isPath(run, after: after)) {
                result.replaceCharacters(in: match.range, with: "[token]")
            }
        }
        return result as String
    }

    /// Replaces each match with what transform returns for it.
    private static func replace(_ pattern: NSRegularExpression, in text: String, _ transform: (String) -> String) -> String {
        let ns = text as NSString
        let result = NSMutableString(string: ns)
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            result.replaceCharacters(in: match.range, with: transform(ns.substring(with: match.range)))
        }
        return result as String
    }

    #if DEBUG
    /// Scrub calls so far. Tests only: proves a capped capture is never scrubbed.
    #if compiler(>=5.10)
    nonisolated(unsafe) static var scrubCalls = 0
    #else
    static var scrubCalls = 0
    #endif
    #endif

    static func scrub(_ value: String) -> String {
        #if DEBUG
        scrubCalls += 1
        #endif
        guard !value.isEmpty else { return value }
        var text = substitute(url, in: value, "$1$2")
        text = substitute(bearer, in: text, "[token]")
        text = replaceJwts(text)
        text = substitute(gtKey, in: text, "[token]")
        text = substitute(email, in: text, "[email]")
        for (pattern, template) in rulesAfterEmail {
            text = substitute(pattern, in: text, template)
        }
        text = replace(ipv6Short, in: text) { hasDigit($0) ? "[ip]" : $0 }
        text = scrubLongRuns(text)
        text = replaceGluedEmails(text)
        text = replace(ipv6Mapped, in: text) { $0.contains("::") ? "[ip]" : $0 }
        text = substitute(urlUserinfoLast, in: text, "$1")
        return substitute(urlQueryLast, in: text, "$1$2")
    }

    private static func substitute(_ pattern: NSRegularExpression, in text: String, _ template: String) -> String {
        return pattern.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
    }

    /// The glued-email pass: at the end of each "[email]", an address
    /// anchored exactly there becomes "[email]", again and again. It starts
    /// only at an "[email]", so it is linear.
    static func replaceGluedEmails(_ text: String) -> String {
        let ns = text as NSString
        let length = ns.length
        let placeholder = "[email]"
        var output = ""
        var copied = 0
        var changed = false
        var search = ns.range(of: placeholder)
        while search.location != NSNotFound {
            var end = search.location + search.length
            var glued = 0
            while end < length, let next = emailAt.firstMatch(
                in: text, options: [.anchored, .withTransparentBounds], range: NSRange(location: end, length: length - end)) {
                glued += 1
                end = next.range.location + next.range.length
            }
            if glued > 0 {
                output += ns.substring(with: NSRange(location: copied, length: search.location - copied))
                output += String(repeating: placeholder, count: glued + 1)
                copied = end
                changed = true
            }
            search = end >= length ? NSRange(location: NSNotFound, length: 0)
                : ns.range(of: placeholder, options: [], range: NSRange(location: end, length: length - end))
        }
        guard changed else { return text }
        return output + ns.substring(from: copied)
    }

    private static func isJwtUnit(_ unit: UInt16) -> Bool {
        return (unit >= 48 && unit <= 57) || (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122) || unit == 95 || unit == 45
    }

    /// Version 7's JWT rule, eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*
    /// after an ASCII word boundary, in linear time (contract version 8):
    /// when the first start in a [A-Za-z0-9_-] segment fails, every later
    /// start in it fails the same way, so the rest of the segment is skipped.
    /// Works on UTF-16 units and cuts only at ASCII positions.
    static func replaceJwts(_ text: String) -> String {
        let units = Array(text.utf16)
        let count = units.count
        func segmentEnd(_ start: Int) -> Int {
            var at = start
            while at < count && isJwtUnit(units[at]) { at += 1 }
            return at
        }
        var output: [UInt16] = []
        var copied = 0
        var at = 0
        var changed = false
        while at + 3 <= count {
            guard units[at] == 101, units[at + 1] == 121, units[at + 2] == 74 else { at += 1; continue }
            if at > 0 && isJwtUnit(units[at - 1]) && units[at - 1] != 45 { at += 1; continue }
            let first = segmentEnd(at + 3)
            var end = -1
            if first > at + 3 && first < count && units[first] == 46 {
                let second = segmentEnd(first + 1)
                if second > first + 1 && second < count && units[second] == 46 { end = segmentEnd(second + 1) }
            }
            if end < 0 { at = segmentEnd(at); continue }
            output.append(contentsOf: units[copied..<at])
            output.append(contentsOf: Array("[token]".utf16))
            copied = end
            at = end
            changed = true
        }
        guard changed else { return text }
        output.append(contentsOf: units[copied..<count])
        return String(decoding: output, as: UTF16.self)
    }

    /// Cut to four times max, scrub, then cut to max. The first cut keeps
    /// the scrub's cost bounded on a huge input.
    static func clean(_ value: String, _ max: Int) -> String {
        return RavensightTypedEvents.cut(scrub(RavensightTypedEvents.cut(value, max * 4)), max)
    }

    private static let templateRules: [(NSRegularExpression, String)] = [
        (regex(#"(?<![a-zA-Z0-9+.-])[a-zA-Z][a-zA-Z0-9+.-]*://\S+"#), "<url>"),
        (regex("([\"'`])[^\"'`]{0,200}\\1"), "<str>"),
        (regex("\\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\b", .caseInsensitive), "<uuid>"),
        (regex("\\b(?:0x)?[0-9a-f]{8,}\\b", .caseInsensitive), "<hex>"),
        (regex("\\d+"), "<n>"),
    ]

    /// The local dedupe template: URLs, quoted text, UUIDs, hex runs and
    /// numbers become placeholders.
    static func template(_ message: String) -> String {
        var text = message
        for (pattern, replacement) in templateRules {
            text = pattern.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
        }
        return text
    }

    /// The first stack line, templated so addresses and offsets do not
    /// split one error into many keys.
    static func firstFrame(_ stack: String?) -> String {
        guard let stack = stack else { return "" }
        for line in stack.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { return template(trimmed) }
        }
        return ""
    }

    /// The local dedupe key: type plus message template plus first frame.
    static func dedupeKey(type: String, message: String, stack: String?) -> String {
        return type + "\u{0}" + template(message) + "\u{0}" + firstFrame(stack)
    }
}

/// The per-session device caps. These bound spend; the server adds no cap.
struct RavensightErrorCaps {
    static let total = 30
    static let perKey = 3
    static let trails = 10
    static let perMinute = 6

    private(set) var count = 0
    private(set) var trailCount = 0
    private var perKeyCounts: [String: Int] = [:]
    private var tokens = Double(RavensightErrorCaps.perMinute)
    private var refilledAtMs: Int64

    init(nowMs: Int64) {
        refilledAtMs = nowMs
    }

    /// Refills the bucket; true while the session cap and the bucket have
    /// room. Checked before any scrub or dedupe key; consumes nothing.
    mutating func hasRoom(nowMs: Int64) -> Bool {
        let perMs = Double(RavensightErrorCaps.perMinute) / 60_000
        tokens = min(Double(RavensightErrorCaps.perMinute), tokens + Double(max(0, nowMs - refilledAtMs)) * perMs)
        refilledAtMs = nowMs
        return count < RavensightErrorCaps.total && tokens >= 1
    }

    /// True when one more capture with this key may be sent now; consumes
    /// its share of every cap. False drops it silently.
    mutating func admit(key: String, nowMs: Int64) -> Bool {
        guard hasRoom(nowMs: nowMs),
              perKeyCounts[key, default: 0] < RavensightErrorCaps.perKey else { return false }
        count += 1
        tokens -= 1
        perKeyCounts[key, default: 0] += 1
        return true
    }

    /// True when this capture may carry the trail (at most 10 a session).
    mutating func takeTrail() -> Bool {
        guard trailCount < RavensightErrorCaps.trails else { return false }
        trailCount += 1
        return true
    }
}

/// The in-memory ring of the last 20 lines, never persisted, sent only
/// with an error.
struct RavensightTrail {
    private(set) var lines: [String] = []

    mutating func add(level: String, text: String, elapsedMs: Int64) {
        let flat = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let line = "+\(max(0, elapsedMs)) \(level) \(flat)"
        lines.append(RavensightErrorText.clean(line, RavensightErrorText.maxTrailLine))
        if lines.count > RavensightErrorText.trailLines { lines.removeFirst() }
    }

    mutating func clear() {
        lines.removeAll()
    }

    /// Oldest first, joined by newlines, oldest lines dropped to fit 1,500.
    var text: String {
        var kept = lines
        var joined = kept.joined(separator: "\n")
        while joined.count > RavensightErrorText.maxTrail && kept.count > 1 {
            kept.removeFirst()
            joined = kept.joined(separator: "\n")
        }
        return RavensightTypedEvents.cut(joined, RavensightErrorText.maxTrail)
    }
}

extension RavensightErrorText {
    /// The event data for a capture: scrubbed, cut, top level only, never
    /// rs_fp. Returns the data and the dedupe key.
    static func eventData(_ capture: RavensightCapture, trail: String?) -> (data: [String: Any], key: String) {
        var message = clean(capture.message, maxMessage)
        if message.isEmpty { message = "(no message)" }
        let stack = capture.stack.map { clean($0, maxStack) } ?? ""
        let type = capture.type.map { clean($0, maxType) } ?? ""
        var data: [String: Any] = [
            "rs_kind": "error",
            "rs_severity": capture.severity,
            "rs_message": message,
            "rs_source": capture.source,
        ]
        if !type.isEmpty { data["rs_error_type"] = type }
        if !stack.isEmpty { data["rs_stack"] = stack }
        if let trail = trail, !trail.isEmpty { data["rs_trail"] = trail }
        return (data, dedupeKey(type: type, message: message, stack: stack.isEmpty ? nil : stack))
    }
}

// MARK: Crash file

/// The file an Objective-C exception is written to as the app dies, read
/// and deleted on the next launch. At most 5 reports, already scrubbed;
/// one older than 30 days is deleted unsent.
enum RavensightCrashFile {
    static let maxReports = 5
    static let maxAgeSec: Int64 = 30 * 24 * 60 * 60

    static func defaultURL(ingestKey: String, directory: URL? = nil) -> URL? {
        guard let queue = RavensightQueueStore.defaultFileURL(ingestKey: ingestKey, directory: directory) else { return nil }
        return queue.deletingLastPathComponent()
            .appendingPathComponent("crash-\(RavensightQueueStore.shortHash(ingestKey)).json")
    }

    /// Appends one report. Called from the dying thread: no locks taken
    /// beyond the file system's, every failure ignored.
    static func append(_ capture: RavensightCapture, to url: URL) {
        var reports = load(url)
        guard reports.count < maxReports else { return }
        reports.append(capture)
        let encoded: [[String: Any]] = reports.map { report in
            var object: [String: Any] = [
                "source": report.source, "severity": report.severity, "message": report.message,
            ]
            if let stack = report.stack { object["stack"] = stack }
            if let type = report.type { object["type"] = type }
            if let at = report.atSec { object["atSec"] = at }
            return object
        }
        guard let data = try? JSONSerialization.data(withJSONObject: encoded) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? data.write(to: url, options: [.atomic])) != nil else { return }
        // A pending crash record has no business in a device backup.
        var file = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    static func load(_ url: URL, nowSec: Int64 = Int64(Date().timeIntervalSince1970)) -> [RavensightCapture] {
        guard let data = try? Data(contentsOf: url),
              let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return array.prefix(maxReports).compactMap { object in
            guard let message = object["message"] as? String else { return nil }
            if let at = RavensightCore.numberValue(object["atSec"]), Int64(at) < nowSec - maxAgeSec { return nil }
            return RavensightCapture(
                source: object["source"] as? String ?? "crash",
                severity: object["severity"] as? String ?? "critical",
                message: message,
                stack: object["stack"] as? String,
                type: object["type"] as? String,
                atSec: RavensightCore.numberValue(object["atSec"]).map { Int64($0) }
            )
        }
    }

    static func delete(_ url: URL?) {
        guard let url = url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: Objective-C exceptions

#if canImport(ObjectiveC)
/// The process-wide uncaught exception hook. Installed once, chained to the
/// handler that was there before (always called after ours), and made inert
/// rather than removed when another handler was installed after it.
enum RavensightExceptionHook {
    typealias ExceptionHandler = @convention(c) (NSException) -> Void
    private static let lock = NSLock()
    #if compiler(>=5.10)
    nonisolated(unsafe) private static var installed = false
    nonisolated(unsafe) private static var previous: ExceptionHandler?
    nonisolated(unsafe) private static var target: URL?
    #else
    private static var installed = false
    private static var previous: ExceptionHandler?
    private static var target: URL?
    #endif

    fileprivate static func chained() -> ExceptionHandler? {
        lock.lock()
        defer { lock.unlock() }
        return previous
    }

    /// Points the hook at a crash file, installing it the first time.
    static func activate(fileURL: URL) {
        lock.lock()
        defer { lock.unlock() }
        target = fileURL
        guard !installed else { return }
        previous = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler(ravensightUncaughtException)
        installed = true
    }

    /// Makes the hook inert for this file. If ours is still the installed
    /// handler, the previous one is put back.
    static func deactivate(fileURL: URL?) {
        lock.lock()
        defer { lock.unlock() }
        guard fileURL == nil || target == fileURL else { return }
        target = nil
        let ours: ExceptionHandler = ravensightUncaughtException
        guard installed, let current = NSGetUncaughtExceptionHandler(),
              unsafeBitCast(current, to: UnsafeRawPointer.self) == unsafeBitCast(ours, to: UnsafeRawPointer.self)
        else { return }
        NSSetUncaughtExceptionHandler(previous)
        previous = nil
        installed = false
    }

    /// Forgets the hook's state. Tests only, with the process handler
    /// restored by the test itself.
    static func resetForTesting() {
        lock.lock()
        installed = false
        previous = nil
        target = nil
        lock.unlock()
    }

    static var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return target != nil
    }

    /// The capture for an exception: scrubbed here, before it touches disk.
    static func capture(for exception: NSException, atSec: Int64) -> RavensightCapture {
        let name = exception.name.rawValue
        let reason = exception.reason ?? ""
        let stack = exception.callStackSymbols.joined(separator: "\n")
        return RavensightCapture(
            source: "crash",
            severity: "critical",
            message: RavensightErrorText.clean(reason.isEmpty ? name : reason, RavensightErrorText.maxMessage),
            stack: stack.isEmpty ? nil : RavensightErrorText.clean(stack, RavensightErrorText.maxStack),
            type: RavensightErrorText.clean(name, RavensightErrorText.maxType),
            atSec: atSec
        )
    }

    fileprivate static func record(_ exception: NSException) {
        lock.lock()
        let url = target
        lock.unlock()
        guard let url = url else { return }
        RavensightCrashFile.append(
            capture(for: exception, atSec: Int64(Date().timeIntervalSince1970)), to: url)
    }
}

/// The handler itself: saves the exception, then always calls the handler
/// that was installed before, so the game's behaviour does not change.
private func ravensightUncaughtException(_ exception: NSException) {
    RavensightExceptionHook.record(exception)
    RavensightExceptionHook.chained()?(exception)
}
#endif

// MARK: Crash diagnostics (MetricKit, or a test)

/// The parts of a crash diagnostic the SDK reads, free of MetricKit types.
struct RavensightCrashDiagnostic: Equatable {
    var signal: Int?
    var exceptionType: Int?
    var exceptionCode: Int?
    var terminationReason: String?
    /// iOS 17 and newer: the Objective-C exception behind the crash.
    var objcExceptionName: String?
    var objcMessage: String?
    /// The crashed thread's frames, "binary +offset", at most 12.
    var frames: [String] = []
    /// The payload's window, unix seconds.
    var beginSec: Int64
    var endSec: Int64

    static let maxFrames = 12

    static func signalName(_ signal: Int) -> String {
        switch signal {
        case 4: return "SIGILL"
        case 5: return "SIGTRAP"
        case 6: return "SIGABRT"
        case 8: return "SIGFPE"
        case 9: return "SIGKILL"
        case 10: return "SIGBUS"
        case 11: return "SIGSEGV"
        case 13: return "SIGPIPE"
        default: return "SIG\(signal)"
        }
    }

    static func machExceptionName(_ type: Int) -> String {
        switch type {
        case 1: return "EXC_BAD_ACCESS"
        case 2: return "EXC_BAD_INSTRUCTION"
        case 3: return "EXC_ARITHMETIC"
        case 6: return "EXC_BREAKPOINT"
        case 10: return "EXC_CRASH"
        case 11: return "EXC_RESOURCE"
        case 12: return "EXC_GUARD"
        default: return "EXC_\(type)"
        }
    }

    /// Identifies one diagnostic across deliveries, so it is sent once.
    var identity: String {
        return "\(beginSec)|\(endSec)|\(signal ?? -1)|\(exceptionType ?? -1)|\(exceptionCode ?? -1)|\(frames.first ?? "")"
    }

    /// A short description: no full call stack tree, only the crashed
    /// thread's top frames.
    var capture: RavensightCapture {
        let type: String
        var parts: [String] = []
        if let name = objcExceptionName, !name.isEmpty {
            type = name
            parts.append(objcMessage ?? name)
        } else if let signal = signal {
            type = RavensightCrashDiagnostic.signalName(signal)
            parts.append("Crashed with " + type)
            if let exception = exceptionType {
                parts.append("(" + RavensightCrashDiagnostic.machExceptionName(exception) + ")")
            }
        } else if let exception = exceptionType {
            type = RavensightCrashDiagnostic.machExceptionName(exception)
            parts.append("Crashed with " + type)
        } else {
            type = "Crash"
            parts.append("Crashed")
        }
        if let reason = terminationReason, !reason.isEmpty { parts.append(reason) }
        let frames = Array(self.frames.prefix(RavensightCrashDiagnostic.maxFrames))
        return RavensightCapture(
            source: "crash",
            severity: "critical",
            message: parts.joined(separator: " "),
            stack: frames.isEmpty ? nil : frames.joined(separator: "\n"),
            type: type,
            atSec: endSec
        )
    }

    /// The crashed thread's frames from a call stack tree's JSON, walked
    /// from the first root frame down its first sub frames.
    static func frames(fromCallStackTree data: Data) -> [String] {
        guard let tree = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let stacks = tree["callStacks"] as? [[String: Any]], !stacks.isEmpty else { return [] }
        let stack = stacks.first(where: { ($0["threadAttributed"] as? Bool) == true }) ?? stacks[0]
        var frame = (stack["callStackRootFrames"] as? [[String: Any]])?.first
        var out: [String] = []
        while let current = frame, out.count < maxFrames {
            let binary = current["binaryName"] as? String ?? "?"
            let offset = RavensightCore.numberValue(current["offsetIntoBinaryTextSegment"]).map { Int64($0) }
            out.append(offset.map { "\(binary) +\($0)" } ?? binary)
            frame = (current["subFrames"] as? [[String: Any]])?.first
        }
        return out
    }
}
