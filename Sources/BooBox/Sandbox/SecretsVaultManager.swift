import Darwin
import Foundation
import Security

struct ProxyAuditEventItem: Codable, Identifiable, Equatable, Sendable {
    var id: String { "\(seq ?? 0)-\(timestamp)-\(sessionId)-\(host)-\(decision)" }
    let seq: UInt64?
    let timestamp: Double
    let sessionId: String
    let method: String
    let host: String
    let decision: String
    let reason: String

    var formattedTime: String {
        let d = Date(timeIntervalSince1970: timestamp)
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: d)
    }
}

/// Manages host-only secret storage (`~/boo_box/vault/secrets.json`, `0700`/`0600`, Seatbelt-denied,
/// Time Machine excluded + optional 1Password `op://`), the local Selective-MITM CA trust state,
/// and the `boobox-proxy` (v2) sidecar process.
///
/// Security invariants:
/// - Real secret bytes live ONLY in the Host Vault / 1Password / `boobox-proxy` host memory.
/// - Every sandbox (macOS Seatbelt and Private Linux VM) gets its own unique cryptographic
///   `proxyToken` AND unique per-session phantom tokens (`bbx_ph_...`), revoked on session close.
/// - Base-URL routes authenticate cryptographically via `/t/<proxyToken>/upstream/<host>/...`.
final class SecretsVaultManager: @unchecked Sendable {
    static let shared = SecretsVaultManager()

    private static let requiredProxyVersion = 2

    private let stateLock = NSLock()
    private var process: Process?
    private var adoptedExternalProxy = false
    private var boundPort: UInt16 = 0
    private var cachedCACertPath: String?
    private var cachedCABundlePath: String?
    private var cachedCAFingerprint: String?
    private var cachedKeychainCATrust: (value: Bool, checkedAt: CFAbsoluteTime)?
    /// Per-session unique phantom tokens: `sessionShortID -> [secretID: phantomToken]`.
    private var sessionPhantoms: [String: [UUID: String]] = [:]
    private var sessionProxyTokens: [String: String] = [:]
    /// Remembers registered sessions so live Settings changes re-sync every open session automatically.
    private var registeredSessions: [String: (overrides: SandboxOverrideConfig, isLinuxVM: Bool)] = [:]
    private var onePasswordCache: [String: String] = [:]
    private let controlSocketPath: String

    private init() {
        let runDir = BooBoxPaths.rootDirURL.appendingPathComponent("run", isDirectory: true).path
        try? FileManager.default.createDirectory(atPath: runDir, withIntermediateDirectories: true)
        chmod(runDir, 0o700)
        self.controlSocketPath = "\(runDir)/proxy-ctl.sock"
    }

    var currentProxyPort: UInt16? {
        stateLock.lock()
        let p = boundPort
        let alive = (process?.isRunning == true) || adoptedExternalProxy
        stateLock.unlock()
        return (alive && p > 0) ? p : nil
    }

    var isRunning: Bool {
        currentProxyPort != nil
    }

    var isOnePasswordAvailable: Bool {
        resolveOnePasswordBinary() != nil
    }

    var caCertPath: String {
        stateLock.lock()
        let p = cachedCACertPath
        stateLock.unlock()
        return p ?? BooBoxPaths.rootDirURL.appendingPathComponent("run/proxy-ca.crt").path
    }

    var caBundlePath: String {
        stateLock.lock()
        let p = cachedCABundlePath
        stateLock.unlock()
        return p ?? BooBoxPaths.rootDirURL.appendingPathComponent("run/ca-bundle.pem").path
    }

    var caFingerprintSHA256: String? {
        stateLock.lock()
        let fp = cachedCAFingerprint
        stateLock.unlock()
        return fp
    }

    // MARK: - Host-Only Vault Operations (~/boo_box/vault/secrets.json, 0700/0600, Seatbelt-denied)

    private var hostVaultDirURL: URL {
        BooBoxPaths.rootDirURL.appendingPathComponent("vault", isDirectory: true)
    }

    private var hostVaultFileURL: URL {
        hostVaultDirURL.appendingPathComponent("secrets.json")
    }

    private func readSecretsVaultLocked() -> [String: String] {
        guard let data = try? Data(contentsOf: hostVaultFileURL),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return map
    }

    private func writeSecretsVaultLocked(_ map: [String: String]) throws {
        try FileManager.default.createDirectory(at: hostVaultDirURL, withIntermediateDirectories: true)
        chmod(hostVaultDirURL.path, 0o700)
        var dirURL = hostVaultDirURL
        var dirRes = URLResourceValues()
        dirRes.isExcludedFromBackup = true
        try? dirURL.setResourceValues(dirRes)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(map)
        try data.write(to: hostVaultFileURL, options: .atomic)
        chmod(hostVaultFileURL.path, 0o600)

        var fileURL = hostVaultFileURL
        var fileRes = URLResourceValues()
        fileRes.isExcludedFromBackup = true
        try? fileURL.setResourceValues(fileRes)
    }

