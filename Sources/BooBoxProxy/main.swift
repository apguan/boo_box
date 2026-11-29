import Darwin
import Foundation

// boobox-proxy (v2) — Hardened host-side secret-injecting, Selective-MITM & egress-filtering proxy sidecar.
//
// Security invariants:
// 1. Strict cryptographic per-session auth: EVERY request must authenticate via a registered
//    `proxyToken` (in `Proxy-Authorization` or `/t/<proxyToken>/upstream/...`). Missing/unknown
//    tokens return `407 Proxy Authentication Required` — zero unauthenticated `"global"` fallback.
// 2. Unique per-session phantom tokens (`bbx_ph_...`): Tab A's phantom never works in Tab B and is
//    revoked when Tab A closes. Cross-tab or wrong-host phantom use is hard-blocked (`403 leak_blocked`).
// 3. Selective Per-Host TLS MITM: `CONNECT host:443` terminates TLS in pure host RAM (BoringSSL via
//    NIOSSL + local ECDSA CA, zero macOS Keychain calls) ONLY when `host` is in that session's
//    secret-bound `mitmHosts`; all other HTTPS traffic stays raw passthrough `CONNECT`.
//    Inside MITM tunnels, upstream host is strictly pinned to the `CONNECT` target (no Host smuggling).
// 4. SSRF & Redirect protection: Post-DNS IP filtering blocks loopback/RFC1918/link-local/CGNAT/ULA/
//    cloud-metadata IPv4+IPv6 ranges before connect; external `CONNECT` is restricted to port 443;
//    automatic HTTP 3xx redirects are disabled so real auth headers never leak across origins.
// 5. Byte-level chunk-overlap response scrubbing prevents real secrets from leaking across TCP chunk splits.

// MARK: - Protocol Models

struct ProxySecretSpec: Codable, Sendable {
    let envVar: String
    let phantomToken: String
    let realValue: String
    let allowedHosts: [String]
}

struct ProxyConfigPayload: Codable, Sendable {
    let op: String
    let egressMode: String?                 // "full" | "allowlist" | "offline"
    let allowedDomains: [String]?
    let secrets: [ProxySecretSpec]?
    let selectiveMITMEnabled: Bool?
    let mitmHosts: [String]?
    let sessionId: String?
    let proxyToken: String?
    let extraAllowedDomains: [String]?      // per-session additional domains
    let allowedSecretEnvVars: [String]?     // nil = inherit all; [] = 0 secrets; [...] = subset
    let blockLocalNetwork: Bool?            // per-session localhost/LAN deny
    let sessionMitmHosts: [String]?         // per-session MITM-eligible hosts (e.g. Linux VM vs macOS)
    let sessionSecrets: [ProxySecretSpec]?  // per-session unique phantom tokens
    let sinceSeq: UInt64?
}

struct SessionPolicy: Sendable {
    let sessionId: String
    let egressMode: String?
    let extraAllowedDomains: [String]
    let allowedSecretEnvVars: Set<String>?
    let blockLocalNetwork: Bool
    let mitmHosts: [String]?
    let sessionSecrets: [ProxySecretSpec]
}

struct ProxyAuditEvent: Codable, Sendable {
    let seq: UInt64
    let timestamp: Double
    let sessionId: String
    let method: String
    let host: String
    let decision: String            // "allowed" | "blocked" | "secret_injected" | "leak_blocked"
    let reason: String
}

struct EffectiveSessionSnapshot: Sendable {
    let sessionId: String
    let egressMode: String
    let allowedDomains: [String]
    let blockLocalNetwork: Bool
    let selectiveMITMEnabled: Bool
    let mitmHosts: [String]
    /// Secrets active for THIS session (with this session's unique phantom tokens).
    let sessionSecrets: [ProxySecretSpec]
    /// All known phantom tokens across all sessions/global (for cross-tab leak detection).
    let allKnownPhantoms: [String: String]  // phantomToken -> envVar
    let allowedSecretEnvVars: Set<String>?
}

// MARK: - Thread-Safe Policy & Audit Store

final class ProxyState: @unchecked Sendable {
    private let lock = NSLock()
    private var egressMode: String = "full"
    private var allowedDomains: [String] = []
    private var globalSecrets: [ProxySecretSpec] = []
    private var selectiveMITMEnabled: Bool = true
    private var globalMitmHosts: [String] = []
    private var sessionTokens: [String: String] = [:]          // proxyToken -> sessionId
    private var sessionPolicies: [String: SessionPolicy] = [:] // sessionId -> policy
    private var events: [ProxyAuditEvent] = []
    private var nextSeq: UInt64 = 1
    private let maxEvents = 500

    func updateConfig(
        egressMode: String?,
        allowedDomains: [String]?,
        secrets: [ProxySecretSpec]?,
        selectiveMITMEnabled: Bool?,
        mitmHosts: [String]?
    ) {
        lock.lock()
        if let m = egressMode { self.egressMode = m }
        if let d = allowedDomains { self.allowedDomains = d.map { $0.lowercased() } }
        if let s = secrets { self.globalSecrets = s }
        if let mitmOn = selectiveMITMEnabled { self.selectiveMITMEnabled = mitmOn }
        if let mh = mitmHosts { self.globalMitmHosts = mh.map { $0.lowercased() } }
        lock.unlock()
    }

    func registerSession(
        sessionId: String,
        proxyToken: String,
        egressMode: String?,
        extraAllowedDomains: [String]?,
        allowedSecretEnvVars: [String]?,
        blockLocalNetwork: Bool?,
        mitmHosts: [String]?,
        sessionSecrets: [ProxySecretSpec]?
    ) {
        lock.lock()
        // Remove any previous token for this sessionId if rotated
        sessionTokens = sessionTokens.filter { $0.value != sessionId }
        sessionTokens[proxyToken] = sessionId
        sessionPolicies[sessionId] = SessionPolicy(
            sessionId: sessionId,
            egressMode: egressMode,
            extraAllowedDomains: (extraAllowedDomains ?? []).map { $0.lowercased() },
            allowedSecretEnvVars: allowedSecretEnvVars.map { Set($0) },
            blockLocalNetwork: blockLocalNetwork ?? false,
            mitmHosts: mitmHosts?.map { $0.lowercased() },
            sessionSecrets: sessionSecrets ?? []
        )
        lock.unlock()
    }

    func unregisterSession(sessionId: String) {
        lock.lock()
        sessionTokens = sessionTokens.filter { $0.value != sessionId }
        sessionPolicies.removeValue(forKey: sessionId)
        lock.unlock()
    }

    /// Strict token authentication from `Proxy-Authorization: Basic <base64(sid:proxyToken)>`.
    /// Returns `nil` when missing or invalid (never falls back to `"global"` or unverified username).
    func authenticateProxyAuthHeader(_ value: String?) -> String? {
        guard let value else { return nil }
        let parts = value.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "basic",
              let decoded = Data(base64Encoded: String(parts[1])),
              let creds = String(data: decoded, encoding: .utf8) else {
            return nil
        }
        let pair = creds.split(separator: ":", maxSplits: 1)
        guard pair.count == 2 else { return nil }
        let tok = String(pair[1])
        return authenticateToken(tok)
    }

    func authenticateToken(_ token: String) -> String? {
        guard !token.isEmpty else { return nil }
        lock.lock()
        let mapped = sessionTokens[token]
        lock.unlock()
        return mapped
    }

    func effectiveSnapshot(for sessionId: String) -> EffectiveSessionSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let pol = sessionPolicies[sessionId] else { return nil }

        let mode = pol.egressMode ?? egressMode
        let domains = allowedDomains + pol.extraAllowedDomains
        let activeSecrets = pol.sessionSecrets.isEmpty ? globalSecrets : pol.sessionSecrets
        let effectiveMitmHosts = pol.mitmHosts ?? globalMitmHosts

