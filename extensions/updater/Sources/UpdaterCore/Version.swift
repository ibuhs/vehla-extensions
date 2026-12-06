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

    private static func parts(_ text: String) -> (numbers: [Int], pre: String) {
        let s = clean(text)
        let dash = s.firstIndex(of: "-")
        let core = dash.map { String(s[..<$0]) } ?? s
        let numbers = core.split(whereSeparator: { $0 == "." || $0 == "_" }).map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        return (numbers, dash.map { String(s[s.index(after: $0)...]) } ?? "")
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
        return x.pre.compare(y.pre, options: .numeric)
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
