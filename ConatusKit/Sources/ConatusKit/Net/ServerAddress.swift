import CryptoKit
import Foundation
import Security

/// Turns what a user types as a server address into a base URL ending in a slash, or nil if it can't be one.
public func normalizeServerURL(_ input: String) -> URL? {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return nil }
    let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
    guard var components = URLComponents(string: withScheme),
          let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
          let host = components.host, !host.isEmpty,
          components.query == nil, components.fragment == nil else { return nil }
    components.scheme = scheme
    components.host = host.lowercased()
    var path = components.path
    while path.hasSuffix("/") { path.removeLast() }
    components.path = path + "/"
    return components.url
}

/// A short form of a server address for screens: its host, and its port if it isn't a standard one.
public func serverHost(_ url: String) -> String {
    guard let parsed = URL(string: url), let host = parsed.host else { return url }
    if let port = parsed.port, port != 80, port != 443 { return "\(host):\(port)" }
    return host
}

// MARK: Local network

/// An IP address as bytes: 4 for IPv4, 16 for IPv6.
private func addressBytes(_ text: String) -> [UInt8]? {
    var v4 = in_addr()
    if inet_pton(AF_INET, text, &v4) == 1 { return withUnsafeBytes(of: v4) { Array($0) } }
    var v6 = in6_addr()
    let bare = text.hasPrefix("[") && text.hasSuffix("]") ? String(text.dropFirst().dropLast()) : text
    if inet_pton(AF_INET6, bare, &v6) == 1 { return withUnsafeBytes(of: v6) { Array($0) } }
    return nil
}

private func isLoopback(_ bytes: [UInt8]) -> Bool {
    if bytes.count == 4 { return bytes[0] == 127 }
    return bytes == Array(repeating: 0, count: 15) + [1]
}

/// Private IPv4 ranges, link-local, and IPv6 unique local: the local network, as on Android.
func isLocalNetwork(_ bytes: [UInt8]) -> Bool {
    if bytes.count == 4 {
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) || (bytes[0] == 192 && bytes[1] == 168) ||
            (bytes[0] == 169 && bytes[1] == 254)
    }
    // fe80::/10 link-local, fc00::/7 unique local.
    return (bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80) || (bytes[0] & 0xFE == 0xFC)
}

/// Whether [address] (an IP literal) is on the local network.
public func isLocalNetwork(address: String) -> Bool {
    addressBytes(address).map(isLocalNetwork) ?? false
}

/// Whether plain http may go to [address]: this phone or the local network, where the token and
/// tasks don't cross the internet unencrypted.
public func allowsPlainHttp(address: String) -> Bool {
    guard let bytes = addressBytes(address) else { return false }
    return isLoopback(bytes) || isLocalNetwork(bytes)
}

/// Whether plain http may go to [host]: a local address, "localhost", an mDNS name, or a name whose
/// every address is local. Resolves the name, so it runs off the main actor.
public func allowsPlainHttp(host: String) async -> Bool {
    let lower = host.lowercased()
    if lower == "localhost" || lower.hasSuffix(".local") || lower.hasSuffix(".localhost") { return true }
    if addressBytes(lower) != nil { return allowsPlainHttp(address: lower) }
    return await Task.detached {
        let addresses = resolve(lower)
        return !addresses.isEmpty && addresses.allSatisfy(allowsPlainHttp(address:))
    }.value
}

/// The IP addresses [host] resolves to, as text.
private func resolve(_ host: String) -> [String] {
    var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
    var result: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return [] }
    defer { freeaddrinfo(first) }
    var out: [String] = []
    var cursor: UnsafeMutablePointer<addrinfo>? = first
    while let info = cursor {
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
            let text = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            // Drop an IPv6 zone ("fe80::1%en0").
            out.append(String(text.split(separator: "%").first ?? Substring(text)))
        }
        cursor = info.pointee.ai_next
    }
    return out
}

// MARK: PKCE

/// PKCE (RFC 7636) for the browser sign-in: the server only hands the token to whoever holds the verifier.
public enum PKCE {
    /// 32 random bytes, which base64url-encode to the 43 characters the server expects.
    public static func verifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    public static func challenge(_ verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
