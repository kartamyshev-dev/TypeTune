import Foundation

/// T5.1: hides secrets before text enters typing history (decision 52). The history lives on disk for months, so the
/// rules prefer hiding too much: a hidden word costs the history little, a kept card number stays. A password typed
/// with no label and no secret's shape ("Kot2024!", "qwerty123") still passes.
///
/// Rules, line by line:
/// - a private key block anywhere refuses the whole text;
/// - known token formats: GitHub, Slack, AWS key ids, GitLab, Google API keys, `sk-` API keys, JWTs;
/// - the value after a label and `:` or `=` (`password: …`, `пароль от вайфая: …`, `DB_PASSWORD=…`): the next word,
///   or a quoted value whole;
/// - 4 to 8 digits near «код», «смс», «code», «PIN», «OTP» and the like, before or after the word;
/// - 9 and more digits in a row, single spaces, dots, dashes and brackets between them: cards, phones with an area
///   code, SSN, passports, accounts. A date alone (8 digits), a time, a year and a sum under 100 million stay; a date
///   followed by a time is hidden;
/// - Latin tokens mixing letters and digits: 16 characters and longer, or letters and digits interleaved three times
///   and more (`P4ssw0rd`), or with a sign such as `@`, `&`, `#` inside (`Tr0ub4dor&3`); and Latin tokens of 32
///   characters and longer with capitals inside (base64 without digits). A token joined to a Cyrillic word
///   (`3D-печать`, `100-процентный`) is a word.
public enum SecretScrubber {
    /// No letters or digits: it never counts as a word or toward the minimum length of an entry.
    public static let mask = "•••"