        // Track every known phantom token across global + all active sessions so cross-tab theft is caught
        var knownPhantoms: [String: String] = [:]
        for s in globalSecrets where !s.phantomToken.isEmpty {
            knownPhantoms[s.phantomToken] = s.envVar
        }
        for p in sessionPolicies.values {
            for s in p.sessionSecrets where !s.phantomToken.isEmpty {
                knownPhantoms[s.phantomToken] = s.envVar
            }
        }

        return EffectiveSessionSnapshot(
            sessionId: sessionId,
            egressMode: mode,
            allowedDomains: domains,
            blockLocalNetwork: pol.blockLocalNetwork,
            selectiveMITMEnabled: selectiveMITMEnabled,
            mitmHosts: effectiveMitmHosts,
            sessionSecrets: activeSecrets,
            allKnownPhantoms: knownPhantoms,
            allowedSecretEnvVars: pol.allowedSecretEnvVars
        )
    }

    func record(sessionId: String, method: String, host: String, decision: String, reason: String) {
        lock.lock()
        let seq = nextSeq
        nextSeq += 1
        let ev = ProxyAuditEvent(
            seq: seq,
            timestamp: Date().timeIntervalSince1970,
            sessionId: sessionId,
            method: method,
            host: host,
            decision: decision,
            reason: reason
        )
        events.append(ev)
        if events.count > maxEvents {
            events.removeFirst(events.count - maxEvents)
        }
        lock.unlock()
    }

    func recentEvents(sinceSeq: UInt64 = 0) -> [ProxyAuditEvent] {
        lock.lock()
        let copy = sinceSeq > 0 ? events.filter { $0.seq > sinceSeq } : events
        lock.unlock()
        return copy
    }

    func clearEvents() {
        lock.lock()
        events.removeAll()
        lock.unlock()
    }
}

// MARK: - Host, SSRF IP & Secret Matching

private func normalizeHost(_ raw: String) -> String {
    var h = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if h.hasPrefix("[") {
        if let end = h.firstIndex(of: "]") {
            h = String(h[h.index(after: h.startIndex)..<end])
        }
    } else if let firstColon = h.firstIndex(of: ":"),
              firstColon == h.lastIndex(of: ":") {
        // Only strip `:port` when there is a single colon (IPv4 / hostname); preserve raw IPv6 literals like `::1` or `fd00:ec2::254`!
        h = String(h[..<firstColon])
    }
    while h.hasSuffix(".") { h.removeLast() }
    return h
}

private func isLoopbackHostname(_ host: String) -> Bool {
    let h = normalizeHost(host)
    return h == "localhost" || h == "127.0.0.1" || h == "::1"
}

private func hostMatches(_ host: String, patterns: [String]) -> Bool {
    let target = normalizeHost(host)
    guard !target.isEmpty else { return false }
    for rawPat in patterns {
        let pat = normalizeHost(rawPat)
        guard !pat.isEmpty else { continue }
        if pat == target { return true }
        if pat.hasPrefix("*.") {
            let suffix = String(pat.dropFirst(1)) // ".example.com"
            let apex = String(pat.dropFirst(2))   // "example.com"
            if target == apex || target.hasSuffix(suffix) {
                return true
            }
        }
    }
    return false
}

private func isBlockedMetadataHost(_ host: String) -> Bool {
    let h = normalizeHost(host)
    return h == "169.254.169.254"
        || h == "169.254.170.2"
        || h == "100.100.100.200"
        || h == "fd00:ec2::254"
        || h == "metadata.google.internal"
        || h == "metadata.goog"
}

/// Checks whether a raw IPv4 address (host byte order) is non-public (loopback, RFC1918, link-local/metadata,
/// CGNAT/Alibaba metadata, multicast, or unspecified).
private func isForbiddenIPv4(_ ipHostOrder: UInt32, allowLoopback: Bool) -> Bool {
    let a = (ipHostOrder >> 24) & 0xFF
    let b = (ipHostOrder >> 16) & 0xFF
    if a == 0 { return true }                               // 0.0.0.0/8
    if a == 127 { return !allowLoopback }                   // 127.0.0.0/8 loopback
    if a == 10 { return true }                              // 10.0.0.0/8 RFC1918
    if a == 100 && (b >= 64 && b <= 127) { return true }    // 100.64.0.0/10 CGNAT + 100.100.100.200
    if a == 169 && b == 254 { return true }                 // 169.254.0.0/16 link-local + AWS/GCP/ECS metadata
    if a == 172 && (b >= 16 && b <= 31) { return true }     // 172.16.0.0/12 RFC1918
    if a == 192 && b == 168 { return true }                 // 192.168.0.0/16 RFC1918
    if a >= 224 { return true }                             // 224.0.0.0/4 multicast + 240.0.0.0/4 reserved
    return false
}

/// Checks whether a resolved `sockaddr` points to a forbidden private/metadata/loopback IP.
private func isForbiddenSockaddr(_ sa: UnsafePointer<sockaddr>, allowLoopback: Bool) -> Bool {
    switch Int32(sa.pointee.sa_family) {
    case AF_INET:
        return sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin in
            let ip = UInt32(bigEndian: sin.pointee.sin_addr.s_addr)
            return isForbiddenIPv4(ip, allowLoopback: allowLoopback)
        }
    case AF_INET6:
        return sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { sin6 in
            let bytes: [UInt8] = withUnsafeBytes(of: sin6.pointee.sin6_addr) { Array($0) }
            guard bytes.count == 16 else { return true }
            // Unspecified ::
            if bytes.allSatisfy({ $0 == 0 }) { return true }
            // Loopback ::1
            if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 {
                return !allowLoopback
            }
            // IPv4-mapped ::ffff:a.b.c.d
            if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
                let ip4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
                return isForbiddenIPv4(ip4, allowLoopback: allowLoopback)
            }
            // Unique local fc00::/7 (includes fd00:ec2::254 AWS IPv6 metadata)
            if (bytes[0] & 0xFE) == 0xFC { return true }
            // Link-local fe80::/10
            if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true }
            // Multicast ff00::/8
            if bytes[0] == 0xFF { return true }
            return false
        }
    default:
        return true
    }
}

/// Resolves `host` via `getaddrinfo` and confirms EVERY returned IP is safe (prevents DNS-rebinding SSRF).
private func validateHostDNSAgainstSSRF(host: String, port: Int, allowLoopback: Bool) -> Bool {
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    hints.ai_socktype = SOCK_STREAM

    var res: UnsafeMutablePointer<addrinfo>?
    let rc = getaddrinfo(host, String(port), &hints, &res)
    guard rc == 0, let first = res else { return false }
    defer { freeaddrinfo(first) }

    var sawAny = false
    var cur: UnsafeMutablePointer<addrinfo>? = first
    while let ai = cur {
        if let sa = ai.pointee.ai_addr {
            sawAny = true
            if isForbiddenSockaddr(sa, allowLoopback: allowLoopback) {
                return false
            }
        }
        cur = ai.pointee.ai_next
    }
    return sawAny
}

private func splitHostPort(_ authority: String, defaultPort: Int) -> (host: String, port: Int) {
    let trimmed = authority.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") {
        let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
        let after = trimmed[trimmed.index(after: close)...]
        if after.hasPrefix(":"), let p = Int(after.dropFirst()) {
            return (host, p)
        }
        return (host, defaultPort)
    }
    if let colon = trimmed.lastIndex(of: ":"), let p = Int(trimmed[trimmed.index(after: colon)...]) {
        return (String(trimmed[..<colon]), p)
    }
    return (trimmed, defaultPort)
}

// MARK: - Socket & Transport I/O Helpers

private func writeAllFD(_ fd: Int32, data: Data) -> Bool {
    data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return true }
        var off = 0
        while off < data.count {
            let n = Darwin.write(fd, base.advanced(by: off), data.count - off)
            if n < 0 {
                if errno == EINTR { continue }
                return false
            }
            if n == 0 { return false }
            off += n
        }
        return true
    }
}

