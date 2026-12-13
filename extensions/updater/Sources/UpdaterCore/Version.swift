import Foundation

/// Version strings in the wild: "1.2", "v1.2.3", "2024.10", "6.0.0-beta.2", "1.2.3 (456)", "1.2.3,456".
public enum Version {
    /// The comparable part: no leading "v", no build suffix.
    public static func clean(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = s.first, first == "v" || first == "V", s.dropFirst().first?.isNumber == true { s.removeFirst() }
        for separator in [",", " (", " ", "+"] {
            if let range = s.range(of: separator) { s = String(s[..<range.lowerBound]) }
        }
        return s
    }

    /// The numbers, and the pre-release tag if there is one. "6.0.0-beta.2", "1.9.5b2" and "2.1rc1" all have one:
    /// letters straight after a number start it, as in Sparkle, so "1.9.5b2" comes before "1.9.5".
    private static func parts(_ text: String) -> (numbers: [Int], pre: String) {
        let s = clean(text)
        let dash = s.firstIndex(of: "-")
        let core = dash.map { String(s[..<$0]) } ?? s
        var numbers: [Int] = []
        var pre = dash.map { String(s[s.index(after: $0)...]) } ?? ""
        let pieces = core.split(whereSeparator: { $0 == "." || $0 == "_" }).map(String.init)
        for (i, piece) in pieces.enumerated() {
            let digits = piece.prefix(while: \.isNumber)
            numbers.append(Int(digits.prefix(18)) ?? 0)
            let rest = piece.dropFirst(digits.count)
            if !digits.isEmpty, rest.first?.isLetter == true {
                // "5b2" or "5b2.1": the tag runs to the end, and a dash tag after it is part of it.
                let tail = ([String(rest)] + pieces[(i + 1)...]).joined(separator: ".")
                pre = pre.isEmpty ? tail : tail + "-" + pre
                break
            }
        }
        return (numbers, pre)
    }

    /// How far along a pre-release is: alpha, then beta, then preview, then release candidate.
    private static func stage(_ tag: String) -> (rank: Int, rest: String) {
        let lower = tag.lowercased()
        let word = String(lower.prefix(while: \.isLetter))
        let rest = String(lower.dropFirst(word.count)).trimmingCharacters(in: CharacterSet(charactersIn: ".-_"))
        switch word {
        case "dev", "a", "alpha", "nightly": return (0, rest)
        case "b", "beta": return (1, rest)
        case "p", "pre", "preview": return (2, rest)
        case "c", "rc": return (3, rest)
        default: return (1, lower)
        }
    }

    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.numbers.count, y.numbers.count) {
            let l = i < x.numbers.count ? x.numbers[i] : 0, r = i < y.numbers.count ? y.numbers[i] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        if x.pre == y.pre { return .orderedSame }
        // A finished release comes after its own betas.
        if x.pre.isEmpty { return .orderedDescending }
        if y.pre.isEmpty { return .orderedAscending }
        let l = stage(x.pre), r = stage(y.pre)
        if l.rank != r.rank { return l.rank < r.rank ? .orderedAscending : .orderedDescending }
        return l.rest.compare(r.rest, options: .numeric)
    }

    /// Whether this is a test release: "1.9.5b1", "2.0.0-beta.2", "3.1rc1", "4.0-alpha". A plain revision such as
    /// "1.2.3-1" is not.
    public static func isPrerelease(_ text: String) -> Bool {
        let pre = parts(text).pre
        guard !pre.isEmpty else { return false }
        let word = String(pre.lowercased().prefix(while: \.isLetter))
        return ["a", "b", "c", "dev", "alpha", "beta", "nightly", "p", "pre", "preview", "rc"].contains(word)
    }

    public static func isNewer(_ latest: String, than installed: String) -> Bool {
        guard !clean(latest).isEmpty, !clean(installed).isEmpty,
              clean(latest).first?.isNumber == true, clean(installed).first?.isNumber == true else { return false }
        return compare(latest, installed) == .orderedDescending
    }

    /// Whether two versions look like the same numbering scheme. "2025.3" against "5.1" is a date against a
    /// release number: comparing them says nothing, so nothing should be replaced on the strength of it.
    public static func sameScheme(_ a: String, _ b: String) -> Bool {
        let x = parts(a).numbers.first ?? 0, y = parts(b).numbers.first ?? 0
        return (x >= 1000) == (y >= 1000)
    }

    /// For apps, whose published version may be either their marketing version or their build number.
    public static func isNewer(_ latest: String, thanVersion version: String, build: String) -> Bool {
        guard isNewer(latest, than: version) else { return false }
        let l = clean(latest)
        if l == clean(build) { return false }
        // "1.4.2.380" published for an app showing 1.4.2 with build 380 is the same release.
        if l == "\(clean(version)).\(clean(build))" { return false }
        return true
    }
}