    /// The text with each secret replaced by `mask`. A line with more than half of its non-space characters hidden,
    /// or with three secrets and more (a form or a config, not a phrase), is left out. nil when nothing is left of a
    /// text that had something in it, or when it holds a private key.
    public static func scrub(_ text: String) -> String? {
        if Rules.privateKey.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil {
            return nil
        }
        var kept: [String] = []
        var keptSomething = false
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            guard let clean = scrubLine(String(line)) else { continue }
            keptSomething = keptSomething || clean.contains { !$0.isWhitespace }
            kept.append(clean)
        }
        if !keptSomething, text.contains(where: { !$0.isWhitespace }) { return nil }
        return kept.joined(separator: "\n")
    }

    private static func scrubLine(_ line: String) -> String? {
        let ns = line as NSString
        let whole = NSRange(location: 0, length: ns.length)
        var found: [NSRange] = []
        for rule in [Rules.token, Rules.digits] {
            found += rule.matches(in: line, range: whole).map(\.range)
        }
        found += Rules.label.matches(in: line, range: whole).compactMap { value(at: NSMaxRange($0.range), in: ns) }
        for rule in [Rules.codeAfterWord, Rules.codeBeforeWord] {
            found += rule.matches(in: line, range: whole).map { $0.range(at: 1) }
        }
        found += Rules.run.matches(in: line, range: whole).map(\.range).filter { isSecretRun($0, in: ns) }

        let spans = merged(found)
        guard !spans.isEmpty else { return line }
        guard spans.count < 3 else { return nil }
        let hidden = spans.reduce(0) { $0 + visibleCount(ns.substring(with: $1)) }
        guard hidden * 2 <= visibleCount(line) else { return nil }

        var result = ""
        var cursor = 0
        for span in spans {
            result += ns.substring(with: NSRange(location: cursor, length: span.location - cursor)) + mask
            cursor = NSMaxRange(span)
        }
        return result + ns.substring(from: cursor)
    }

    private enum Rules {
        static let privateKey = rule(#"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----"#)

        /// Token formats as their vendors describe them, with the shortest length taken as a minimum:
        /// GitHub `ghp_`, `gho_`, `ghu_`, `ghs_`, `ghr_` and 36 characters, `github_pat_` fine-grained tokens (82);
        /// Slack `xoxb-`, `xoxp-`… with a group of digits; AWS access key ids, `AKIA` or `ASIA` and 16 capitals or
        /// digits; GitLab `glpat-` and 20; Google API keys `AIza` and 35; OpenAI and Anthropic `sk-` keys, 48 and more
        /// (32 taken); JWTs, three base64url parts, the first starting with `eyJ` (`{"`).
        private static let formats = [
            #"gh[oprsu]_[A-Za-z0-9]{36,}"#, #"github_pat_[A-Za-z0-9_]{60,}"#, #"xox[abeoprs]-\d{6,}-[A-Za-z0-9-]{6,}"#,
            #"A(?:KIA|SIA)[A-Z0-9]{16}(?![A-Za-z0-9])"#, #"glpat-[A-Za-z0-9_-]{20,}"#, #"AIza[A-Za-z0-9_-]{35}"#,
            #"sk-[A-Za-z0-9_-]{32,}"#, #"eyJ[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{6,}"#
        ]
        static let token = rule(#"(?<![A-Za-z0-9_-])(?:"# + formats.joined(separator: "|") + ")")

        static let digits = rule(#"(?<![\p{L}\p{N}])\+?\(?(?:\d[ .()\-]{0,2}){8,}\d(?!\p{N})"#)

        /// Words that mark the value after them as a secret when `:` or `=` follows.
        private static let labels = [
            "password", "passwd", "passphrase", "passcode", "pass", "pwd", "secret", "token", "api key", "api_key",
            "api-key", "apikey", "access key", "access_key", "private key", "private_key", "client secret",
            "client_secret", "pin", "пароль", "пароля", "паролю", "паролем", "пароле", "пин-код", "пинкод", "секрет",
            "токен", "ключ"
        ]
        /// Ends where the value starts. A prefix such as `DB_` or `GITHUB_` may stand before the label, up to three words
        /// between the label and the sign («пароль от вайфая:»), all on one line.
        static let label = rule(#"(?<![\p{L}\p{N}])(?:[\p{L}\p{N}]+[_-])?(?:"#
            + labels.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
            + #")(?:[ \t]+[\p{L}\p{N}-]+){0,3}?[ \t]*[:=][ \t]*"#, .caseInsensitive)

        private static let codeWord = #"(?:(?:смс-|sms-|пин-)?код(?:а|у|е|ы|ом|ов)?|codes?|otp|2fa|mfa|pin|пин|смс|sms)"#
        private static let code = #"(\d{4,8}|\d{3}[ -]\d{3})(?!\p{N})"#
        /// Group 1 is the code.
        static let codeAfterWord = rule(#"(?<![\p{L}\p{N}])"# + codeWord + #"(?![\p{L}\p{N}])[^\p{N}\n]{0,30}?"# + code,
                                        .caseInsensitive)
        static let codeBeforeWord = rule(#"(?<![\p{L}\p{N}])"# + code + #"[^\p{N}\n]{0,25}?(?<![\p{L}\p{N}])"# + codeWord
                                         + #"(?![\p{L}\p{N}])"#, .caseInsensitive)

        /// A run of Latin letters, digits and signs; `=` only as base64 padding, so `KEY=value` gives two runs.
        static let run = rule(#"[A-Za-z0-9_+/.:@#$%&*!?~^-]+={0,2}"#)

        private static func rule(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
            // The patterns are constants; every one is exercised by checkSecretScrubber().
            try! NSRegularExpression(pattern: pattern, options: options)
        }
    }

    /// The value after a label: a quoted value up to its closing quote on the line, else the next run of non-space.
    private static func value(at start: Int, in ns: NSString) -> NSRange? {
        guard start < ns.length else { return nil }
        let closing: [unichar: unichar] = [0x22: 0x22, 0x27: 0x27, 0xAB: 0xBB]  // "…", '…', «…»
        var end = start
        if let close = closing[ns.character(at: start)] {
            end += 1
            while end < ns.length, ns.character(at: end) != close { end += 1 }
            return NSRange(location: start, length: min(end + 1, ns.length) - start)
        }
        while end < ns.length, !isSpace(ns.character(at: end)) { end += 1 }
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    private static func isSecretRun(_ range: NSRange, in ns: NSString) -> Bool {
        // Part of a word in another script ("3D-печать", "100-процентный").
        if range.location > 0, isLetterOrDigit(ns.character(at: range.location - 1)) { return false }
        if NSMaxRange(range) < ns.length, isLetterOrDigit(ns.character(at: NSMaxRange(range))) { return false }
        var token = Substring(ns.substring(with: range))
        while let last = token.last, ".:!?".contains(last) { token.removeLast() }

        let scalars = token.unicodeScalars
        let letters = scalars.filter { ("a"..."z").contains($0) || ("A"..."Z").contains($0) }.count
        let digits = scalars.filter { ("0"..."9").contains($0) }.count
        if letters > 0, digits > 0 {
            if token.count >= 16 { return true }
            if token.count >= 6, alternations(token) >= 3 { return true }
            return token.count >= 8 && token.contains { "@#$%&*!?~^".contains($0) }
        }
        let base64 = scalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || "+/=_-".unicodeScalars.contains($0) }
        let innerCapitals = scalars.dropFirst().filter { ("A"..."Z").contains($0) }.count
        return token.count >= 32 && base64 && innerCapitals >= 2
    }

    /// Changes between a letter and a digit, signs skipped: `P4ssw0rd` has 4, `iPhone15` 1.
    private static func alternations(_ token: Substring) -> Int {
        var count = 0
        var previous: Bool?
        for scalar in token.unicodeScalars {
            let isDigit = ("0"..."9").contains(scalar)
            guard isDigit || ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) else { continue }
            if let previous, previous != isDigit { count += 1 }
            previous = isDigit
        }
        return count
    }

    private static func isLetterOrDigit(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    private static func isSpace(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    /// Non-space scalars: the measure of how much of a line is hidden.
    private static func visibleCount<S: StringProtocol>(_ text: S) -> Int {
        text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
    }

    /// Sorted, with overlapping and touching ranges joined, so one secret found by two rules gets one mask.
    private static func merged(_ ranges: [NSRange]) -> [NSRange] {
        var result: [NSRange] = []
        for range in ranges.filter({ $0.location != NSNotFound && $0.length > 0 }).sorted(by: { $0.location < $1.location }) {
            if let last = result.last, range.location <= NSMaxRange(last) {
                result[result.count - 1] = NSUnionRange(last, range)
            } else {
                result.append(range)
            }
        }
        return result
    }
}