private func sendHTTPError(
    transport: ClientTransport,
    status: Int,
    title: String,
    reasonHeader: String,
    body: String,
    extraHeaders: [(String, String)] = []
) {
    let bodyData = Data(body.utf8)
    var extras = ""
    for (k, v) in extraHeaders {
        extras += "\(k): \(v)\r\n"
    }
    let resp = "HTTP/1.1 \(status) \(title)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nX-BooBox-Proxy: \(reasonHeader)\r\n\(extras)Connection: close\r\n\r\n\(body)"
    _ = transport.writeAll(Data(resp.utf8))
}

private func setSocketNoDelay(_ fd: Int32) {
    var one: Int32 = 1
    _ = setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
}

private func setSocketNonBlocking(_ fd: Int32, enabled: Bool) {
    let flags = fcntl(fd, F_GETFL, 0)
    guard flags >= 0 else { return }
    _ = fcntl(fd, F_SETFL, enabled ? (flags | O_NONBLOCK) : (flags & ~O_NONBLOCK))
}

struct ParsedHTTPRequest {
    let method: String
    let target: String
    let version: String
    let headers: [(String, String)]
    let body: Data
}

private func readHTTPRequest(
    transport: ClientTransport,
    leftover: inout Data,
    idleTimeoutMs: Int32 = 30_000
) -> ParsedHTTPRequest? {
    var buffer = leftover
    leftover.removeAll(keepingCapacity: true)
    let headerSep = Data("\r\n\r\n".utf8)
    var headerEndRange: Range<Data.Index>? = buffer.range(of: headerSep)

    while headerEndRange == nil && buffer.count < 256 * 1024 {
        let timeout: Int32 = buffer.isEmpty ? idleTimeoutMs : 15_000
        guard let chunk = transport.read(maxBytes: 16384, timeoutMs: timeout) else {
            return nil
        }
        if chunk.isEmpty { break }
        buffer.append(chunk)
        if let r = buffer.range(of: headerSep) {
            headerEndRange = r
            break
        }
    }

    guard let sep = headerEndRange else { return nil }
    let headerData = buffer[..<sep.lowerBound]
    guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
    let lines = headerText.components(separatedBy: "\r\n")
    guard let requestLine = lines.first else { return nil }
    let reqParts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
    guard reqParts.count >= 2 else { return nil }

    let method = String(reqParts[0]).uppercased()
    let target = String(reqParts[1])
    let version = reqParts.count >= 3 ? String(reqParts[2]).uppercased() : "HTTP/1.1"
    var headers: [(String, String)] = []
    var contentLength = 0
    var isChunked = false

    for line in lines.dropFirst() {
        guard let colon = line.firstIndex(of: ":") else { continue }
        let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
        let val = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        headers.append((name, val))
        let lower = name.lowercased()
        if lower == "content-length", let len = Int(val), len > 0 {
            contentLength = min(len, 32 * 1024 * 1024)
        } else if lower == "transfer-encoding", val.lowercased().contains("chunked") {
            isChunked = true
        }
    }

    var bodyBuf = Data(buffer[sep.upperBound...])
    let body: Data
    if contentLength > 0 {
        while bodyBuf.count < contentLength {
            let toRead = min(16384, contentLength - bodyBuf.count)
            guard let chunk = transport.read(maxBytes: toRead, timeoutMs: 30_000), !chunk.isEmpty else {
                break
            }
            bodyBuf.append(chunk)
        }
        if bodyBuf.count > contentLength {
            body = Data(bodyBuf.prefix(contentLength))
            leftover = Data(bodyBuf.dropFirst(contentLength))
        } else {
            body = bodyBuf
        }
    } else if isChunked {
        body = readAndDecodeChunkedBody(transport: transport, buffer: &bodyBuf)
        leftover = bodyBuf
    } else {
        body = Data()
        leftover = bodyBuf
    }

    return ParsedHTTPRequest(method: method, target: target, version: version, headers: headers, body: body)
}

private func readAndDecodeChunkedBody(transport: ClientTransport, buffer raw: inout Data) -> Data {
    var out = Data()
    let crlf = Data("\r\n".utf8)

    func fillMore() -> Bool {
        guard let chunk = transport.read(maxBytes: 16384, timeoutMs: 30_000), !chunk.isEmpty else {
            return false
        }
        raw.append(chunk)
        return true
    }

    while out.count < 32 * 1024 * 1024 {
        while raw.range(of: crlf) == nil {
            if !fillMore() { return out }
        }
        guard let lineRange = raw.range(of: crlf) else { break }
        let sizeStr = String(data: raw[..<lineRange.lowerBound], encoding: .utf8)?
            .split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        raw.removeSubrange(..<lineRange.upperBound)
        guard let size = Int(sizeStr, radix: 16) else { break }
        if size == 0 {
            while true {
                while raw.range(of: crlf) == nil {
                    if !fillMore() { return out }
                }
                guard let endRange = raw.range(of: crlf) else { return out }
                let isEmptyTrailer = (endRange.lowerBound == raw.startIndex)
                raw.removeSubrange(..<endRange.upperBound)
                if isEmptyTrailer { break }
            }
            break
        }
        while raw.count < size + 2 {
            if !fillMore() { return out }
        }
        out.append(raw.prefix(size))
        raw.removeFirst(min(raw.count, size + 2))
    }
    return out
}

// MARK: - Byte-Level Secret Scrubbing (Chunk-Boundary Safe)

private func replaceBytes(_ data: Data, target: Data, replacement: Data) -> Data {
    guard !target.isEmpty, data.count >= target.count, data.range(of: target) != nil else {
        return data
    }
    var out = Data()
    out.reserveCapacity(data.count)
    var searchStart = data.startIndex
    while searchStart < data.endIndex,
          let found = data.range(of: target, options: [], in: searchStart..<data.endIndex) {
        out.append(data[searchStart..<found.lowerBound])
        out.append(replacement)
        searchStart = found.upperBound
    }
    if searchStart < data.endIndex {
        out.append(data[searchStart..<data.endIndex])
    }
    return out
}

// MARK: - Streaming Upstream Bridge (Redirect-Blocked + Chunk-Overlap Scrubbed)

private final class UpstreamSessionPool: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private final class TaskState: @unchecked Sendable {
        let transport: ClientTransport
        let scrubPairs: [(real: Data, phantom: Data)]
        let maxSecretLen: Int
        let keepAlive: Bool
        let doneSemaphore = DispatchSemaphore(value: 0)
        var sentHeaders = false
        var writeFailed = false
        var canReuseClient = false
        var pendingTail = Data()

