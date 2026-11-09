import Foundation

/// A compiled regular expression with the Kotlin Regex calls the ported code uses, so patterns and
/// logic carry over from Android unchanged. ICU's syntax matches Java's for everything used here.
/// Thread-safe: NSRegularExpression is immutable once built.
struct Rx: @unchecked Sendable {
    private let regex: NSRegularExpression
    private let whole: NSRegularExpression

    init(_ pattern: String, ignoreCase: Bool = false) {
        let options: NSRegularExpression.Options = ignoreCase ? [.caseInsensitive] : []
        do {
            regex = try NSRegularExpression(pattern: pattern, options: options)
            whole = try NSRegularExpression(pattern: "\\A(?:" + pattern + ")\\z", options: options)
        } catch {
            preconditionFailure("bad pattern \(pattern): \(error)")
        }
    }

    /// A match: its text, its range, and its groups ("" for a group that didn't take part, as in Kotlin).
    struct Match {
        let value: String
        let range: Range<String.Index>
        /// UTF-16 offsets, as Kotlin's indices.
        let utf16Range: Range<Int>
        let groupValues: [String]
    }

    private func match(_ result: NSTextCheckingResult, in text: String) -> Match {
        let range = Range(result.range, in: text)!
        let groups = (0..<result.numberOfRanges).map { index -> String in
            let groupRange = result.range(at: index)
            guard groupRange.location != NSNotFound, let swiftRange = Range(groupRange, in: text) else { return "" }
            return String(text[swiftRange])
        }
        return Match(
            value: String(text[range]), range: range,
            utf16Range: result.range.location..<(result.range.location + result.range.length),
            groupValues: groups
        )
    }

    private func fullRange(_ text: String) -> NSRange { NSRange(text.startIndex..., in: text) }

    /// The whole text matches (Kotlin's `matches`).
    func matches(_ text: String) -> Bool {
        whole.firstMatch(in: text, range: fullRange(text)) != nil
    }

    /// The first match anywhere (Kotlin's `find`).
    func find(_ text: String) -> Match? {
        regex.firstMatch(in: text, range: fullRange(text)).map { match($0, in: text) }
    }

    func findAll(_ text: String) -> [Match] {
        regex.matches(in: text, range: fullRange(text)).map { match($0, in: text) }
    }

    func containsMatch(in text: String) -> Bool {
        regex.firstMatch(in: text, range: fullRange(text)) != nil
    }

    /// Replaces every match with [replacement], taken literally.
    func replace(_ text: String, with replacement: String) -> String {
        regex.stringByReplacingMatches(
            in: text, range: fullRange(text), withTemplate: NSRegularExpression.escapedTemplate(for: replacement)
        )
    }

    /// Splits around matches, keeping empty pieces, as Kotlin's `split(Regex)`.
    func split(_ text: String) -> [String] {
        var pieces: [String] = []
        var start = text.startIndex
        for result in regex.matches(in: text, range: fullRange(text)) {
            let range = Range(result.range, in: text)!
            pieces.append(String(text[start..<range.lowerBound]))
            start = range.upperBound
        }
        pieces.append(String(text[start...]))
        return pieces
    }
}

extension Array {
    /// The element at [index], or nil (Kotlin's `getOrNull`).
    func at(_ index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }

    /// Sorted, keeping equal elements in their original order, as Kotlin's sortedWith.
    func stableSorted(by areInIncreasingOrder: (Element, Element) -> Bool) -> [Element] {
        enumerated()
            .sorted { lhs, rhs in
                if areInIncreasingOrder(lhs.element, rhs.element) { return true }
                if areInIncreasingOrder(rhs.element, lhs.element) { return false }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}

extension Array where Element == String {
    /// The word at [index], or "" past either end, as the parsers' `at`.
    func word(_ index: Int) -> String {
        indices.contains(index) ? self[index] : ""
    }

    /// Up to [count] words from [start], joined with spaces (`drop(start).take(count).joinToString(" ")`).
    func phrase(from start: Int, count: Int) -> String {
        guard start < self.count, count > 0 else { return "" }
        let from = Swift.max(0, start)
        return self[from..<Swift.min(self.count, from + count)].joined(separator: " ")
    }
}
