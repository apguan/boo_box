import Foundation

struct DiscoveredHostCredential: Identifiable, Equatable, Sendable {
    var id: String { envVar }
    let label: String
    let envVar: String
    let sourceDescription: String
    let allowedHosts: [String]
    let baseURLVar: String
    let baseURLPathPrefix: String
    let maskedPreview: String
    let alreadyInVault: Bool
    let usesGoCLIOnMac: Bool
    /// Real secret value kept strictly in host memory for import into `~/boo_box/vault/secrets.json`.
    let rawValue: String
}

/// Scans existing developer credentials on the host Mac (shell profile env vars, `gh`, `~/.npmrc`,
/// Vercel, Fly.io, Stripe, Cloudflare, and legacy Connections Vault) so first-time setup can import
/// everything into the Seatbelt-denied Host Vault sidecar in 1 click — with zero manual copy-paste.
final class HostCredentialImporter: @unchecked Sendable {
    static let shared = HostCredentialImporter()

    private struct Spec {
        let label: String
        let envVar: String
        let altEnvVars: [String]
        let allowedHosts: [String]
        let baseURLVar: String
        let baseURLPathPrefix: String
        let usesGoCLIOnMac: Bool
    }

    private static let specs: [Spec] = [
        Spec(label: "Anthropic", envVar: "ANTHROPIC_API_KEY", altEnvVars: [], allowedHosts: ["api.anthropic.com"], baseURLVar: "ANTHROPIC_BASE_URL", baseURLPathPrefix: "", usesGoCLIOnMac: false),
        Spec(label: "OpenAI", envVar: "OPENAI_API_KEY", altEnvVars: [], allowedHosts: ["api.openai.com"], baseURLVar: "OPENAI_BASE_URL", baseURLPathPrefix: "/v1", usesGoCLIOnMac: false),
        Spec(label: "OpenRouter", envVar: "OPENROUTER_API_KEY", altEnvVars: [], allowedHosts: ["openrouter.ai"], baseURLVar: "OPENROUTER_BASE_URL", baseURLPathPrefix: "/api/v1", usesGoCLIOnMac: false),
        Spec(label: "Gemini", envVar: "GEMINI_API_KEY", altEnvVars: ["GOOGLE_API_KEY"], allowedHosts: ["generativelanguage.googleapis.com"], baseURLVar: "GOOGLE_GEMINI_BASE_URL", baseURLPathPrefix: "", usesGoCLIOnMac: false),
        Spec(label: "xAI", envVar: "XAI_API_KEY", altEnvVars: [], allowedHosts: ["api.x.ai"], baseURLVar: "XAI_BASE_URL", baseURLPathPrefix: "/v1", usesGoCLIOnMac: false),
        Spec(label: "Groq", envVar: "GROQ_API_KEY", altEnvVars: [], allowedHosts: ["api.groq.com"], baseURLVar: "GROQ_BASE_URL", baseURLPathPrefix: "/openai/v1", usesGoCLIOnMac: false),
        Spec(label: "Mistral", envVar: "MISTRAL_API_KEY", altEnvVars: [], allowedHosts: ["api.mistral.ai"], baseURLVar: "MISTRAL_BASE_URL", baseURLPathPrefix: "/v1", usesGoCLIOnMac: false),
        Spec(label: "GitHub", envVar: "GH_TOKEN", altEnvVars: ["GITHUB_TOKEN", "GITHUB_PERSONAL_ACCESS_TOKEN"], allowedHosts: ["github.com", "api.github.com"], baseURLVar: "", baseURLPathPrefix: "", usesGoCLIOnMac: true),
        Spec(label: "npm", envVar: "NPM_TOKEN", altEnvVars: [], allowedHosts: ["registry.npmjs.org"], baseURLVar: "", baseURLPathPrefix: "", usesGoCLIOnMac: false),
        Spec(label: "Vercel", envVar: "VERCEL_TOKEN", altEnvVars: [], allowedHosts: ["api.vercel.com"], baseURLVar: "", baseURLPathPrefix: "", usesGoCLIOnMac: false),
        Spec(label: "Fly.io", envVar: "FLY_API_TOKEN", altEnvVars: [], allowedHosts: ["api.fly.io", "api.machines.dev"], baseURLVar: "", baseURLPathPrefix: "", usesGoCLIOnMac: true),
        Spec(label: "Stripe", envVar: "STRIPE_API_KEY", altEnvVars: [], allowedHosts: ["api.stripe.com"], baseURLVar: "", baseURLPathPrefix: "", usesGoCLIOnMac: true),
        Spec(label: "Cloudflare", envVar: "CLOUDFLARE_API_TOKEN", altEnvVars: [], allowedHosts: ["api.cloudflare.com"], baseURLVar: "", baseURLPathPrefix: "", usesGoCLIOnMac: true),
        Spec(label: "Exa", envVar: "EXA_API_KEY", altEnvVars: [], allowedHosts: ["api.exa.ai"], baseURLVar: "", baseURLPathPrefix: "", usesGoCLIOnMac: false),
        Spec(label: "Firecrawl", envVar: "FIRECRAWL_API_KEY", altEnvVars: [], allowedHosts: ["api.firecrawl.dev"], baseURLVar: "", baseURLPathPrefix: "", usesGoCLIOnMac: false),
    ]