        init(transport: ClientTransport, scrubPairs: [(real: String, phantom: String)], keepAlive: Bool) {
            self.transport = transport
            self.scrubPairs = scrubPairs
                .filter { !$0.real.isEmpty }
                .map { (Data($0.real.utf8), Data($0.phantom.utf8)) }
            self.maxSecretLen = self.scrubPairs.map { $0.real.count }.max() ?? 0
            self.keepAlive = keepAlive
        }
    }

    static let shared = UpstreamSessionPool()

    private let lock = NSLock()
    private var tasks: [Int: TaskState] = [:]
    private var session: URLSession!

    private override init() {
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:] // Never recurse through system HTTP_PROXY
        cfg.httpShouldSetCookies = false
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.httpMaximumConnectionsPerHost = 16
        cfg.timeoutIntervalForRequest = 300
        cfg.timeoutIntervalForResource = 1800
        let queue = OperationQueue()
        queue.name = "dev.boo-box.proxy-upstream"
        queue.qualityOfService = .userInitiated
        self.session = URLSession(configuration: cfg, delegate: self, delegateQueue: queue)
    }

    func execute(
        _ request: URLRequest,
        transport: ClientTransport,
        scrubPairs: [(real: String, phantom: String)],
        keepAlive: Bool
    ) -> Bool {
        let state = TaskState(transport: transport, scrubPairs: scrubPairs, keepAlive: keepAlive)
        let task = session.dataTask(with: request)
        lock.lock()
        tasks[task.taskIdentifier] = state
        lock.unlock()
        task.resume()
        state.doneSemaphore.wait()
        return state.canReuseClient
    }

    private func state(for taskID: Int) -> TaskState? {
        lock.lock()
        defer { lock.unlock() }
        return tasks[taskID]
    }

    private func removeState(for taskID: Int) -> TaskState? {
        lock.lock()
        defer { lock.unlock() }
        return tasks.removeValue(forKey: taskID)
    }

    /// SECURITY: NEVER follow HTTP 301/302/307/308 redirects automatically!
    /// Otherwise `URLSession` could forward custom secret headers (`x-api-key`, `x-goog-api-key`)
    /// to an untrusted redirect target or internal/metadata IP bypassing the allowlist.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    private func writeChunk(_ payload: Data, to transport: ClientTransport) -> Bool {
        guard !payload.isEmpty else { return true }
        let prefix = String(format: "%x\r\n", payload.count)
        var frame = Data(capacity: prefix.utf8.count + payload.count + 2)
        frame.append(contentsOf: prefix.utf8)
        frame.append(payload)
        frame.append(contentsOf: [0x0D, 0x0A])
        return transport.writeAll(frame)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let st = state(for: dataTask.taskIdentifier),
              let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        let reason = HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
        var head = "HTTP/1.1 \(http.statusCode) \(reason)\r\n"
        let hopByHop: Set<String> = [
            "connection", "keep-alive", "proxy-authenticate", "proxy-authorization",
            "te", "trailer", "transfer-encoding", "upgrade", "content-encoding", "content-length",
        ]
        for (k, v) in http.allHeaderFields {
            let name = "\(k)"
            if hopByHop.contains(name.lowercased()) { continue }
            var valData = Data("\(v)".utf8)
            for pair in st.scrubPairs {
                valData = replaceBytes(valData, target: pair.real, replacement: pair.phantom)
            }
            let val = String(decoding: valData, as: UTF8.self)
            head += "\(name): \(val)\r\n"
        }
        let connHeader = st.keepAlive ? "keep-alive" : "close"
        head += "Transfer-Encoding: chunked\r\nConnection: \(connHeader)\r\n\r\n"
        st.sentHeaders = true
        if !st.transport.writeAll(Data(head.utf8)) {
            st.writeFailed = true
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let st = state(for: dataTask.taskIdentifier), !st.writeFailed, !data.isEmpty else { return }
        if st.scrubPairs.isEmpty {
            if !writeChunk(data, to: st.transport) {
                st.writeFailed = true
                dataTask.cancel()
            }
            return
        }

        // Combine prior overlap tail + new chunk, scrub byte-level across the seam,
        // hold back the last (maxSecretLen - 1) bytes for the next seam, and flush the safe prefix!
        var combined = st.pendingTail
        combined.append(data)
        for pair in st.scrubPairs {
            combined = replaceBytes(combined, target: pair.real, replacement: pair.phantom)
        }
        let overlap = max(0, st.maxSecretLen - 1)
        if combined.count > overlap {
            let emitCount = combined.count - overlap
            let toEmit = Data(combined.prefix(emitCount))
            st.pendingTail = Data(combined.suffix(overlap))
            if !writeChunk(toEmit, to: st.transport) {
                st.writeFailed = true
                dataTask.cancel()
            }
        } else {
            st.pendingTail = combined
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let st = removeState(for: task.taskIdentifier) else { return }
        if !st.sentHeaders {
            let msg = error?.localizedDescription ?? "Upstream connection failed"
            sendHTTPError(
                transport: st.transport,
                status: 502,
                title: "Bad Gateway",
                reasonHeader: "upstream-error",
                body: "boo_box proxy: \(msg)\n"
            )
            st.canReuseClient = false
        } else if !st.writeFailed {
            var tailOK = true
            if !st.pendingTail.isEmpty {
                var finalTail = st.pendingTail
                for pair in st.scrubPairs {
                    finalTail = replaceBytes(finalTail, target: pair.real, replacement: pair.phantom)
                }
                tailOK = writeChunk(finalTail, to: st.transport)
                st.pendingTail.removeAll(keepingCapacity: false)
            }
            let ok = tailOK && st.transport.writeAll(Data("0\r\n\r\n".utf8))
            st.canReuseClient = ok && st.keepAlive && (error == nil)
        } else {
            st.canReuseClient = false
        }
        st.doneSemaphore.signal()
    }
}

// MARK: - TCP Tunnel for Passthrough HTTPS CONNECT (SSRF-Filtered + Non-Blocking poll Relay)

private enum UpstreamConnectResult {
    case connected(Int32)
    case ssrfBlocked
    case failed
}

private func openUpstreamTCP(host: String, port: Int, allowLoopback: Bool, timeoutMs: Int32 = 5_000) -> UpstreamConnectResult {
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    hints.ai_socktype = SOCK_STREAM
    var res: UnsafeMutablePointer<addrinfo>?
    let rc = getaddrinfo(host, String(port), &hints, &res)
    guard rc == 0, let first = res else { return .failed }
    defer { freeaddrinfo(first) }

    // First validate ALL resolved addresses before touching connect() (prevents partial SSRF bypass)
    var check: UnsafeMutablePointer<addrinfo>? = first
    while let ai = check {
        if let sa = ai.pointee.ai_addr, isForbiddenSockaddr(sa, allowLoopback: allowLoopback) {
            return .ssrfBlocked
        }
        check = ai.pointee.ai_next
    }

    var cur: UnsafeMutablePointer<addrinfo>? = first
    while let ai = cur {
        let fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
        if fd >= 0 {
            setSocketNoDelay(fd)
            setSocketNonBlocking(fd, enabled: true)
            let cr = connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen)
            if cr == 0 {
                setSocketNonBlocking(fd, enabled: false)
                return .connected(fd)
            }
            if errno == EINPROGRESS {
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                if Darwin.poll(&pfd, 1, timeoutMs) > 0 {
                    var soErr: Int32 = 0
                    var soLen = socklen_t(MemoryLayout<Int32>.size)
                    if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) == 0 && soErr == 0 {
                        setSocketNonBlocking(fd, enabled: false)
                        return .connected(fd)
                    }
                }
            }
            close(fd)
        }
        cur = ai.pointee.ai_next
    }
    return .failed
}

