import Foundation

// A port of Android's domain/Ordering.kt: the fractional-indexing package the server orders
// projects, sections and tasks with (default alphabet only), so the phone can place things
// offline exactly where the server would. Keys sort as plain strings: "a0" < "a0V" < "a1" < "b00".

public enum OrderingError: Error, Equatable {
    case invalidKey(String)
    case exhausted
}

private let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
private let integerDigits = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
private let smallest = "A00000000000000000000000000"

private func digit(_ c: Character) -> Int { digits.firstIndex(of: c) ?? -1 }

/// Kotlin's `String.drop`/`take`, on characters (keys are ASCII).
private extension String {
    func dropping(_ n: Int) -> String { String(dropFirst(n)) }
    func taking(_ n: Int) -> String { String(prefix(n)) }
    func char(_ i: Int) -> Character? { i < count ? self[index(startIndex, offsetBy: i)] : nil }
}

private func midpoint(_ a: String, _ b: String?) throws -> String {
    if let b, a >= b { throw OrderingError.invalidKey("\(a) >= \(b)") }
    if a.hasSuffix("0") || (b?.hasSuffix("0") ?? false) { throw OrderingError.invalidKey("trailing zero") }
    if let b {
        // Drop the common prefix, padding a with zeros as we go.
        var n = 0
        while (a.char(n) ?? "0") == b.char(n) { n += 1 }
        if n > 0 { return b.taking(n) + (try midpoint(a.dropping(n), b.dropping(n))) }
    }
    let digitA = a.isEmpty ? 0 : digit(a.first!)
    let digitB = b.map { digit($0.first!) } ?? digits.count
    if digitB - digitA > 1 {
        // JavaScript's Math.round: halves round up.
        return String(digits[Int((0.5 * Double(digitA + digitB) + 0.5).rounded(.down))])
    }
    if let b, b.count > 1 { return b.taking(1) }
    return String(digits[digitA]) + (try midpoint(a.dropping(1), nil))
}

private func integerLength(_ head: Character) throws -> Int {
    guard let i = integerDigits.firstIndex(of: head) else { throw OrderingError.invalidKey("invalid order key head: \(head)") }
    let half = integerDigits.count / 2
    return i < half ? half - i + 1 : i - half + 2
}

private func integerPart(_ key: String) throws -> String {
    guard let head = key.first else { throw OrderingError.invalidKey("empty order key") }
    let length = try integerLength(head)
    if length > key.count { throw OrderingError.invalidKey("invalid order key: \(key)") }
    return key.taking(length)
}

private func validate(_ key: String) throws {
    if key == smallest { throw OrderingError.invalidKey("invalid order key: \(key)") }
    let integer = try integerPart(key)
    if key.dropping(integer.count).hasSuffix("0") { throw OrderingError.invalidKey("invalid order key: \(key)") }
}

private func incrementInteger(_ x: String) throws -> String? {
    let chars = Array(x)
    if chars.count != (try integerLength(chars[0])) { throw OrderingError.invalidKey("invalid integer part of order key: \(x)") }
    var trailing = ""
    for i in stride(from: chars.count - 1, through: 1, by: -1) {
        let d = digit(chars[i]) + 1
        if d == digits.count {
            trailing = "0" + trailing
        } else {
            return String(chars[0]) + String(chars[1..<i]) + String(digits[d]) + trailing
        }
    }
    let headIndex = integerDigits.firstIndex(of: chars[0])!
    if headIndex == integerDigits.count - 1 { return nil }
    let h = integerDigits[headIndex + 1]
    let delta = try integerLength(h) - integerLength(chars[0])
    return String(h) + (delta > 0 ? trailing + "0" : delta < 0 ? trailing.dropping(1) : trailing)
}

private func decrementInteger(_ x: String) throws -> String? {
    let chars = Array(x)
    if chars.count != (try integerLength(chars[0])) { throw OrderingError.invalidKey("invalid integer part of order key: \(x)") }
    var trailing = ""
    for i in stride(from: chars.count - 1, through: 1, by: -1) {
        let d = digit(chars[i]) - 1
        if d == -1 {
            trailing = "z" + trailing
        } else {
            return String(chars[0]) + String(chars[1..<i]) + String(digits[d]) + trailing
        }
    }
    let headIndex = integerDigits.firstIndex(of: chars[0])!
    if headIndex == 0 { return nil }
    let h = integerDigits[headIndex - 1]
    let delta = try integerLength(h) - integerLength(chars[0])
    return String(h) + (delta > 0 ? trailing + "z" : delta < 0 ? trailing.dropping(1) : trailing)
}

/// A key that sorts between [lower] and [upper]; nil means the start or the end.
public func generateKeyBetween(_ lower: String?, _ upper: String?) throws -> String {
    if let lower { try validate(lower) }
    if let upper { try validate(upper) }
    var a = lower
    var b = upper
    if let x = a, let y = b, x > y { (a, b) = (y, x) }
    guard let a else {
        guard let b else { return "a0" }
        let ib = try integerPart(b)
        let fb = b.dropping(ib.count)
        if ib == smallest { return ib + (try midpoint("", fb)) }
        if ib < b { return ib }
        guard let decremented = try decrementInteger(ib) else { throw OrderingError.exhausted }
        return decremented
    }
    let ia = try integerPart(a)
    let fa = a.dropping(ia.count)
    guard let b else {
        if let incremented = try incrementInteger(ia) { return incremented }
        return ia + (try midpoint(fa, nil))
    }
    let ib = try integerPart(b)
    if ia == ib { return ia + (try midpoint(fa, b.dropping(ib.count))) }
    guard let i = try incrementInteger(ia) else { throw OrderingError.exhausted }
    return i < b ? i : ia + (try midpoint(fa, nil))
}

private func isKey(_ key: String?) -> Bool {
    guard let key else { return false }
    return (try? validate(key)) != nil
}

/// The key for a place between two neighbours as the phone has them. A neighbour with no valid
/// key (a task made before keys existed on the phone) counts as the start or the end.
public func keyBetween(_ lower: String?, _ upper: String?) -> String {
    let a = isKey(lower) ? lower : nil
    let b = isKey(upper) ? upper : nil
    if let key = try? generateKeyBetween(a, b) { return key }
    // Both are valid keys from the generator's side of the fence, so this one can't fail.
    return (try? generateKeyBetween(a, nil)) ?? "a0"
}

/// The key after the last of [keys].
public func keyAfter<S: Sequence>(_ keys: S) -> String where S.Element == String {
    keyBetween(keys.filter { isKey($0) }.max(), nil)
}