    private init() {}

    /// Read-only scan of the host Mac's existing shell env and developer CLI logins.
    /// Safe to run on a background thread; never mutates any host files.
    func scanHostCredentials() -> [DiscoveredHostCredential] {
        let existingSecrets = BooBoxConfigManager.currentSnapshot().secretsNetwork.secrets
        let existingEnvVars = Set(
            existingSecrets
                .filter { $0.enabled && ($0.source == .onePassword || SecretsVaultManager.shared.hasKeychainSecret(for: $0.id)) }
                .map { $0.envVar.trimmingCharacters(in: .whitespacesAndNewlines) }
        )

        let shellEnv = collectHostShellEnvironment()
        let rcExports = parseShellRCExports()
        var discovered: [DiscoveredHostCredential] = []

        for spec in Self.specs {
            var foundValue: String? = nil
            var foundSource: String = ""

            // 1. Existing CLI auth stores (highest fidelity for GitHub, npm, Vercel, Fly, Stripe, Cloudflare)
            if let (cliVal, cliSrc) = readHostCLICredential(for: spec.envVar) {
                foundValue = cliVal
                foundSource = cliSrc
            }

            // 2. Host process + login shell environment
            if foundValue == nil {
                for key in [spec.envVar] + spec.altEnvVars {
                    if let v = shellEnv[key], Self.looksLikeRealSecret(v) {
                        foundValue = v
                        foundSource = "Login shell env ($\(key))"
                        break
                    }
                }
            }

            // 3. Direct shell rc export lines (~/.zshrc, ~/.zprofile, ~/.zshenv, ~/.bash_profile)
            if foundValue == nil {
                for key in [spec.envVar] + spec.altEnvVars {
                    if let (v, fileName) = rcExports[key], Self.looksLikeRealSecret(v) {
                        foundValue = v
                        foundSource = "~/\(fileName) ($\(key))"
                        break
                    }
                }
            }

            // 4. Existing Connections Vault token (promote plaintext Connections token → Phantom Sidecar Vault!)
            if foundValue == nil, let connID = Self.connectionID(for: spec.envVar),
               let v = ConnectionsManager.shared.readToken(for: connID), Self.looksLikeRealSecret(v) {
                foundValue = v
                foundSource = "boo_box Connections"
            }

            guard let raw = foundValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  Self.looksLikeRealSecret(raw) else { continue }

            let alreadyInVault = existingEnvVars.contains(spec.envVar)
                || spec.altEnvVars.contains(where: { existingEnvVars.contains($0) })

            discovered.append(DiscoveredHostCredential(
                label: spec.label,
                envVar: spec.envVar,
                sourceDescription: foundSource,
                allowedHosts: spec.allowedHosts,
                baseURLVar: spec.baseURLVar,
                baseURLPathPrefix: spec.baseURLPathPrefix,
                maskedPreview: Self.maskSecret(raw),
                alreadyInVault: alreadyInVault,
                usesGoCLIOnMac: spec.usesGoCLIOnMac,
                rawValue: raw
            ))
        }

        return discovered
    }

