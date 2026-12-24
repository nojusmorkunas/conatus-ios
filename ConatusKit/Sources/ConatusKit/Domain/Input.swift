import Foundation

// What can be typed, as Android's ui/components/Common.kt.

/// What the server accepts, counted after trimming.
public enum MaxLength {
    public static let title = 500
    public static let description = 2000
    public static let comment = 2000
    public static let name = 120
    public static let filter = 500
}

/// Why [text] is too long to save, or nil when it fits. The server counts JavaScript string length, so this counts UTF-16 units.
public func tooLong(_ text: String, limit: Int) -> String? {
    let over = text.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count - limit
    if over <= 0 { return nil }
    return over == 1 ? "1 character too long. The limit is \(limit)." : "\(over) characters too long. The limit is \(limit)."
}

private let webAddress = Rx(#"https?://[^\s<>"]+"#, ignoreCase: true)
private let endingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "'"]

/// Where the web addresses are in [text], leaving out punctuation that ends the sentence around them.
public func linkRanges(_ text: String) -> [Range<String.Index>] {
    webAddress.findAll(text).map { match in
        var end = match.range.upperBound
        while end > match.range.lowerBound, endingPunctuation.contains(text[text.index(before: end)]) {
            end = text.index(before: end)
        }
        return match.range.lowerBound..<end
    }
}