    func saveKeychainSecret(_ value: String, for secretID: UUID) throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        var map = readSecretsVaultLocked()
        map[secretID.uuidString] = value
        try writeSecretsVaultLocked(map)
    }

    func readKeychainSecret(for secretID: UUID) -> String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        let val = readSecretsVaultLocked()[secretID.uuidString]
        return (val?.isEmpty == false) ? val : nil
    }

    func hasKeychainSecret(for secretID: UUID) -> Bool {
        readKeychainSecret(for: secretID) != nil
    }

    func deleteKeychainSecret(for secretID: UUID) {
        stateLock.lock()
        defer { stateLock.unlock() }
        var map = readSecretsVaultLocked()
        guard map.removeValue(forKey: secretID.uuidString) != nil else { return }
        try? writeSecretsVaultLocked(map)
    }

    // MARK: - Opt-In Login Keychain CA Trust (for macOS Go & Native CLIs like gh, fly, stripe)

    /// Fast, prompt-free check for whether `proxy-ca.crt` is currently trusted in the user's Login Keychain.
    func isLocalCATrustedInKeychain(forceRefresh: Bool = false) -> Bool {
        let certPath = caCertPath
        guard FileManager.default.fileExists(atPath: certPath) else { return false }

        let now = CFAbsoluteTimeGetCurrent()
        stateLock.lock()
        if !forceRefresh, let cached = cachedKeychainCATrust, (now - cached.checkedAt) < 10.0 {
            stateLock.unlock()
            return cached.value
        }
        stateLock.unlock()

        // `security verify-cert -c <ca.crt> -p ssl` returns 0 if and only if macOS Security.framework trusts the CA
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["verify-cert", "-c", certPath, "-p", "ssl"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        var trusted = false
        do {
            try proc.run()
            proc.waitUntilExit()
            trusted = (proc.terminationStatus == 0)
        } catch {
            trusted = false
        }

        stateLock.lock()
        cachedKeychainCATrust = (trusted, now)
        stateLock.unlock()
        return trusted
    }

    /// Prompts Touch ID / macOS login password once (no `sudo`) to trust `proxy-ca.crt` in the user's Login Keychain,
    /// unlocking Selective MITM phantom tokens for macOS Go & Swift CLIs (`gh`, `fly`, `stripe`, `supabase`, `kubectl`).
    func trustLocalCAInLoginKeychain() throws {
        _ = startIfNeeded()
        let certPath = caCertPath
        guard FileManager.default.fileExists(atPath: certPath) else {
            throw NSError(domain: "BooBox.ProxyCA", code: -1, userInfo: [NSLocalizedDescriptionKey: "Local proxy CA certificate not found. Start boobox-proxy first."])
        }
        let loginKeychain = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Keychains/login.keychain-db")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["add-trusted-cert", "-r", "trustRoot", "-k", loginKeychain, certPath]
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let errText = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "BooBox.ProxyCA", code: Int(proc.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: errText.isEmpty ? "Trusting local proxy CA was cancelled or failed." : errText,
            ])
        }
        stateLock.lock()
        cachedKeychainCATrust = (true, CFAbsoluteTimeGetCurrent())
        stateLock.unlock()
        syncPolicyToProxy()
    }

    /// Removes `proxy-ca.crt` from the user's Login Keychain trust settings and deletes the cert entry.
    func removeLocalCAFromLoginKeychain() throws {
        let certPath = caCertPath
        let loginKeychain = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Keychains/login.keychain-db")
        if FileManager.default.fileExists(atPath: certPath) {
            let p1 = Process()
            p1.executableURL = URL(fileURLWithPath: "/usr/bin/security")
            p1.arguments = ["remove-trusted-cert", certPath]
            p1.standardOutput = FileHandle.nullDevice
            p1.standardError = FileHandle.nullDevice
            try? p1.run()
            p1.waitUntilExit()
        }
        if let fp = caFingerprintSHA256, !fp.isEmpty {
            let p2 = Process()
            p2.executableURL = URL(fileURLWithPath: "/usr/bin/security")
            p2.arguments = ["delete-certificate", "-Z", fp, loginKeychain]
            p2.standardOutput = FileHandle.nullDevice
            p2.standardError = FileHandle.nullDevice
            try? p2.run()
            p2.waitUntilExit()
        }
        stateLock.lock()
        cachedKeychainCATrust = (false, CFAbsoluteTimeGetCurrent())
        stateLock.unlock()
        syncPolicyToProxy()
    }

    // MARK: - 1Password Resolution

    private func resolveOnePasswordBinary() -> String? {
        for p in ["/opt/homebrew/bin/op", "/usr/local/bin/op", "/usr/bin/op"] {
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    private func resolveOnePasswordValue(_ ref: String) -> String? {
        let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("op://") else { return nil }

        stateLock.lock()
        if let cached = onePasswordCache[trimmed] {
            stateLock.unlock()
            return cached
        }
        stateLock.unlock()

        guard let opBin = resolveOnePasswordBinary() else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: opBin)
        proc.arguments = ["read", "--no-newline", trimmed]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0,
                  let val = String(data: data, encoding: .utf8), !val.isEmpty else {
                return nil
            }
            stateLock.lock()
            onePasswordCache[trimmed] = val
            stateLock.unlock()
            return val
        } catch {
            return nil
        }
    }

    func clearOnePasswordCache() {
        stateLock.lock()
        onePasswordCache.removeAll()
        stateLock.unlock()
    }

    private func resolveSecretValue(_ entry: VaultSecretEntry) -> String? {
        switch entry.source {
        case .keychain:
            return readKeychainSecret(for: entry.id)
        case .onePassword:
            return resolveOnePasswordValue(entry.onePasswordRef)
        }
    }

    // MARK: - Sidecar Lifecycle (`boobox-proxy` v2)

    private func resolveProxyBinaryURL() -> URL? {
        let fm = FileManager.default
        let candidates: [URL?] = [
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("boobox-proxy"),
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(".build/release/boobox-proxy"),
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(".build/debug/boobox-proxy"),
        ]
        for case let url? in candidates {
            if fm.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    @discardableResult
    func startIfNeeded() -> UInt16? {
        let cfg = BooBoxConfigManager.currentSnapshot().secretsNetwork
        guard cfg.proxyEnabled else {
            stop()
            return nil
        }
        if let existing = currentProxyPort {
            return existing
        }

        // Re-adopt an already-running v2 `boobox-proxy`; cleanly upgrade any older v1 proxy
        if let info = pingExistingProxy() {
            if info.version >= Self.requiredProxyVersion {
                stateLock.lock()
                self.adoptedExternalProxy = true
                self.boundPort = info.port
                self.cachedCACertPath = info.caCertPath
                self.cachedCABundlePath = info.caBundlePath
                self.cachedCAFingerprint = info.caFingerprint
                stateLock.unlock()
                syncPolicyToProxy(blocking: true)
                return info.port
            } else {
                // Upgrade stale v1 proxy cleanly
                if let req = try? JSONSerialization.data(withJSONObject: ["op": "shutdown"]) {
                    _ = sendControlCommand(req)
                }
                usleep(120_000)
                unlink(controlSocketPath)
            }
        }

        guard let binURL = resolveProxyBinaryURL() else {
            return nil
        }
        let proc = Process()
        proc.executableURL = binURL
        proc.arguments = [
            "--control-socket", controlSocketPath,
            "--vault-dir", hostVaultDirURL.path,
            "--port", "0",
        ]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return nil
        }

        let readFD = outPipe.fileHandleForReading.fileDescriptor
        var lineData = Data()
        var byte: UInt8 = 0
        let deadline = CFAbsoluteTimeGetCurrent() + 3.0
        var fds = pollfd(fd: readFD, events: Int16(POLLIN), revents: 0)
        while CFAbsoluteTimeGetCurrent() < deadline && lineData.count < 128 {
            let ready = poll(&fds, 1, 100)
            if ready > 0 {
                let n = Darwin.read(readFD, &byte, 1)
                if n <= 0 { break }
                if byte == 0x0A { break }
                lineData.append(byte)
            } else if !proc.isRunning {
                break
            }
        }

        guard let line = String(data: lineData, encoding: .utf8),
              line.hasPrefix("BOOBOX_PROXY_PORT="),
              let port = UInt16(line.dropFirst("BOOBOX_PROXY_PORT=".count).trimmingCharacters(in: .whitespacesAndNewlines)),
              port > 0 else {
            proc.terminate()
            return nil
        }

        DispatchQueue.global(qos: .background).async {
            _ = outPipe.fileHandleForReading.readDataToEndOfFile()
        }

        // Wait briefly for control socket and fetch CA metadata via `ping`
        var pingInfo: (port: UInt16, version: Int, caCertPath: String?, caBundlePath: String?, caFingerprint: String?)? = nil
        for _ in 0..<20 {
            if let info = pingExistingProxy() {
                pingInfo = info
                break
            }
            usleep(25_000)
        }

        stateLock.lock()
        self.process?.terminate()
        self.process = proc
        self.adoptedExternalProxy = false
        self.boundPort = port
        self.cachedCACertPath = pingInfo?.caCertPath ?? BooBoxPaths.rootDirURL.appendingPathComponent("run/proxy-ca.crt").path
        self.cachedCABundlePath = pingInfo?.caBundlePath ?? BooBoxPaths.rootDirURL.appendingPathComponent("run/ca-bundle.pem").path
        self.cachedCAFingerprint = pingInfo?.caFingerprint
        stateLock.unlock()

        syncPolicyToProxy(blocking: true)
        return port
    }

    private func pingExistingProxy() -> (port: UInt16, version: Int, caCertPath: String?, caBundlePath: String?, caFingerprint: String?)? {
        guard let req = try? JSONSerialization.data(withJSONObject: ["op": "ping"]),
              let resp = sendControlCommand(req),
              let obj = try? JSONSerialization.jsonObject(with: resp) as? [String: Any],
              (obj["ok"] as? Bool) == true,
              let portNum = obj["port"] as? Int,
              portNum > 0 && portNum <= Int(UInt16.max) else {
            return nil
        }
        let version = obj["version"] as? Int ?? 1
        return (
            UInt16(portNum),
            version,
            obj["caCertPath"] as? String,
            obj["caBundlePath"] as? String,
            obj["caFingerprint"] as? String
        )
    }

    func stop() {
        stateLock.lock()
        let proc = self.process
        let wasAdopted = self.adoptedExternalProxy
        self.process = nil
        self.adoptedExternalProxy = false
        self.boundPort = 0
        stateLock.unlock()

        if let proc, proc.isRunning {
            proc.terminate()
        } else if wasAdopted, let req = try? JSONSerialization.data(withJSONObject: ["op": "shutdown"]) {
            _ = sendControlCommand(req)
        }
        unlink(controlSocketPath)
    }

    // MARK: - Policy & Per-Session Secret Sync to Sidecar

    /// Unique per-session phantom token (`bbx_ph_<32hex>`), revoked automatically when `sessionShortID` unregisters.
    func phantomToken(for sessionShortID: String, secretID: UUID) -> String {
        stateLock.lock()
        defer { stateLock.unlock() }
        if let existing = sessionPhantoms[sessionShortID]?[secretID] {
            return existing
        }
        let token = "bbx_ph_" + Self.randomHex(bytes: 16)
        var map = sessionPhantoms[sessionShortID] ?? [:]
        map[secretID] = token
        sessionPhantoms[sessionShortID] = map
        return token
    }

    private func sessionProxyToken(for sessionShortID: String) -> String {
        stateLock.lock()
        defer { stateLock.unlock() }
        if let existing = sessionProxyTokens[sessionShortID] {
            return existing
        }
        let tok = Self.randomHex(bytes: 16)
        sessionProxyTokens[sessionShortID] = tok
        return tok
    }

    private static func randomHex(bytes count: Int) -> String {
        var raw = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &raw)
        return raw.map { String(format: "%02x", $0) }.joined()
    }

    /// Computes which secret-bound hosts are safe to Selective-MITM for this environment.
    /// - Private Linux VMs ALWAYS trust `/etc/ssl/certs/ca-certificates.crt` (including Go CLIs), so all secret hosts qualify.
    /// - macOS Sandboxes include Go-CLI hosts (`api.github.com`, `api.fly.io`, `api.stripe.com`, …) only once Login Keychain CA is trusted.
    func mitmEligibleHosts(for secrets: [VaultSecretEntry], isLinuxVM: Bool, keychainCATrusted: Bool) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for entry in secrets where entry.enabled {
            guard resolveSecretValue(entry) != nil else { continue }
            for raw in entry.allowedHosts {
                let h = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !h.isEmpty else { continue }
                if !isLinuxVM && !keychainCATrusted && SecretsNetworkConfig.macOSGoCLIHosts.contains(h) {
                    continue
                }
                if seen.insert(h).inserted {
                    out.append(h)
                }
            }
        }
        return out
    }

    private func buildSessionSecretSpecs(
        for sessionShortID: String,
        secrets: [VaultSecretEntry]
    ) -> [[String: Any]] {
        var specs: [[String: Any]] = []
        for entry in secrets where entry.enabled {
            let envName = entry.envVar.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !envName.isEmpty, !entry.allowedHosts.isEmpty else { continue }
            guard let realVal = resolveSecretValue(entry), !realVal.isEmpty else { continue }
            let phantom = phantomToken(for: sessionShortID, secretID: entry.id)
            specs.append([
                "envVar": envName,
                "phantomToken": phantom,
                "realValue": realVal,
                "allowedHosts": entry.allowedHosts,
            ])
        }
        return specs
    }

    func syncPolicyToProxy(blocking: Bool = false) {
        let snapshot = BooBoxConfigManager.currentSnapshot()
        let cfg = snapshot.secretsNetwork
        if !cfg.proxyEnabled {
            stop()
            return
        }
        let work: @Sendable () -> Void = { [self] in
            if currentProxyPort == nil {
                _ = startIfNeeded()
                return
            }
            let kcTrusted = isLocalCATrustedInKeychain()
            let globalMitm = cfg.selectiveMITMEnabled
                ? mitmEligibleHosts(for: cfg.secrets, isLinuxVM: false, keychainCATrusted: kcTrusted)
                : []

            let payload: [String: Any] = [
                "op": "configure",
                "egressMode": cfg.egressMode.rawValue,
                "allowedDomains": cfg.effectiveAllowlistDomains,
                "selectiveMITMEnabled": cfg.selectiveMITMEnabled,
                "mitmHosts": globalMitm,
                "secrets": [[String: Any]](), // Per-session unique phantoms are registered per session below
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload) {
                _ = sendControlCommand(data)
            }

            // Re-sync every currently registered live session so new secrets / MITM / Keychain CA changes apply live!
            stateLock.lock()
            let sessionsCopy = registeredSessions
            stateLock.unlock()
            for (sid, info) in sessionsCopy {
                pushSessionRegistration(
                    for: sid,
                    overrides: info.overrides,
                    isLinuxVM: info.isLinuxVM,
                    keychainCATrusted: kcTrusted
                )
            }
        }

        if blocking {
            work()
        } else {
            DispatchQueue.global(qos: .userInitiated).async(execute: work)
        }
    }

    private func pushSessionRegistration(
        for sessionShortID: String,
        overrides: SandboxOverrideConfig,
        isLinuxVM: Bool,
        keychainCATrusted: Bool
    ) {
        let globalCfg = BooBoxConfigManager.currentSnapshot()
        let effectiveCfg = globalCfg.applying(overrides: overrides)
        let pTok = sessionProxyToken(for: sessionShortID)

        let sessionSpecs = buildSessionSecretSpecs(
            for: sessionShortID,
            secrets: effectiveCfg.secretsNetwork.secrets
        )
        let mitmHosts = effectiveCfg.secretsNetwork.selectiveMITMEnabled
            ? mitmEligibleHosts(
                for: effectiveCfg.secretsNetwork.secrets,
                isLinuxVM: isLinuxVM,
                keychainCATrusted: keychainCATrusted
            )
            : []

        var payload: [String: Any] = [
            "op": "register_session",
            "sessionId": sessionShortID,
            "proxyToken": pTok,
            "blockLocalNetwork": isLinuxVM ? true : effectiveCfg.sandboxAccess.blockLocalNetwork,
            "sessionMitmHosts": mitmHosts,
            "sessionSecrets": sessionSpecs,
        ]
        if let mode = overrides.egressMode {
            payload["egressMode"] = mode.rawValue
        }
        if !overrides.extraAllowedDomains.isEmpty {
            payload["extraAllowedDomains"] = overrides.extraAllowedDomains
        }
        switch overrides.secretAccessMode {
        case .inheritGlobal:
            break
        case .none:
            payload["allowedSecretEnvVars"] = [String]()
        case .custom:
            let idSet = Set(overrides.allowedSecretIDs)
            let envNames = globalCfg.secretsNetwork.secrets
                .filter { $0.enabled && idSet.contains($0.id) }
                .map { $0.envVar.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            payload["allowedSecretEnvVars"] = envNames
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        _ = sendControlCommand(data)
    }

    /// Pushes per-session network/secret overrides to `boobox-proxy` immediately (works on live sessions!).
    func updateSessionPolicy(
        for sessionShortID: String,
        overrides: SandboxOverrideConfig,
        isLinuxVM: Bool = false,
        blocking: Bool = false
    ) {
        let globalCfg = BooBoxConfigManager.currentSnapshot()
        guard globalCfg.secretsNetwork.proxyEnabled, startIfNeeded() != nil else { return }

        stateLock.lock()
        registeredSessions[sessionShortID] = (overrides, isLinuxVM)
        stateLock.unlock()

        let work: @Sendable () -> Void = { [self] in
            let kcTrusted = isLinuxVM ? true : isLocalCATrustedInKeychain()
            pushSessionRegistration(
                for: sessionShortID,
                overrides: overrides,
                isLinuxVM: isLinuxVM,
                keychainCATrusted: kcTrusted
            )
        }
        if blocking {
            work()
        } else {
            DispatchQueue.global(qos: .userInitiated).async(execute: work)
        }
    }

    private func activeVaultSecrets(in cfg: SecretsNetworkConfig) -> [VaultSecretEntry] {
        cfg.secrets.filter { entry in
            guard entry.enabled, !entry.envVar.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            switch entry.source {
            case .keychain: return hasKeychainSecret(for: entry.id)
            case .onePassword: return entry.onePasswordRef.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("op://")
            }
        }
    }

    /// Computes sandbox-safe environment variables (`HTTP_PROXY`, `HTTPS_PROXY`, CA env vars, unique
    /// per-session phantom tokens, and authenticated `/t/<token>/upstream/...` Base-URL endpoints).
    /// Real secret values NEVER enter sandboxes.
    func sandboxEnvironment(
        for sessionShortID: String,
        overrides: SandboxOverrideConfig = .default,
        caDir: URL? = nil
    ) -> (env: [String: String], proxyPort: UInt16?, phantomEnvVars: Set<String>) {
        let effectiveCfg = BooBoxConfigManager.currentSnapshot().applying(overrides: overrides)
        let cfg = effectiveCfg.secretsNetwork
        guard cfg.proxyEnabled else { return ([:], nil, []) }
        guard let port = startIfNeeded() else { return ([:], nil, []) }

        updateSessionPolicy(for: sessionShortID, overrides: overrides, isLinuxVM: false, blocking: true)

        let pTok = sessionProxyToken(for: sessionShortID)
        var env: [String: String] = [:]
        var phantomVars = Set<String>()
        let activeSecrets = activeVaultSecrets(in: cfg)
        let kcTrusted = isLocalCATrustedInKeychain()

        let proxyURL = "http://\(sessionShortID):\(pTok)@127.0.0.1:\(port)"
        if cfg.egressMode != .full || cfg.strictProxyRouting || !activeSecrets.isEmpty {
            env["HTTP_PROXY"] = proxyURL
            env["http_proxy"] = proxyURL
            env["HTTPS_PROXY"] = proxyURL
            env["https_proxy"] = proxyURL
            env["NO_PROXY"] = "localhost,127.0.0.1,::1"
            env["no_proxy"] = "localhost,127.0.0.1,::1"
            env["BOOBOX_EGRESS_MODE"] = cfg.egressMode.rawValue
        }

        // Stage public CA certs inside the sandbox's own `$HOME/.boobox-ca/` (0555/0444) so:
        // 1. Even already-open persistent `booboxd` tabs with older Seatbelt profiles can read them immediately.
        // 2. Host `~/boo_box/run/` stays 100% hidden from sandboxes.
        if cfg.selectiveMITMEnabled && !activeSecrets.isEmpty {
            let (effectiveBundle, effectiveCA) = stagePublicCAFilesIfNeeded(into: caDir)
            if let effectiveBundle {
                env["SSL_CERT_FILE"] = effectiveBundle
                env["CURL_CA_BUNDLE"] = effectiveBundle
                env["REQUESTS_CA_BUNDLE"] = effectiveBundle
                env["GIT_SSL_CAINFO"] = effectiveBundle
                env["BUN_TLS_CA_FILE"] = effectiveBundle
                env["CARGO_HTTP_CAINFO"] = effectiveBundle
                env["NPM_CONFIG_CAFILE"] = effectiveBundle
            }
            if let effectiveCA {
                env["NODE_EXTRA_CA_CERTS"] = effectiveCA
                env["DENO_CERT"] = effectiveCA
            }
        }
        for entry in activeSecrets {
            let envName = entry.envVar.trimmingCharacters(in: .whitespacesAndNewlines)
            let phantom = phantomToken(for: sessionShortID, secretID: entry.id)

            // Skip injecting phantom for a Go-CLI-only secret on macOS if user has not trusted Login Keychain CA
            // and there is no Base-URL fallback (except GH_TOKEN / GITHUB_TOKEN where `git` still benefits via github.com!).
            let isGitHub = (envName == "GH_TOKEN" || envName == "GITHUB_TOKEN")
            let allGoOnly = !entry.allowedHosts.isEmpty && entry.allowedHosts.allSatisfy {
                SecretsNetworkConfig.macOSGoCLIHosts.contains($0.lowercased())
            }
            if !kcTrusted && allGoOnly && entry.baseURLVar.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isGitHub {
                continue
            }

            env[envName] = phantom
            phantomVars.insert(envName)
            if envName == "GH_TOKEN" {
                env["GITHUB_TOKEN"] = phantom
                env["GITHUB_PERSONAL_ACCESS_TOKEN"] = phantom
                phantomVars.insert("GITHUB_TOKEN")
                phantomVars.insert("GITHUB_PERSONAL_ACCESS_TOKEN")
            } else if envName == "GITHUB_TOKEN" {
                env["GH_TOKEN"] = phantom
                phantomVars.insert("GH_TOKEN")
            }

            let baseVar = entry.baseURLVar.trimmingCharacters(in: .whitespacesAndNewlines)
            if !baseVar.isEmpty, let primaryHost = entry.primaryHost {
                let rawPrefix = entry.baseURLPathPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanPrefix = rawPrefix.isEmpty ? "" : (rawPrefix.hasPrefix("/") ? rawPrefix : "/\(rawPrefix)")
                let routePrefix = (primaryHost == "127.0.0.1" || primaryHost == "localhost") ? "upstream-http" : "upstream"
                env[baseVar] = "http://127.0.0.1:\(port)/t/\(pTok)/\(routePrefix)/\(primaryHost)\(cleanPrefix)"
            }
        }

        return (env, port, phantomVars)
    }

    /// Copies public `proxy-ca.crt` and `ca-bundle.pem` into `caDir` (inside the sandbox's own `$HOME/.boobox-ca/`),
    /// skipping rewrites when size & mtime already match so repeated env syncs are ~0.05 ms.
    private func stagePublicCAFilesIfNeeded(into caDir: URL?) -> (bundlePath: String?, caPath: String?) {
        let fm = FileManager.default
        let srcBundle = caBundlePath
        let srcCA = caCertPath
        let hasBundle = fm.fileExists(atPath: srcBundle)
        let hasCA = fm.fileExists(atPath: srcCA)

        guard let caDir else {
            return (hasBundle ? srcBundle : nil, hasCA ? srcCA : nil)
        }

        func syncFile(src: String, dstName: String) -> String? {
            guard fm.fileExists(atPath: src) else { return nil }
            try? fm.createDirectory(at: caDir, withIntermediateDirectories: true)
            chmod(caDir.path, 0o755)
            let dstURL = caDir.appendingPathComponent(dstName)
            let srcAttrs = try? fm.attributesOfItem(atPath: src)
            let dstAttrs = try? fm.attributesOfItem(atPath: dstURL.path)
            let sameSize = (srcAttrs?[.size] as? NSNumber) == (dstAttrs?[.size] as? NSNumber)
            let sameDate = (srcAttrs?[.modificationDate] as? Date) == (dstAttrs?[.modificationDate] as? Date)
            if !(sameSize && sameDate && dstAttrs != nil) {
                chmod(dstURL.path, 0o644)
                if let data = try? Data(contentsOf: URL(fileURLWithPath: src)) {
                    try? data.write(to: dstURL, options: .atomic)
                    if let mdate = srcAttrs?[.modificationDate] as? Date {
                        try? fm.setAttributes([.modificationDate: mdate], ofItemAtPath: dstURL.path)
                    }
                }
            }
            chmod(dstURL.path, 0o444)
            return fm.fileExists(atPath: dstURL.path) ? dstURL.path : nil
        }

        let outBundle = syncFile(src: srcBundle, dstName: "ca-bundle.pem")
        let outCA = syncFile(src: srcCA, dstName: "proxy-ca.crt")
        chmod(caDir.path, 0o555)
        return (outBundle, outCA)
    }

    /// Computes Private Linux MicroVM proxy environment routed over `vsock:5125` (`127.0.0.1:18080` inside guest).
    /// Because Linux Go/Node/Bun/Python/git/curl all trust `/etc/ssl/certs/ca-certificates.crt`, ALL active Vault
    /// secrets (including `GH_TOKEN`, `NPM_TOKEN`, `FLY_API_TOKEN`, `STRIPE_API_KEY`, LLM keys) work with zero Keychain prompts!
    func vmProxyEnvironment(
        for vmSessionID: String,
        overrides: SandboxOverrideConfig = .default,
        guestProxyPort: UInt16 = 18080
    ) -> (env: [String: String], hostProxyPort: UInt16, caCertPEM: String?)? {
        let effectiveCfg = BooBoxConfigManager.currentSnapshot().applying(overrides: overrides)
        let cfg = effectiveCfg.secretsNetwork
        guard cfg.proxyEnabled, effectiveCfg.privateVM.useHostProxy else { return nil }
        guard let hostPort = startIfNeeded() else { return nil }

        updateSessionPolicy(for: vmSessionID, overrides: overrides, isLinuxVM: true, blocking: true)

        let pTok = sessionProxyToken(for: vmSessionID)
        let proxyURL = "http://\(vmSessionID):\(pTok)@127.0.0.1:\(guestProxyPort)"
        var env: [String: String] = [
            "HTTP_PROXY": proxyURL,
            "http_proxy": proxyURL,
            "HTTPS_PROXY": proxyURL,
            "https_proxy": proxyURL,
            "NO_PROXY": "localhost,127.0.0.1,::1",
            "no_proxy": "localhost,127.0.0.1,::1",
            "BOOBOX_EGRESS_MODE": cfg.egressMode.rawValue,
            "SSL_CERT_FILE": "/etc/ssl/certs/ca-certificates.crt",
            "CURL_CA_BUNDLE": "/etc/ssl/certs/ca-certificates.crt",
            "REQUESTS_CA_BUNDLE": "/etc/ssl/certs/ca-certificates.crt",
            "GIT_SSL_CAINFO": "/etc/ssl/certs/ca-certificates.crt",
            "NODE_EXTRA_CA_CERTS": "/usr/local/share/ca-certificates/boobox-proxy.crt",
            "BUN_TLS_CA_FILE": "/etc/ssl/certs/ca-certificates.crt",
            "NPM_CONFIG_CAFILE": "/etc/ssl/certs/ca-certificates.crt",
        ]

        for entry in activeVaultSecrets(in: cfg) {
            let envName = entry.envVar.trimmingCharacters(in: .whitespacesAndNewlines)
            let phantom = phantomToken(for: vmSessionID, secretID: entry.id)
            env[envName] = phantom
            if envName == "GH_TOKEN" {
                env["GITHUB_TOKEN"] = phantom
            } else if envName == "GITHUB_TOKEN" {
                env["GH_TOKEN"] = phantom
            }
            let baseVar = entry.baseURLVar.trimmingCharacters(in: .whitespacesAndNewlines)
            if !baseVar.isEmpty, let primaryHost = entry.primaryHost {
                let rawPrefix = entry.baseURLPathPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanPrefix = rawPrefix.isEmpty ? "" : (rawPrefix.hasPrefix("/") ? rawPrefix : "/\(rawPrefix)")
                let routePrefix = (primaryHost == "127.0.0.1" || primaryHost == "localhost") ? "upstream-http" : "upstream"
                env[baseVar] = "http://127.0.0.1:\(guestProxyPort)/t/\(pTok)/\(routePrefix)/\(primaryHost)\(cleanPrefix)"
            }
        }

        let caPEM = try? String(contentsOfFile: caCertPath, encoding: .utf8)
        return (env, hostPort, caPEM)
    }

    func unregisterSession(_ sessionShortID: String) {
        stateLock.lock()
        sessionProxyTokens.removeValue(forKey: sessionShortID)
        sessionPhantoms.removeValue(forKey: sessionShortID)
        registeredSessions.removeValue(forKey: sessionShortID)
        stateLock.unlock()
        guard currentProxyPort != nil else { return }
        if let data = try? JSONSerialization.data(withJSONObject: ["op": "unregister_session", "sessionId": sessionShortID]) {
            DispatchQueue.global(qos: .utility).async { [self] in
                _ = sendControlCommand(data)
            }
        }
    }

    // MARK: - Live Audit Events

    func fetchAuditEvents(completion: @escaping @MainActor @Sendable ([ProxyAuditEventItem]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            guard currentProxyPort != nil,
                  let req = try? JSONSerialization.data(withJSONObject: ["op": "events"]),
                  let resp = sendControlCommand(req),
                  let parsed = try? JSONDecoder().decode([ProxyAuditEventItem].self, from: resp) else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            DispatchQueue.main.async { completion(parsed.reversed()) }
        }
    }

    func fetchAuditEventsSince(_ sinceSeq: UInt64, completion: @escaping @MainActor @Sendable ([ProxyAuditEventItem]) -> Void) {
        DispatchQueue.global(qos: .utility).async { [self] in
            guard currentProxyPort != nil,
                  let req = try? JSONSerialization.data(withJSONObject: ["op": "events_since", "sinceSeq": sinceSeq]),
                  let resp = sendControlCommand(req),
                  let parsed = try? JSONDecoder().decode([ProxyAuditEventItem].self, from: resp) else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            DispatchQueue.main.async { completion(parsed) }
        }
    }

    func clearAuditEvents(completion: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            if currentProxyPort != nil,
               let req = try? JSONSerialization.data(withJSONObject: ["op": "clear_events"]) {
                _ = sendControlCommand(req)
            }
            DispatchQueue.main.async { completion() }
        }
    }

    // MARK: - Control Unix Socket Client

    private func sendControlCommand(_ json: Data) -> Data? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let bytes = Array(controlSocketPath.utf8)
        guard bytes.count < maxLen else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let ok = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, addrLen) == 0
            }
        }
        guard ok else { return nil }

        var msg = json
        if msg.last != 0x0A { msg.append(0x0A) }
        let wrote = msg.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var off = 0
            while off < msg.count {
                let n = Darwin.write(fd, base.advanced(by: off), msg.count - off)
                if n <= 0 { return false }
                off += n
            }
            return true
        }
        guard wrote else { return nil }
        shutdown(fd, SHUT_WR)

        var reply = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        while reply.count < 2 * 1024 * 1024 {
            let n = Darwin.read(fd, &buf, buf.count)
            if n <= 0 { break }
            reply.append(buf, count: n)
        }
        return reply
    }
}