private func relayBidirectional(clientFD: Int32, upstreamFD: Int32, initialClientBytes: Data = Data()) {
    setSocketNoDelay(clientFD)
    setSocketNoDelay(upstreamFD)
    setSocketNonBlocking(clientFD, enabled: true)
    setSocketNonBlocking(upstreamFD, enabled: true)

    let maxBuf = 65536
    var c2u = [UInt8](initialClientBytes)
    var c2uOff = 0
    var u2c: [UInt8] = []
    var u2cOff = 0
    var scratch = [UInt8](repeating: 0, count: 32768)

    var clientEOF = false
    var upstreamEOF = false
    var sentUpEOF = false
    var sentClientEOF = false

    while true {
        if c2uOff == c2u.count { c2u.removeAll(keepingCapacity: true); c2uOff = 0 }
        if u2cOff == u2c.count { u2c.removeAll(keepingCapacity: true); u2cOff = 0 }

        if clientEOF && c2u.isEmpty && !sentUpEOF {
            shutdown(upstreamFD, SHUT_WR)
            sentUpEOF = true
        }
        if upstreamEOF && u2c.isEmpty && !sentClientEOF {
            shutdown(clientFD, SHUT_WR)
            sentClientEOF = true
        }
        if sentUpEOF && sentClientEOF { break }

        var cEvents: Int16 = 0
        if !clientEOF && (c2u.count - c2uOff) < maxBuf { cEvents |= Int16(POLLIN) }
        if !u2c.isEmpty && !sentClientEOF { cEvents |= Int16(POLLOUT) }

        var uEvents: Int16 = 0
        if !upstreamEOF && (u2c.count - u2cOff) < maxBuf { uEvents |= Int16(POLLIN) }
        if !c2u.isEmpty && !sentUpEOF { uEvents |= Int16(POLLOUT) }

        if cEvents == 0 && uEvents == 0 { break }

        var pfds = [
            pollfd(fd: clientFD, events: cEvents, revents: 0),
            pollfd(fd: upstreamFD, events: uEvents, revents: 0),
        ]
        let rc = Darwin.poll(&pfds, 2, 60_000)
        if rc < 0 {
            if errno == EINTR { continue }
            break
        }
        if rc == 0 { continue }

        if (pfds[0].revents & Int16(POLLIN | POLLHUP)) != 0 && !clientEOF {
            while (c2u.count - c2uOff) < maxBuf {
                let n = Darwin.read(clientFD, &scratch, min(scratch.count, maxBuf - (c2u.count - c2uOff)))
                if n > 0 {
                    c2u.append(contentsOf: scratch[0..<n])
                } else if n == 0 {
                    clientEOF = true
                    break
                } else {
                    if errno == EAGAIN || errno == EWOULDBLOCK { break }
                    if errno == EINTR { continue }
                    clientEOF = true
                    break
                }
            }
        }
        if (pfds[0].revents & Int16(POLLERR | POLLNVAL)) != 0 { break }

        if (pfds[1].revents & Int16(POLLIN | POLLHUP)) != 0 && !upstreamEOF {
            while (u2c.count - u2cOff) < maxBuf {
                let n = Darwin.read(upstreamFD, &scratch, min(scratch.count, maxBuf - (u2c.count - u2cOff)))
                if n > 0 {
                    u2c.append(contentsOf: scratch[0..<n])
                } else if n == 0 {
                    upstreamEOF = true
                    break
                } else {
                    if errno == EAGAIN || errno == EWOULDBLOCK { break }
                    if errno == EINTR { continue }
                    upstreamEOF = true
                    break
                }
            }
        }
        if (pfds[1].revents & Int16(POLLERR | POLLNVAL)) != 0 { break }

        if (pfds[1].revents & Int16(POLLOUT)) != 0 && c2uOff < c2u.count {
            while c2uOff < c2u.count {
                let w = c2u.withUnsafeBytes { raw -> Int in
                    Darwin.write(upstreamFD, raw.baseAddress!.advanced(by: c2uOff), c2u.count - c2uOff)
                }
                if w > 0 {
                    c2uOff += w
                } else if w < 0 {
                    if errno == EAGAIN || errno == EWOULDBLOCK { break }
                    if errno == EINTR { continue }
                    return
                } else {
                    return
                }
            }
        }

        if (pfds[0].revents & Int16(POLLOUT)) != 0 && u2cOff < u2c.count {
            while u2cOff < u2c.count {
                let w = u2c.withUnsafeBytes { raw -> Int in
                    Darwin.write(clientFD, raw.baseAddress!.advanced(by: u2cOff), u2c.count - u2cOff)
                }
                if w > 0 {
                    u2cOff += w
                } else if w < 0 {
                    if errno == EAGAIN || errno == EWOULDBLOCK { break }
                    if errno == EINTR { continue }
                    return
                } else {
                    return
                }
            }
        }
    }
}

// MARK: - Core HTTP Request Pipeline (Shared by Plain HTTP, Base-URL & Selective-MITM Tunnels)