    /// Imports selected host credentials into the Seatbelt-denied Host Vault (`~/boo_box/vault/secrets.json`),
    /// updates `BooBoxConfigManager`, wires `~/.gitconfig` when GitHub is imported, and syncs live to `boobox-proxy`.
    @MainActor
    @discardableResult
    func importCredentials(_ items: [DiscoveredHostCredential]) -> Int {
        guard !items.isEmpty else { return 0 }
        var importedCount = 0
        var importedGitHubToken: String? = nil

        for item in items {
            let existingIdx = BooBoxConfigManager.shared.config.secretsNetwork.secrets.firstIndex {
                $0.envVar.caseInsensitiveCompare(item.envVar) == .orderedSame
            }
            let entryID: UUID
            if let idx = existingIdx {
                entryID = BooBoxConfigManager.shared.config.secretsNetwork.secrets[idx].id
                BooBoxConfigManager.shared.config.secretsNetwork.secrets[idx].enabled = true
                BooBoxConfigManager.shared.config.secretsNetwork.secrets[idx].source = .keychain
                if BooBoxConfigManager.shared.config.secretsNetwork.secrets[idx].allowedHosts.isEmpty {
                    BooBoxConfigManager.shared.config.secretsNetwork.secrets[idx].allowedHosts = item.allowedHosts
                }
                if BooBoxConfigManager.shared.config.secretsNetwork.secrets[idx].baseURLVar.isEmpty && !item.baseURLVar.isEmpty {
                    BooBoxConfigManager.shared.config.secretsNetwork.secrets[idx].baseURLVar = item.baseURLVar
                    BooBoxConfigManager.shared.config.secretsNetwork.secrets[idx].baseURLPathPrefix = item.baseURLPathPrefix
                }
            } else {
                let entry = VaultSecretEntry(
                    envVar: item.envVar,
                    source: .keychain,
                    allowedHosts: item.allowedHosts,
                    baseURLVar: item.baseURLVar,
                    baseURLPathPrefix: item.baseURLPathPrefix,
                    enabled: true
                )
                entryID = entry.id
                BooBoxConfigManager.shared.config.secretsNetwork.secrets.append(entry)
            }

            do {
                try SecretsVaultManager.shared.saveKeychainSecret(item.rawValue, for: entryID)
                importedCount += 1
                if item.envVar == "GH_TOKEN" || item.envVar == "GITHUB_TOKEN" {
                    importedGitHubToken = item.rawValue
                }
            } catch {
                continue
            }
        }

        BooBoxConfigManager.shared.config.secretsNetwork.hasCompletedCredentialOnboarding = true
        BooBoxConfigManager.shared.config.secretsNetwork.proxyEnabled = true
        SecretsVaultManager.shared.syncPolicyToProxy()
        if let ghTok = importedGitHubToken {
            DispatchQueue.global(qos: .utility).async {
                _ = ConnectionsManager.shared.configureHostGitForGitHub(token: ghTok)
            }
        }

        return importedCount
    }

    // MARK: - Host Source Readers

    private func readHostCLICredential(for envVar: String) -> (String, String)? {
        let home = NSHomeDirectory()
        switch envVar {
        case "GH_TOKEN":
            for bin in ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"] {
                guard FileManager.default.isExecutableFile(atPath: bin) else { continue }
                if let out = runQuickCapture(bin, ["auth", "token"], timeout: 2.0),
                   Self.looksLikeRealSecret(out) {
                    return (out, "gh CLI login")
                }
            }
            return nil

        case "NPM_TOKEN":
            let path = "\(home)/.npmrc"
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
            for raw in text.components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.hasPrefix("#"), !line.hasPrefix(";"),
                      let r = line.range(of: "_authToken=") else { continue }
                let tok = String(line[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t"))
                if Self.looksLikeRealSecret(tok) && !tok.hasPrefix("${") {
                    return (tok, "~/.npmrc")
                }
            }
            return nil

        case "VERCEL_TOKEN":
            let candidates = [
                "\(home)/Library/Application Support/com.vercel.cli/auth.json",
                "\(home)/.config/com.vercel.cli/auth.json",
            ]
            for path in candidates {
                if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let tok = obj["token"] as? String, Self.looksLikeRealSecret(tok) {
                    return (tok, "Vercel CLI auth.json")
                }
            }
            return nil

        case "FLY_API_TOKEN":
            let path = "\(home)/.fly/config.yml"
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
            for raw in text.components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard line.hasPrefix("access_token:") else { continue }
                let tok = String(line.dropFirst("access_token:".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t"))
                if Self.looksLikeRealSecret(tok) {
                    return (tok, "~/.fly/config.yml")
                }
            }
            return nil

        case "STRIPE_API_KEY":
            let path = "\(home)/.config/stripe/config.toml"
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
            for raw in text.components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard line.hasPrefix("test_mode_api_key") || line.hasPrefix("live_mode_api_key"),
                      let eq = line.firstIndex(of: "=") else { continue }
                let tok = String(line[line.index(after: eq)...]).trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t"))
                if Self.looksLikeRealSecret(tok) {
                    return (tok, "~/.config/stripe/config.toml")
                }
            }
            return nil

        case "CLOUDFLARE_API_TOKEN":
            let candidates = [
                "\(home)/Library/Preferences/.wrangler/config/default.toml",
                "\(home)/.wrangler/config/default.toml",
            ]
            for path in candidates {
                guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
                for raw in text.components(separatedBy: .newlines) {
                    let line = raw.trimmingCharacters(in: .whitespaces)
                    guard line.hasPrefix("oauth_token") || line.hasPrefix("api_token"),
                          let eq = line.firstIndex(of: "=") else { continue }
                    let tok = String(line[line.index(after: eq)...]).trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t"))
                    if Self.looksLikeRealSecret(tok) {
                        return (tok, "Wrangler config")
                    }
                }
            }
            return nil

        default:
            return nil
        }
    }