private func executeProxiedHTTPRequest(
    req: ParsedHTTPRequest,
    snap: EffectiveSessionSnapshot,
    upstreamScheme: String,
    targetHostPort: String,
    targetPath: String,
    viaMITM: Bool,
    transport: ClientTransport,
    state: ProxyState
) -> Bool {
    let normHost = normalizeHost(targetHostPort)
    let (_, targetPort) = splitHostPort(targetHostPort, defaultPort: upstreamScheme == "https" ? 443 : 80)

    if isBlockedMetadataHost(normHost) {
        state.record(sessionId: snap.sessionId, method: req.method, host: normHost, decision: "blocked", reason: "Cloud metadata IP blocked")
        sendHTTPError(transport: transport, status: 403, title: "Forbidden", reasonHeader: "metadata-blocked", body: "boo_box proxy: metadata endpoint blocked\n")
        return false
    }

    // 1. Active phantom-token leak detection + host-bound substitution (including Basic Auth Base64!)
    var mutatedHeaders = req.headers
    var mutatedPath = targetPath
    var mutatedBody = req.body
    var injectedNames: [String] = []
    var scrubPairs: [(real: String, phantom: String)] = []

    let ownSecretByPhantom: [String: ProxySecretSpec] = Dictionary(
        uniqueKeysWithValues: snap.sessionSecrets.filter { !$0.phantomToken.isEmpty }.map { ($0.phantomToken, $0) }
    )

    // Helper: check if any phantom token from THIS or ANOTHER session appears in a string
    func findPresentPhantoms(in text: String) -> [String] {
        guard text.contains("bbx_ph_") else { return [] }
        var found: [String] = []
        for tok in snap.allKnownPhantoms.keys where text.contains(tok) {
            found.append(tok)
        }
        return found
    }

    // Also decode `Authorization: Basic <b64>` so `git` HTTPS auth (`x-access-token:bbx_ph_...`) is inspected & swapped!
    var decodedBasicIndices: [Int: String] = [:]
    for (idx, hdr) in mutatedHeaders.enumerated() where hdr.0.lowercased() == "authorization" {
        let parts = hdr.1.split(separator: " ", maxSplits: 1)
        if parts.count == 2, parts[0].lowercased() == "basic",
           let raw = Data(base64Encoded: String(parts[1])),
           let text = String(data: raw, encoding: .utf8),
           text.contains("bbx_ph_") {
            decodedBasicIndices[idx] = text
        }
    }

    let bodyText = String(data: mutatedBody, encoding: .utf8)
    var candidatePhantoms = Set<String>()
    candidatePhantoms.formUnion(findPresentPhantoms(in: mutatedPath))
    for (_, val) in mutatedHeaders {
        candidatePhantoms.formUnion(findPresentPhantoms(in: val))
    }
    for text in decodedBasicIndices.values {
        candidatePhantoms.formUnion(findPresentPhantoms(in: text))
    }
    if let bodyText {
        candidatePhantoms.formUnion(findPresentPhantoms(in: bodyText))
    }

    for tok in candidatePhantoms {
        // Must belong to THIS session AND be permitted for THIS session AND target an allowed host
        guard let secret = ownSecretByPhantom[tok] else {
            let envName = snap.allKnownPhantoms[tok] ?? "SECRET"
            let reason = "Blocked cross-session \(envName) phantom token used by session \(snap.sessionId)"
            state.record(sessionId: snap.sessionId, method: req.method, host: normHost, decision: "leak_blocked", reason: reason)
            sendHTTPError(transport: transport, status: 403, title: "Forbidden", reasonHeader: "secret-exfiltration-blocked", body: "boo_box proxy: BLOCKED \(reason)\n")
            return false
        }
        let sessionPermitted = (snap.allowedSecretEnvVars == nil) || snap.allowedSecretEnvVars!.contains(secret.envVar)
        guard sessionPermitted && hostMatches(normHost, patterns: secret.allowedHosts) else {
            let reason = sessionPermitted
                ? "Blocked \(secret.envVar) phantom token sent to unauthorized host \(normHost)"
                : "Blocked \(secret.envVar) phantom token used by unauthorized session \(snap.sessionId)"
            state.record(sessionId: snap.sessionId, method: req.method, host: normHost, decision: "leak_blocked", reason: reason)
            sendHTTPError(transport: transport, status: 403, title: "Forbidden", reasonHeader: "secret-exfiltration-blocked", body: "boo_box proxy: BLOCKED \(reason)\n")
            return false
        }

        if mutatedPath.contains(tok) {
            mutatedPath = mutatedPath.replacingOccurrences(of: tok, with: secret.realValue)
        }
        for i in mutatedHeaders.indices {
            if let decodedBasic = decodedBasicIndices[i], decodedBasic.contains(tok) {
                let origB64 = Data(decodedBasic.utf8).base64EncodedString()
                let swapped = decodedBasic.replacingOccurrences(of: tok, with: secret.realValue)
                decodedBasicIndices[i] = swapped
                let reencoded = Data(swapped.utf8).base64EncodedString()
                mutatedHeaders[i] = (mutatedHeaders[i].0, "Basic \(reencoded)")
                scrubPairs.append((real: reencoded, phantom: origB64))
            } else if mutatedHeaders[i].1.contains(tok) {
                mutatedHeaders[i] = (mutatedHeaders[i].0, mutatedHeaders[i].1.replacingOccurrences(of: tok, with: secret.realValue))
            }
        }
        if let txt = String(data: mutatedBody, encoding: .utf8), txt.contains(tok) {
            mutatedBody = Data(txt.replacingOccurrences(of: tok, with: secret.realValue).utf8)
        }
        if !injectedNames.contains(secret.envVar) {
            injectedNames.append(secret.envVar)
        }
        scrubPairs.append((real: secret.realValue, phantom: tok))
    }

    // 2. Enforce egress mode (after leak check so leak attempts are ALWAYS flagged even in offline mode!)
    if snap.egressMode == "offline" {
        state.record(sessionId: snap.sessionId, method: req.method, host: normHost, decision: "blocked", reason: "Offline mode")
        sendHTTPError(transport: transport, status: 403, title: "Forbidden", reasonHeader: "offline", body: "boo_box proxy: sandbox network is Offline\n")
        return false
    }
    if snap.egressMode == "allowlist" && !hostMatches(normHost, patterns: snap.allowedDomains) {
        state.record(sessionId: snap.sessionId, method: req.method, host: normHost, decision: "blocked", reason: "Host not in Dev Allowlist")
        sendHTTPError(transport: transport, status: 403, title: "Forbidden", reasonHeader: "domain-blocked", body: "boo_box proxy: host '\(normHost)' is not in Dev Allowlist\n")
        return false
    }

    // 3. Post-DNS SSRF check (allow loopback ONLY when explicitly requested via localhost/127.0.0.1 and !blockLocalNetwork)
    let explicitLoopback = isLoopbackHostname(normHost) && !snap.blockLocalNetwork
    if !validateHostDNSAgainstSSRF(host: normHost, port: targetPort, allowLoopback: explicitLoopback) {
        state.record(sessionId: snap.sessionId, method: req.method, host: normHost, decision: "blocked", reason: "SSRF private/local IP blocked")
        sendHTTPError(transport: transport, status: 403, title: "Forbidden", reasonHeader: "ssrf-blocked", body: "boo_box proxy: resolved private/local IP blocked\n")
        return false
    }

    guard let upstreamURL = URL(string: "\(upstreamScheme)://\(targetHostPort)\(mutatedPath)") else {
        sendHTTPError(transport: transport, status: 400, title: "Bad Request", reasonHeader: "invalid-url", body: "boo_box proxy: invalid upstream URL\n")
        return false
    }

    var urlReq = URLRequest(url: upstreamURL)
    urlReq.httpMethod = req.method
    let skipReqHeaders: Set<String> = [
        "host", "proxy-connection", "proxy-authorization", "connection",
        "transfer-encoding", "content-length", "keep-alive",
    ]
    for (k, v) in mutatedHeaders {
        if skipReqHeaders.contains(k.lowercased()) { continue }
        urlReq.addValue(v, forHTTPHeaderField: k)
    }
    if !mutatedBody.isEmpty {
        urlReq.httpBody = mutatedBody
    }

    let suffix = viaMITM ? " (MITM)" : ""
    if !injectedNames.isEmpty {
        state.record(
            sessionId: snap.sessionId,
            method: req.method,
            host: normHost,
            decision: "secret_injected",
            reason: "Injected \(injectedNames.joined(separator: ", "))\(suffix)"
        )
    } else {
        state.record(
            sessionId: snap.sessionId,
            method: req.method,
            host: normHost,
            decision: "allowed",
            reason: "\(snap.egressMode)\(suffix)"
        )
    }

    let connVal = req.headers.first {
        let k = $0.0.lowercased()
        return k == "connection" || k == "proxy-connection"
    }?.1.lowercased() ?? ""
    let wantsKeepAlive: Bool = (req.version == "HTTP/1.0") ? connVal.contains("keep-alive") : !connVal.contains("close")

    return UpstreamSessionPool.shared.execute(
        urlReq,
        transport: transport,
        scrubPairs: scrubPairs,
        keepAlive: wantsKeepAlive
    )
}

// MARK: - Client Connection Handler

private func handleProxyClient(clientFD: Int32, state: ProxyState, mitmManager: MITMManager?) {
    let rawTransport = RawFDTransport(fd: clientFD)
    var ownsRawClose = true
    defer {
        if ownsRawClose { rawTransport.close() }
    }
    setSocketNoDelay(clientFD)
    var leftover = Data()

    while let req = readHTTPRequest(transport: rawTransport, leftover: &leftover, idleTimeoutMs: 30_000) {
        let outcome = handleOuterProxyRequest(
            req: req,
            clientFD: clientFD,
            rawTransport: rawTransport,
            state: state,
            mitmManager: mitmManager,
            leftover: &leftover
        )
        switch outcome {
        case .keepAlive:
            continue
        case .close:
            return
        case .upgradedToMITM:
            ownsRawClose = false
            return
        }
    }
}

private enum OuterRequestOutcome {
    case keepAlive
    case close
    case upgradedToMITM
}