    private func collectHostShellEnvironment() -> [String: String] {
        var merged = ProcessInfo.processInfo.environment
        // Run a quick login-shell env probe so exports in ~/.zprofile / ~/.zshenv / ~/.zshrc are captured
        // even when boo_box.app was launched from Finder/Dock (which has a minimal GUI environment).
        if let raw = runQuickCaptureData("/bin/zsh", ["-lc", "env -0"], timeout: 2.0) {
            for entry in raw.split(separator: 0) {
                guard let str = String(data: Data(entry), encoding: .utf8),
                      let eq = str.firstIndex(of: "=") else { continue }
                let k = String(str[..<eq])
                let v = String(str[str.index(after: eq)...])
                if !k.isEmpty && !v.isEmpty {
                    merged[k] = v
                }
            }
        }
        return merged
    }

    private func parseShellRCExports() -> [String: (value: String, file: String)] {
        let home = NSHomeDirectory()
        let files = [".zshenv", ".zprofile", ".zshrc", ".bash_profile", ".bashrc"]
        var found: [String: (String, String)] = [:]
        let interesting = Set(Self.specs.flatMap { [$0.envVar] + $0.altEnvVars })

        for file in files {
            let path = "\(home)/\(file)"
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            for raw in text.components(separatedBy: .newlines) {
                var line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("#") else { continue }
                if line.hasPrefix("export ") {
                    line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                }
                guard let eq = line.firstIndex(of: "=") else { continue }
                let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
                guard interesting.contains(key), found[key] == nil else { continue }
                var val = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                // Strip trailing inline comment outside quotes
                if !val.hasPrefix("\"") && !val.hasPrefix("'"), let hash = val.firstIndex(of: "#") {
                    val = String(val[..<hash]).trimmingCharacters(in: .whitespaces)
                }
                val = val.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                // Skip shell expansions like $(...) or $OTHER_VAR
                guard !val.contains("$("), !val.contains("`"), !val.hasPrefix("$") else { continue }
                if Self.looksLikeRealSecret(val) {
                    found[key] = (val, file)
                }
            }
        }
        return found
    }

    private func runQuickCapture(_ bin: String, _ args: [String], timeout: Double) -> String? {
        guard let data = runQuickCaptureData(bin, args, timeout: timeout) else { return nil }
        let s = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    private func runQuickCaptureData(_ bin: String, _ args: [String], timeout: Double) -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = args
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return nil
        }
        final class DataBox: @unchecked Sendable { var data = Data() }
        let box = DataBox()
        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            box.data = out.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            sem.signal()
        }
        if sem.wait(timeout: .now() + timeout) != .success {
            proc.terminate()
            return nil
        }
        guard proc.terminationStatus == 0 else { return nil }
        return box.data
    }

    private static func connectionID(for envVar: String) -> String? {
        switch envVar {
        case "GH_TOKEN": "github"
        case "NPM_TOKEN": "npm"
        case "VERCEL_TOKEN": "vercel"
        case "FLY_API_TOKEN": "fly"
        case "STRIPE_API_KEY": "stripe"
        case "CLOUDFLARE_API_TOKEN": "cloudflare"
        case "EXA_API_KEY": "exa"
        case "FIRECRAWL_API_KEY": "firecrawl"
        default: nil
        }
    }

    private static func looksLikeRealSecret(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count >= 8 else { return false }
        if s.hasPrefix("bbx_ph_") { return false }
        let lower = s.lowercased()
        if lower.contains("your_api_key") || lower.contains("changeme") || lower == "placeholder" || lower == "dummy" {
            return false
        }
        return true
    }

    static func maskSecret(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count <= 8 {
            return String(repeating: "•", count: max(4, s.count))
        }
        let prefixLen = min(7, max(3, s.count / 5))
        return "\(s.prefix(prefixLen))…\(s.suffix(4))"
    }
}