private func handleOuterProxyRequest(
    req: ParsedHTTPRequest,
    clientFD: Int32,
    rawTransport: RawFDTransport,
    state: ProxyState,
    mitmManager: MITMManager?,
    leftover: inout Data
) -> OuterRequestOutcome {
    let proxyAuth = req.headers.first { $0.0.lowercased() == "proxy-authorization" }?.1
    var authenticatedSessionID = state.authenticateProxyAuthHeader(proxyAuth)

    // Cryptographic Base-URL route: `/t/<proxyToken>/upstream/<host>/...` or `/t/<proxyToken>/upstream-http/...`
    var effectiveTarget = req.target
    if effectiveTarget.hasPrefix("/t/") {
        let afterPrefix = effectiveTarget.dropFirst(3)
        if let slash = afterPrefix.firstIndex(of: "/") {
            let tok = String(afterPrefix[..<slash])
            if let sid = state.authenticateToken(tok) {
                authenticatedSessionID = sid
                effectiveTarget = String(afterPrefix[slash...])
            } else {
                state.record(sessionId: "unauthenticated", method: req.method, host: "proxy", decision: "blocked", reason: "Invalid Base-URL session token")
                sendHTTPError(
                    transport: rawTransport,
                    status: 407,
                    title: "Proxy Authentication Required",
                    reasonHeader: "invalid-session-token",
                    body: "boo_box proxy: invalid or expired session token\n",
                    extraHeaders: [("Proxy-Authenticate", "Basic realm=\"boo_box\"")]
                )
                return .close
            }
        }
    }

    // Reject unauthenticated requests unconditionally (eliminates `"global"` & `/s/<sid>/` spoofing!)
    guard let sessionId = authenticatedSessionID, let snap = state.effectiveSnapshot(for: sessionId) else {
        let targetHost = normalizeHost(effectiveTarget)
        state.record(
            sessionId: "unauthenticated",
            method: req.method,
            host: targetHost.isEmpty ? "proxy" : targetHost,
            decision: "blocked",
            reason: "Missing or invalid proxy session token"
        )
        sendHTTPError(
            transport: rawTransport,
            status: 407,
            title: "Proxy Authentication Required",
            reasonHeader: "auth-required",
            body: "boo_box proxy: valid per-session proxy token required\n",
            extraHeaders: [("Proxy-Authenticate", "Basic realm=\"boo_box\"")]
        )
        return .close
    }

    // 1. HTTPS CONNECT Tunnel (Selective Per-Host TLS MITM vs Passthrough)
    if req.method == "CONNECT" {
        let (host, port) = splitHostPort(effectiveTarget, defaultPort: 443)
        let normHost = normalizeHost(host)
        let explicitLoopback = isLoopbackHostname(normHost) && !snap.blockLocalNetwork

        if isBlockedMetadataHost(normHost) {
            state.record(sessionId: sessionId, method: "CONNECT", host: normHost, decision: "blocked", reason: "Cloud metadata IP blocked")
            sendHTTPError(transport: rawTransport, status: 403, title: "Forbidden", reasonHeader: "metadata-blocked", body: "boo_box proxy: metadata endpoint blocked\n")
            return .close
        }

        // Restrict external CONNECT strictly to port 443 (blocks SSH :22, Redis :6379, Postgres :5432 pivoting)
        if port != 443 && !explicitLoopback {
            state.record(sessionId: sessionId, method: "CONNECT", host: "\(normHost):\(port)", decision: "blocked", reason: "CONNECT port \(port) blocked (443 only)")
            sendHTTPError(transport: rawTransport, status: 403, title: "Forbidden", reasonHeader: "port-blocked", body: "boo_box proxy: CONNECT is restricted to port 443\n")
            return .close
        }

        if snap.egressMode == "offline" {
            state.record(sessionId: sessionId, method: "CONNECT", host: normHost, decision: "blocked", reason: "Offline mode")
            sendHTTPError(transport: rawTransport, status: 403, title: "Forbidden", reasonHeader: "offline", body: "boo_box proxy: sandbox network is Offline\n")
            return .close
        }

        if snap.egressMode == "allowlist" && !hostMatches(normHost, patterns: snap.allowedDomains) {
            state.record(sessionId: sessionId, method: "CONNECT", host: normHost, decision: "blocked", reason: "Host not in Dev Allowlist")
            sendHTTPError(transport: rawTransport, status: 403, title: "Forbidden", reasonHeader: "domain-blocked", body: "boo_box proxy: host '\(normHost)' is not in Dev Allowlist\n")
            return .close
        }

        // Selective Per-Host TLS MITM: terminate TLS ONLY when `normHost` is in this session's secret-bound `mitmHosts`!
        let shouldMITM = snap.selectiveMITMEnabled
            && mitmManager != nil
            && hostMatches(normHost, patterns: snap.mitmHosts)

        if shouldMITM, let mitm = mitmManager {
            do {
                let sslCtx = try mitm.sslContext(for: normHost)
                guard rawTransport.writeAll(Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8)) else {
                    return .close
                }
                let tlsTransport = try MITMTLSTransport(fd: clientFD, sslContext: sslCtx, initialWireBytes: leftover)
                leftover.removeAll(keepingCapacity: false)
                defer { tlsTransport.close() }

                // Pin upstream target strictly to the authenticated CONNECT authority (no Host-header smuggling!)
                let pinnedAuthority = (port == 443) ? normHost : "\(normHost):\(port)"
                var tlsLeftover = Data()
                while let innerReq = readHTTPRequest(transport: tlsTransport, leftover: &tlsLeftover, idleTimeoutMs: 30_000) {
                    // Refresh live snapshot on each request so live Settings toggles take effect mid-tunnel!
                    guard let liveSnap = state.effectiveSnapshot(for: sessionId) else { break }
                    let innerPath: String
                    if innerReq.target.hasPrefix("/") {
                        innerPath = innerReq.target
                    } else if let comps = URLComponents(string: innerReq.target) {
                        var p = comps.percentEncodedPath
                        if p.isEmpty { p = "/" }
                        if let q = comps.percentEncodedQuery { p += "?\(q)" }
                        innerPath = p
                    } else {
                        innerPath = "/"
                    }
                    let keepGoing = executeProxiedHTTPRequest(
                        req: innerReq,
                        snap: liveSnap,
                        upstreamScheme: "https",
                        targetHostPort: pinnedAuthority,
                        targetPath: innerPath,
                        viaMITM: true,
                        transport: tlsTransport,
                        state: state
                    )
                    if !keepGoing { break }
                }
                return .upgradedToMITM
            } catch {
                state.record(sessionId: sessionId, method: "CONNECT", host: normHost, decision: "blocked", reason: "MITM TLS setup failed")
                return .close
            }
        }

        // Pure passthrough CONNECT tunnel (zero TLS inspection; SSRF-checked before connect!)
        switch openUpstreamTCP(host: host, port: port, allowLoopback: explicitLoopback) {
        case .ssrfBlocked:
            state.record(sessionId: sessionId, method: "CONNECT", host: normHost, decision: "blocked", reason: "SSRF private/local IP blocked")
            sendHTTPError(transport: rawTransport, status: 403, title: "Forbidden", reasonHeader: "ssrf-blocked", body: "boo_box proxy: resolved private/local IP blocked\n")
            return .close
        case .failed:
            sendHTTPError(transport: rawTransport, status: 502, title: "Bad Gateway", reasonHeader: "connect-failed", body: "boo_box proxy: failed to connect to \(host):\(port)\n")
            return .close
        case .connected(let upFD):
            defer { close(upFD) }
            state.record(sessionId: sessionId, method: "CONNECT", host: normHost, decision: "allowed", reason: snap.egressMode)
            guard rawTransport.writeAll(Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8)) else { return .close }
            relayBidirectional(clientFD: clientFD, upstreamFD: upFD, initialClientBytes: leftover)
            leftover.removeAll(keepingCapacity: false)
            return .close
        }
    }

    // 2. Base-URL reverse proxy (`/upstream/<host>/...` or `/upstream-http/<localhost>/...`) or Forward HTTP
    let upstreamScheme: String
    let targetHostPort: String
    let targetPath: String

    if effectiveTarget.hasPrefix("/upstream/") || effectiveTarget.hasPrefix("/upstream-http/") {
        let isLocalHTTP = effectiveTarget.hasPrefix("/upstream-http/")
        let prefix = isLocalHTTP ? "/upstream-http/" : "/upstream/"
        let rest = String(effectiveTarget.dropFirst(prefix.count))
        let parts = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard let hostSeg = parts.first, !hostSeg.isEmpty else {
            sendHTTPError(transport: rawTransport, status: 400, title: "Bad Request", reasonHeader: "bad-upstream", body: "boo_box proxy: missing upstream host\n")
            return .close
        }
        targetHostPort = String(hostSeg)
        let norm = normalizeHost(targetHostPort)
        if isLocalHTTP && !isLoopbackHostname(norm) {
            sendHTTPError(transport: rawTransport, status: 403, title: "Forbidden", reasonHeader: "https-required", body: "boo_box proxy: /upstream-http/ is restricted to localhost\n")
            return .close
        }
        upstreamScheme = isLocalHTTP ? "http" : "https"
        targetPath = parts.count > 1 ? "/" + String(parts[1]) : "/"
    } else if effectiveTarget.lowercased().hasPrefix("http://") || effectiveTarget.lowercased().hasPrefix("https://"),
              let comps = URLComponents(string: effectiveTarget),
              let host = comps.host {
        upstreamScheme = (comps.scheme ?? "http").lowercased()
        if let port = comps.port {
            targetHostPort = "\(host):\(port)"
        } else {
            targetHostPort = host
        }
        var p = comps.percentEncodedPath
        if p.isEmpty { p = "/" }
        if let q = comps.percentEncodedQuery { p += "?\(q)" }
        targetPath = p
    } else {
        sendHTTPError(transport: rawTransport, status: 400, title: "Bad Request", reasonHeader: "unsupported-target", body: "boo_box proxy: expected absolute URL or /t/<token>/upstream/<host>/...\n")
        return .close
    }

    let keep = executeProxiedHTTPRequest(
        req: req,
        snap: snap,
        upstreamScheme: upstreamScheme,
        targetHostPort: targetHostPort,
        targetPath: targetPath,
        viaMITM: false,
        transport: rawTransport,
        state: state
    )
    return keep ? .keepAlive : .close
}

// MARK: - Host Control Unix Socket (`0600`)

private func startControlServer(
    socketPath: String,
    boundPort: UInt16,
    state: ProxyState,
    mitmManager: MITMManager?
) {
    let dir = (socketPath as NSString).deletingLastPathComponent
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    chmod(dir, 0o700)
    unlink(socketPath)

    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    let pathBytes = Array(socketPath.utf8)
    guard pathBytes.count < maxLen else { close(fd); return }
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        raw.copyBytes(from: pathBytes)
        raw[pathBytes.count] = 0
    }
    let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
    let bound = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
            bind(fd, sa, addrLen) == 0
        }
    }
    guard bound, listen(fd, 16) == 0 else { close(fd); return }
    chmod(socketPath, 0o600)

    DispatchQueue.global(qos: .userInitiated).async {
        while true {
            let clientFD = accept(fd, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            defer { close(clientFD) }
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 8192)
            while data.count < 2 * 1024 * 1024 {
                let n = Darwin.read(clientFD, &buf, buf.count)
                if n < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if n == 0 { break }
                data.append(buf, count: n)
                if buf[0..<n].contains(0x0A) { break }
            }

            guard let cmd = try? JSONDecoder().decode(ProxyConfigPayload.self, from: data) else {
                _ = writeAllFD(clientFD, data: Data("{\"ok\":false,\"error\":\"invalid_json\"}\n".utf8))
                continue
            }

            switch cmd.op {
            case "configure":
                state.updateConfig(
                    egressMode: cmd.egressMode,
                    allowedDomains: cmd.allowedDomains,
                    secrets: cmd.secrets,
                    selectiveMITMEnabled: cmd.selectiveMITMEnabled,
                    mitmHosts: cmd.mitmHosts
                )
                _ = writeAllFD(clientFD, data: Data("{\"ok\":true}\n".utf8))
            case "register_session":
                if let sid = cmd.sessionId, let tok = cmd.proxyToken {
                    state.registerSession(
                        sessionId: sid,
                        proxyToken: tok,
                        egressMode: cmd.egressMode,
                        extraAllowedDomains: cmd.extraAllowedDomains,
                        allowedSecretEnvVars: cmd.allowedSecretEnvVars,
                        blockLocalNetwork: cmd.blockLocalNetwork,
                        mitmHosts: cmd.sessionMitmHosts,
                        sessionSecrets: cmd.sessionSecrets
                    )
                }
                _ = writeAllFD(clientFD, data: Data("{\"ok\":true}\n".utf8))
            case "unregister_session":
                if let sid = cmd.sessionId {
                    state.unregisterSession(sessionId: sid)
                }
                _ = writeAllFD(clientFD, data: Data("{\"ok\":true}\n".utf8))
            case "events", "events_since":
                let evs = state.recentEvents(sinceSeq: cmd.sinceSeq ?? 0)
                if let encoded = try? JSONEncoder().encode(evs) {
                    var out = encoded
                    out.append(0x0A)
                    _ = writeAllFD(clientFD, data: out)
                } else {
                    _ = writeAllFD(clientFD, data: Data("[]\n".utf8))
                }
            case "clear_events":
                state.clearEvents()
                _ = writeAllFD(clientFD, data: Data("{\"ok\":true}\n".utf8))
            case "ping":
                var obj: [String: Any] = [
                    "ok": true,
                    "version": 2,
                    "port": Int(boundPort),
                ]
                if let mitm = mitmManager {
                    obj["caCertPath"] = mitm.caCertPath
                    obj["caBundlePath"] = mitm.caBundlePath
                    obj["caFingerprint"] = mitm.caFingerprintSHA256
                }
                if let json = try? JSONSerialization.data(withJSONObject: obj) {
                    var out = json
                    out.append(0x0A)
                    _ = writeAllFD(clientFD, data: out)
                } else {
                    _ = writeAllFD(clientFD, data: Data("{\"ok\":true,\"version\":2,\"port\":\(boundPort)}\n".utf8))
                }
            case "shutdown":
                _ = writeAllFD(clientFD, data: Data("{\"ok\":true}\n".utf8))
                close(clientFD)
                unlink(socketPath)
                exit(0)
            default:
                _ = writeAllFD(clientFD, data: Data("{\"ok\":false,\"error\":\"unknown_op\"}\n".utf8))
            }
        }
    }
}

// MARK: - Entry Point

signal(SIGPIPE, SIG_IGN)
signal(SIGHUP, SIG_IGN)
_ = setsid()

let cliArgs = Array(CommandLine.arguments.dropFirst())
var controlSocketPath = NSHomeDirectory() + "/boo_box/run/proxy-ctl.sock"
var requestedPort: UInt16 = 0
var vaultDirOverride: String? = nil

var idx = 0
while idx < cliArgs.count {
    switch cliArgs[idx] {
    case "--control-socket":
        if idx + 1 < cliArgs.count {
            idx += 1
            controlSocketPath = cliArgs[idx]
        }
    case "--port":
        if idx + 1 < cliArgs.count, let p = UInt16(cliArgs[idx + 1]) {
            idx += 1
            requestedPort = p
        }
    case "--vault-dir":
        if idx + 1 < cliArgs.count {
            idx += 1
            vaultDirOverride = cliArgs[idx]
        }
    default:
        break
    }
    idx += 1
}

let runDirPath = (controlSocketPath as NSString).deletingLastPathComponent
let rootDirPath = (runDirPath as NSString).deletingLastPathComponent
let vaultDirPath = vaultDirOverride ?? (rootDirPath as NSString).appendingPathComponent("vault")
let mitmManager = MITMManager(vaultDirPath: vaultDirPath, runDirPath: runDirPath)

let listenFD = socket(AF_INET, SOCK_STREAM, 0)
guard listenFD >= 0 else {
    fputs("boobox-proxy: socket() failed\n", stderr)
    exit(1)
}
var yes: Int32 = 1
setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

var bindAddr = sockaddr_in()
bindAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
bindAddr.sin_family = sa_family_t(AF_INET)
bindAddr.sin_port = requestedPort.bigEndian
bindAddr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

let bindOK = withUnsafePointer(to: &bindAddr) { ptr in
    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
        bind(listenFD, sa, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
    }
}
guard bindOK, listen(listenFD, 128) == 0 else {
    fputs("boobox-proxy: bind/listen on 127.0.0.1:\(requestedPort) failed (errno \(errno))\n", stderr)
    exit(1)
}

var actualAddr = sockaddr_in()
var actualLen = socklen_t(MemoryLayout<sockaddr_in>.size)
_ = withUnsafeMutablePointer(to: &actualAddr) { ptr in
    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
        getsockname(listenFD, sa, &actualLen)
    }
}
let boundPort = UInt16(bigEndian: actualAddr.sin_port)

let state = ProxyState()
startControlServer(socketPath: controlSocketPath, boundPort: boundPort, state: state, mitmManager: mitmManager)

// Announce bound port immediately for parent boo_box.app
print("BOOBOX_PROXY_PORT=\(boundPort)")
fflush(stdout)

let clientQueue = DispatchQueue(label: "dev.boo-box.proxy-clients", qos: .userInitiated, attributes: .concurrent)
while true {
    let clientFD = accept(listenFD, nil, nil)
    if clientFD < 0 {
        if errno == EINTR { continue }
        break
    }
    clientQueue.async {
        handleProxyClient(clientFD: clientFD, state: state, mitmManager: mitmManager)
    }
}
