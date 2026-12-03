import AppKit
import Foundation
import SwiftUI

enum BooBoxPaths {
    nonisolated static var rootDirURL: URL {
        if let raw = ProcessInfo.processInfo.environment["BOOBOX_DATA_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            let expanded = (raw as NSString).expandingTildeInPath
            try? FileManager.default.createDirectory(atPath: expanded, withIntermediateDirectories: true)
            if let resolved = realpath(expanded, nil) {
                defer { free(resolved) }
                return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            }
            return URL(fileURLWithPath: expanded, isDirectory: true).resolvingSymlinksInPath()
        }
        let realHome = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).resolvingSymlinksInPath()
        return realHome.appendingPathComponent("boo_box", isDirectory: true)
    }
}

enum PackageCacheAccessMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case readWrite = "read_write"
    case readOnly = "read_only"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .readWrite: "Read-Write (Shared)"
        case .readOnly: "Read-Only (Strict)"
        }
    }

    var summary: String {
        switch self {
        case .readWrite:
            "Sessions share and populate one cache automatically (fastest across tabs)."
        case .readOnly:
            "Sessions can read existing cached packages but cannot write to or poison the shared cache."
        }
    }
}

struct EnvVarEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var key: String
    var value: String

    init(id: UUID = UUID(), key: String, value: String) {
        self.id = id
        self.key = key
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.key = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
        self.value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
    }
}

struct EphemeralSetupConfig: Codable, Equatable, Sendable {
    var privateVMSetupScript: String = ""
    var sandboxSetupScript: String = ""
    var envVars: [EnvVarEntry] = []
    var injectEnvIntoMacSandbox: Bool = true
    var injectEnvIntoPrivateVM: Bool = false
    var sandboxExtraReadPaths: [String] = []

    var hasPrivateVMProvisioning: Bool {
        !privateVMSetupScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (injectEnvIntoPrivateVM && !cleanedEnvVars.isEmpty)
    }

    var cleanedEnvVars: [(key: String, value: String)] {
        var orderedKeys: [String] = []
        var valuesByKey: [String: String] = [:]
        for entry in envVars {
            let key = entry.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty,
                  key.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil else {
                continue
            }
            if valuesByKey[key] == nil {
                orderedKeys.append(key)
            }
            valuesByKey[key] = entry.value
        }
        return orderedKeys.compactMap { k in
            valuesByKey[k].map { (key: k, value: $0) }
        }
    }

    init(
        privateVMSetupScript: String = "",
        sandboxSetupScript: String = "",
        envVars: [EnvVarEntry] = [],
        injectEnvIntoMacSandbox: Bool = true,
        injectEnvIntoPrivateVM: Bool = false,
        sandboxExtraReadPaths: [String] = []
    ) {
        self.privateVMSetupScript = privateVMSetupScript
        self.sandboxSetupScript = sandboxSetupScript
        self.envVars = envVars
        self.injectEnvIntoMacSandbox = injectEnvIntoMacSandbox
        self.injectEnvIntoPrivateVM = injectEnvIntoPrivateVM
        self.sandboxExtraReadPaths = sandboxExtraReadPaths
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.privateVMSetupScript = try c.decodeIfPresent(String.self, forKey: .privateVMSetupScript) ?? ""
        self.sandboxSetupScript = try c.decodeIfPresent(String.self, forKey: .sandboxSetupScript) ?? ""
        self.envVars = try c.decodeIfPresent([EnvVarEntry].self, forKey: .envVars) ?? []
        self.injectEnvIntoMacSandbox = try c.decodeIfPresent(Bool.self, forKey: .injectEnvIntoMacSandbox) ?? true
        self.injectEnvIntoPrivateVM = try c.decodeIfPresent(Bool.self, forKey: .injectEnvIntoPrivateVM) ?? false
        self.sandboxExtraReadPaths = try c.decodeIfPresent([String].self, forKey: .sandboxExtraReadPaths) ?? []
    }
}

struct PackageCacheConfig: Codable, Equatable, Sendable {
    var enabled: Bool = true
    var accessMode: PackageCacheAccessMode = .readWrite
    var cacheDirectory: String = "~/boo_box/cache"
    var pnpm: Bool = true
    var npm: Bool = true
    var bun: Bool = true
    var uv: Bool = true
    var pip: Bool = true
    var cargo: Bool = true

    func resolvedCacheURL() -> URL {
        let expanded = (cacheDirectory as NSString).expandingTildeInPath
        let raw = expanded.isEmpty ? (NSHomeDirectory() + "/boo_box/cache") : expanded
        return URL(fileURLWithPath: raw, isDirectory: true).resolvingSymlinksInPath()
    }
}

struct AppearanceConfig: Codable, Equatable, Sendable {
    var themeName: String? = nil
    var fontSize: Double? = nil
    var backgroundOpacity: Double = 1.0
}

enum WorkspaceIsolationMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case overlay = "overlay"
    case apfsClone = "apfsClone"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .overlay: "Instant CoW Overlay (~20 ms, O(1))"
        case .apfsClone: "APFS Full Clone (frozen snapshot)"
        }
    }
}

struct GeneralConfig: Codable, Equatable, Sendable {
    var workspaceMode: WorkspaceIsolationMode = .overlay
    var confirmBeforeDeletingSession: Bool = true
    var autoNameSessions: Bool = true
    var excludeEnvFilesWhenCloning: Bool = false
    var skipHeavyDirsWhenCloning: Bool = false
    var confirmOpeningWebLinks: Bool = true
    var autoUpdateEnabled: Bool = true
    var autoDownloadUpdates: Bool = false
    var desktopNotificationsEnabled: Bool = true
    var restoreSessionsOnLaunch: Bool = true
    var persistentSessionsEnabled: Bool = true
    var hasCompletedInitialSetup: Bool = false

    init(
        workspaceMode: WorkspaceIsolationMode = .overlay,
        confirmBeforeDeletingSession: Bool = true,
        autoNameSessions: Bool = true,
        excludeEnvFilesWhenCloning: Bool = false,
        skipHeavyDirsWhenCloning: Bool = false,
        confirmOpeningWebLinks: Bool = true,
        autoUpdateEnabled: Bool = true,
        autoDownloadUpdates: Bool = false,
        desktopNotificationsEnabled: Bool = true,
        restoreSessionsOnLaunch: Bool = true,
        persistentSessionsEnabled: Bool = true,
        hasCompletedInitialSetup: Bool = false
    ) {
        self.workspaceMode = workspaceMode
        self.confirmBeforeDeletingSession = confirmBeforeDeletingSession
        self.autoNameSessions = autoNameSessions
        self.excludeEnvFilesWhenCloning = excludeEnvFilesWhenCloning
        self.skipHeavyDirsWhenCloning = skipHeavyDirsWhenCloning
        self.confirmOpeningWebLinks = confirmOpeningWebLinks
        self.autoUpdateEnabled = autoUpdateEnabled
        self.autoDownloadUpdates = autoDownloadUpdates
        self.desktopNotificationsEnabled = desktopNotificationsEnabled
        self.restoreSessionsOnLaunch = restoreSessionsOnLaunch
        self.persistentSessionsEnabled = persistentSessionsEnabled
        self.hasCompletedInitialSetup = hasCompletedInitialSetup
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.workspaceMode = try c.decodeIfPresent(WorkspaceIsolationMode.self, forKey: .workspaceMode) ?? .overlay
        self.confirmBeforeDeletingSession = try c.decodeIfPresent(Bool.self, forKey: .confirmBeforeDeletingSession) ?? true
        self.autoNameSessions = try c.decodeIfPresent(Bool.self, forKey: .autoNameSessions) ?? true
        self.excludeEnvFilesWhenCloning = try c.decodeIfPresent(Bool.self, forKey: .excludeEnvFilesWhenCloning) ?? false
        self.skipHeavyDirsWhenCloning = try c.decodeIfPresent(Bool.self, forKey: .skipHeavyDirsWhenCloning) ?? false
        self.confirmOpeningWebLinks = try c.decodeIfPresent(Bool.self, forKey: .confirmOpeningWebLinks) ?? true
        self.autoUpdateEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoUpdateEnabled) ?? true
        self.autoDownloadUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoDownloadUpdates) ?? false
        self.desktopNotificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .desktopNotificationsEnabled) ?? true
        self.restoreSessionsOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .restoreSessionsOnLaunch) ?? true
        self.persistentSessionsEnabled = try c.decodeIfPresent(Bool.self, forKey: .persistentSessionsEnabled) ?? true
        self.hasCompletedInitialSetup = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedInitialSetup) ?? false
    }
}

enum PrivateVMNetworkMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case nat = "nat"
    case offline = "offline"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .nat: "NAT (Internet)"
        case .offline: "Offline (Air-gapped)"
        }
    }

    var summary: String {
        switch self {
        case .nat: "Standard Apple Virtualization NAT with outbound internet access."
        case .offline: "No virtual network interface attached — pure hypervisor air-gap."
        }
    }
}

struct PrivateVMConfig: Codable, Equatable, Sendable {
    var cpuCount: Int = PrivateVMConfig.defaultCPUCount
    var memoryMB: Int = 1024
    var networkMode: PrivateVMNetworkMode = .nat
    var prewarmPool: Bool = true
    var sharedHostPath: String = ""
    var sharedHostReadOnly: Bool = true
    var dockerfilePath: String = ""
    var autoDetectDockerfile: Bool = true
    var dockerfileCopyContext: Bool = true
    var useHostProxy: Bool = true

    static var defaultCPUCount: Int {
        let host = ProcessInfo.processInfo.processorCount
        return max(2, min(4, host / 2))
    }

    static var maxCPUCount: Int {
        max(2, ProcessInfo.processInfo.processorCount)
    }

    static var maxMemoryMB: Int {
        let hostMB = Int(ProcessInfo.processInfo.physicalMemory / (1024 * 1024))
        return max(1024, min(16384, hostMB / 2))
    }

    var clampedCPUCount: Int {
        max(1, min(Self.maxCPUCount, cpuCount))
    }

    var clampedMemoryMB: Int {
        max(512, min(Self.maxMemoryMB, memoryMB))
    }

    var resolvedSharedHostURL: URL? {
        let trimmed = sharedHostPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        return URL(fileURLWithPath: expanded, isDirectory: true).resolvingSymlinksInPath()
    }

    init(
        cpuCount: Int = PrivateVMConfig.defaultCPUCount,
        memoryMB: Int = 1024,
        networkMode: PrivateVMNetworkMode = .nat,
        prewarmPool: Bool = true,
        sharedHostPath: String = "",
        sharedHostReadOnly: Bool = true,
        dockerfilePath: String = "",
        autoDetectDockerfile: Bool = true,
        dockerfileCopyContext: Bool = true,
        useHostProxy: Bool = true
    ) {
        self.cpuCount = cpuCount
        self.memoryMB = memoryMB
        self.networkMode = networkMode
        self.prewarmPool = prewarmPool
        self.sharedHostPath = sharedHostPath
        self.sharedHostReadOnly = sharedHostReadOnly
        self.dockerfilePath = dockerfilePath
        self.autoDetectDockerfile = autoDetectDockerfile
        self.dockerfileCopyContext = dockerfileCopyContext
        self.useHostProxy = useHostProxy
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.cpuCount = try c.decodeIfPresent(Int.self, forKey: .cpuCount) ?? Self.defaultCPUCount
        self.memoryMB = try c.decodeIfPresent(Int.self, forKey: .memoryMB) ?? 1024
        self.networkMode = try c.decodeIfPresent(PrivateVMNetworkMode.self, forKey: .networkMode) ?? .nat
        self.prewarmPool = try c.decodeIfPresent(Bool.self, forKey: .prewarmPool) ?? true
        self.sharedHostPath = try c.decodeIfPresent(String.self, forKey: .sharedHostPath) ?? ""
        self.sharedHostReadOnly = try c.decodeIfPresent(Bool.self, forKey: .sharedHostReadOnly) ?? true
        self.dockerfilePath = try c.decodeIfPresent(String.self, forKey: .dockerfilePath) ?? ""
        self.autoDetectDockerfile = try c.decodeIfPresent(Bool.self, forKey: .autoDetectDockerfile) ?? true
        self.dockerfileCopyContext = try c.decodeIfPresent(Bool.self, forKey: .dockerfileCopyContext) ?? true
        self.useHostProxy = try c.decodeIfPresent(Bool.self, forKey: .useHostProxy) ?? true
    }
}

enum EgressNetworkMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case full = "full"
    case allowlist = "allowlist"
    case offline = "offline"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .full: "Full (Vault Protected)"
        case .allowlist: "Dev Allowlist"
        case .offline: "Offline (Air-gapped)"
        }
    }

    var summary: String {
        switch self {
        case .full:
            "All outbound domains allowed. Vault secrets stay on host as phantom tokens and are only injected for their bound hosts."
        case .allowlist:
            "Seatbelt forces all traffic through boobox-proxy and blocks direct DNS. Only LLM APIs, package registries, GitHub, and custom domains are allowed."
        case .offline:
            "Seatbelt blocks all outbound network and DNS. Zero external connectivity."
        }
    }
}

enum VaultSecretSource: String, Codable, CaseIterable, Sendable, Identifiable {
    case keychain = "keychain"
    case onePassword = "onepassword"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .keychain: "Host Vault"
        case .onePassword: "1Password (op://)"
        }
    }
}

struct VaultSecretEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var envVar: String
    var source: VaultSecretSource
    var onePasswordRef: String
    var allowedHosts: [String]
    var baseURLVar: String
    var baseURLPathPrefix: String
    var enabled: Bool

    var primaryHost: String? {
        allowedHosts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .first { !$0.isEmpty && !$0.contains("*") }
    }

    init(
        id: UUID = UUID(),
        envVar: String,
        source: VaultSecretSource = .keychain,
        onePasswordRef: String = "",
        allowedHosts: [String],
        baseURLVar: String = "",
        baseURLPathPrefix: String = "",
        enabled: Bool = true
    ) {
        self.id = id
        self.envVar = envVar
        self.source = source
        self.onePasswordRef = onePasswordRef
        self.allowedHosts = allowedHosts
        self.baseURLVar = baseURLVar
        self.baseURLPathPrefix = baseURLPathPrefix
        self.enabled = enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.envVar = try c.decodeIfPresent(String.self, forKey: .envVar) ?? ""
        self.source = try c.decodeIfPresent(VaultSecretSource.self, forKey: .source) ?? .keychain
        self.onePasswordRef = try c.decodeIfPresent(String.self, forKey: .onePasswordRef) ?? ""
        self.allowedHosts = try c.decodeIfPresent([String].self, forKey: .allowedHosts) ?? []
        self.baseURLVar = try c.decodeIfPresent(String.self, forKey: .baseURLVar) ?? ""
        self.baseURLPathPrefix = try c.decodeIfPresent(String.self, forKey: .baseURLPathPrefix) ?? ""
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    struct Preset: Identifiable, Sendable {
        var id: String { envVar }
        let label: String
        let envVar: String
        let allowedHosts: [String]
        let baseURLVar: String
        let baseURLPathPrefix: String
    }

    static let presets: [Preset] = [
        Preset(label: "Anthropic", envVar: "ANTHROPIC_API_KEY", allowedHosts: ["api.anthropic.com"], baseURLVar: "ANTHROPIC_BASE_URL", baseURLPathPrefix: ""),
        Preset(label: "OpenAI", envVar: "OPENAI_API_KEY", allowedHosts: ["api.openai.com"], baseURLVar: "OPENAI_BASE_URL", baseURLPathPrefix: "/v1"),
        Preset(label: "OpenRouter", envVar: "OPENROUTER_API_KEY", allowedHosts: ["openrouter.ai"], baseURLVar: "OPENROUTER_BASE_URL", baseURLPathPrefix: "/api/v1"),
        Preset(label: "Gemini", envVar: "GEMINI_API_KEY", allowedHosts: ["generativelanguage.googleapis.com"], baseURLVar: "GOOGLE_GEMINI_BASE_URL", baseURLPathPrefix: ""),
        Preset(label: "xAI", envVar: "XAI_API_KEY", allowedHosts: ["api.x.ai"], baseURLVar: "XAI_BASE_URL", baseURLPathPrefix: "/v1"),
        Preset(label: "GitHub", envVar: "GH_TOKEN", allowedHosts: ["github.com", "api.github.com"], baseURLVar: "", baseURLPathPrefix: ""),
        Preset(label: "npm", envVar: "NPM_TOKEN", allowedHosts: ["registry.npmjs.org"], baseURLVar: "", baseURLPathPrefix: ""),
        Preset(label: "Vercel", envVar: "VERCEL_TOKEN", allowedHosts: ["api.vercel.com"], baseURLVar: "", baseURLPathPrefix: ""),
        Preset(label: "Fly.io", envVar: "FLY_API_TOKEN", allowedHosts: ["api.fly.io", "api.machines.dev"], baseURLVar: "", baseURLPathPrefix: ""),
        Preset(label: "Stripe", envVar: "STRIPE_API_KEY", allowedHosts: ["api.stripe.com"], baseURLVar: "", baseURLPathPrefix: ""),
        Preset(label: "Cloudflare", envVar: "CLOUDFLARE_API_TOKEN", allowedHosts: ["api.cloudflare.com"], baseURLVar: "", baseURLPathPrefix: ""),
    ]
}

struct SecretsNetworkConfig: Codable, Equatable, Sendable {
    var proxyEnabled: Bool = true
    var egressMode: EgressNetworkMode = .full
    var strictProxyRouting: Bool = false
    var selectiveMITMEnabled: Bool = true
    var hasCompletedCredentialOnboarding: Bool = false
    var customAllowedDomains: [String] = []
    var secrets: [VaultSecretEntry] = []

    static let macOSGoCLIHosts: Set<String> = [
        "api.github.com",
        "api.fly.io",
        "api.machines.dev",
        "api.stripe.com",
        "api.supabase.com",
        "api.cloudflare.com",
    ]
    var requiresSeatbeltNetworkLock: Bool {
        switch egressMode {
        case .offline, .allowlist:
            return true
        case .full:
            return strictProxyRouting && proxyEnabled
        }
    }

    static let builtInDevAllowlist: [String] = [
        "api.anthropic.com",
        "api.openai.com",
        "openrouter.ai",
        "generativelanguage.googleapis.com",
        "api.x.ai",
        "api.groq.com",
        "api.mistral.ai",
        "github.com",
        "api.github.com",
        "raw.githubusercontent.com",
        "objects.githubusercontent.com",
        "codeload.github.com",
        "release-assets.githubusercontent.com",
        "gitlab.com",
        "registry.npmjs.org",
        "registry.yarnpkg.com",
        "pypi.org",
        "files.pythonhosted.org",
        "crates.io",
        "static.crates.io",
        "index.crates.io",
        "proxy.golang.org",
        "sum.golang.org",
        "rubygems.org",
        "astral.sh",
        "sh.rustup.rs",
        "static.rust-lang.org",
        "bun.sh",
        "nodejs.org",
        "deno.land",
        "jsr.io",
        "huggingface.co",
        "*.hf.co",
    ]

    var effectiveAllowlistDomains: [String] {
        var out: [String] = []
        var seen = Set<String>()
        for raw in Self.builtInDevAllowlist + customAllowedDomains + secrets.flatMap(\.allowedHosts) {
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !cleaned.isEmpty, seen.insert(cleaned).inserted else { continue }
            out.append(cleaned)
        }
        return out
    }

    init(
        proxyEnabled: Bool = true,
        egressMode: EgressNetworkMode = .full,
        strictProxyRouting: Bool = false,
        selectiveMITMEnabled: Bool = true,
        hasCompletedCredentialOnboarding: Bool = false,
        customAllowedDomains: [String] = [],
        secrets: [VaultSecretEntry] = []
    ) {
        self.proxyEnabled = proxyEnabled
        self.egressMode = egressMode
        self.strictProxyRouting = strictProxyRouting
        self.selectiveMITMEnabled = selectiveMITMEnabled
        self.hasCompletedCredentialOnboarding = hasCompletedCredentialOnboarding
        self.customAllowedDomains = customAllowedDomains
        self.secrets = secrets
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.proxyEnabled = try c.decodeIfPresent(Bool.self, forKey: .proxyEnabled) ?? true
        self.egressMode = try c.decodeIfPresent(EgressNetworkMode.self, forKey: .egressMode) ?? .full
        self.strictProxyRouting = try c.decodeIfPresent(Bool.self, forKey: .strictProxyRouting) ?? false
        self.selectiveMITMEnabled = try c.decodeIfPresent(Bool.self, forKey: .selectiveMITMEnabled) ?? true
        self.hasCompletedCredentialOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedCredentialOnboarding) ?? false
        self.customAllowedDomains = try c.decodeIfPresent([String].self, forKey: .customAllowedDomains) ?? []
        self.secrets = try c.decodeIfPresent([VaultSecretEntry].self, forKey: .secrets) ?? []
    }
}

struct SandboxAccessConfig: Codable, Equatable, Sendable {
    var shareOMPConfig: Bool = true
    var shareClaudeConfig: Bool = true
    var shareCodexConfig: Bool = true
    var shareOpenCodeConfig: Bool = true
    var shareGeminiConfig: Bool = true
    var shareOtherAgentConfigs: Bool = true
    var shareGHConfig: Bool = false
    var persistentSandboxTools: Bool = true
    var sandboxToolsPath: String = "~/boo_box/env"
    var extraConfigPaths: [String] = []
    var extraReadPaths: [String] = []
    var inheritHostPath: Bool = true
    var deniedReadPaths: [String] = []
    var allowHostGitConfig: Bool = true
    var allowSSHAgent: Bool = false
    var allowDockerSocket: Bool = false
    var blockLocalNetwork: Bool = false

    init(
        shareOMPConfig: Bool = true,
        shareClaudeConfig: Bool = true,
        shareCodexConfig: Bool = true,
        shareOpenCodeConfig: Bool = true,
        shareGeminiConfig: Bool = true,
        shareOtherAgentConfigs: Bool = true,
        shareGHConfig: Bool = false,
        persistentSandboxTools: Bool = true,
        sandboxToolsPath: String = "~/boo_box/env",
        extraConfigPaths: [String] = [],
        extraReadPaths: [String] = [],
        inheritHostPath: Bool = true,
        deniedReadPaths: [String] = [],
        allowHostGitConfig: Bool = true,
        allowSSHAgent: Bool = false,
        allowDockerSocket: Bool = false,
        blockLocalNetwork: Bool = false
    ) {
        self.shareOMPConfig = shareOMPConfig
        self.shareClaudeConfig = shareClaudeConfig
        self.shareCodexConfig = shareCodexConfig
        self.shareOpenCodeConfig = shareOpenCodeConfig
        self.shareGeminiConfig = shareGeminiConfig
        self.shareOtherAgentConfigs = shareOtherAgentConfigs
        self.shareGHConfig = shareGHConfig
        self.persistentSandboxTools = persistentSandboxTools
        self.sandboxToolsPath = sandboxToolsPath
        self.extraConfigPaths = extraConfigPaths
        self.extraReadPaths = extraReadPaths
        self.inheritHostPath = inheritHostPath
        self.deniedReadPaths = deniedReadPaths
        self.allowHostGitConfig = allowHostGitConfig
        self.allowSSHAgent = allowSSHAgent
        self.allowDockerSocket = allowDockerSocket
        self.blockLocalNetwork = blockLocalNetwork
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.shareOMPConfig = try c.decodeIfPresent(Bool.self, forKey: .shareOMPConfig) ?? true
        self.shareClaudeConfig = try c.decodeIfPresent(Bool.self, forKey: .shareClaudeConfig) ?? true
        self.shareCodexConfig = try c.decodeIfPresent(Bool.self, forKey: .shareCodexConfig) ?? true
        self.shareOpenCodeConfig = try c.decodeIfPresent(Bool.self, forKey: .shareOpenCodeConfig) ?? true
        self.shareGeminiConfig = try c.decodeIfPresent(Bool.self, forKey: .shareGeminiConfig) ?? true
        self.shareOtherAgentConfigs = try c.decodeIfPresent(Bool.self, forKey: .shareOtherAgentConfigs) ?? true
        self.shareGHConfig = try c.decodeIfPresent(Bool.self, forKey: .shareGHConfig) ?? false
        self.persistentSandboxTools = try c.decodeIfPresent(Bool.self, forKey: .persistentSandboxTools) ?? true
        let rawToolsPath = try c.decodeIfPresent(String.self, forKey: .sandboxToolsPath) ?? "~/boo_box/env"
        if rawToolsPath == "~/boo_box/tools" {
            let oldPath = (rawToolsPath as NSString).expandingTildeInPath
            let hasCustomBins = ["bin", "npm/bin", "bun/bin", "go/bin", "cargo/bin"].contains { sub in
                let p = oldPath + "/" + sub
                return ((try? FileManager.default.contentsOfDirectory(atPath: p)) ?? []).contains { !$0.hasPrefix(".") }
            }
            self.sandboxToolsPath = hasCustomBins ? rawToolsPath : "~/boo_box/env"
        } else {
            self.sandboxToolsPath = rawToolsPath
        }
        self.extraConfigPaths = try c.decodeIfPresent([String].self, forKey: .extraConfigPaths) ?? []
        self.extraReadPaths = try c.decodeIfPresent([String].self, forKey: .extraReadPaths) ?? []
        self.inheritHostPath = try c.decodeIfPresent(Bool.self, forKey: .inheritHostPath) ?? true
        self.deniedReadPaths = try c.decodeIfPresent([String].self, forKey: .deniedReadPaths) ?? []
        self.allowHostGitConfig = try c.decodeIfPresent(Bool.self, forKey: .allowHostGitConfig) ?? true
        self.allowSSHAgent = try c.decodeIfPresent(Bool.self, forKey: .allowSSHAgent) ?? false
        self.allowDockerSocket = try c.decodeIfPresent(Bool.self, forKey: .allowDockerSocket) ?? false
        self.blockLocalNetwork = try c.decodeIfPresent(Bool.self, forKey: .blockLocalNetwork) ?? false
    }

    func resolvedToolsURL() -> URL {
        let trimmed = sandboxToolsPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let expanded = ((trimmed.isEmpty ? "~/boo_box/env" : trimmed) as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true).resolvingSymlinksInPath()
    }

    struct SharedConfigMapping: Equatable, Sendable {
        let relativePath: String
        let hostPath: String
        let isFile: Bool
    }

    func resolvedSharedConfigMappings(realHome: String) -> [SharedConfigMapping] {
        let fm = FileManager.default
        var out: [SharedConfigMapping] = []
        var seen = Set<String>()
        let denied = resolvedDeniedPaths()

        func addRel(_ rel: String, createIfMissing: Bool = false) {
            let hostPath = "\(realHome)/\(rel)"
            guard !seen.contains(hostPath) else { return }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: hostPath, isDirectory: &isDir) {
                guard !isPathDenied(hostPath, denied: denied) else { return }
                seen.insert(hostPath)
                out.append(SharedConfigMapping(relativePath: rel, hostPath: hostPath, isFile: !isDir.boolValue))
            } else if createIfMissing {
                guard !isPathDenied(hostPath, denied: denied) else { return }
                try? fm.createDirectory(atPath: hostPath, withIntermediateDirectories: true)
                if fm.fileExists(atPath: hostPath) {
                    seen.insert(hostPath)
                    out.append(SharedConfigMapping(relativePath: rel, hostPath: hostPath, isFile: false))
                }
            }
        }

        if shareOMPConfig {
            addRel(".omp", createIfMissing: true)
        }
        if shareClaudeConfig {
            addRel(".claude")
            addRel(".claude.json")
            addRel(".config/claude")
        }
        if shareCodexConfig {
            addRel(".codex")
            addRel(".config/codex")
        }
        if shareOpenCodeConfig {
            addRel(".config/opencode")
            addRel(".local/share/opencode")
            addRel(".local/state/opencode")
        }
        if shareGeminiConfig {
            addRel(".gemini")
            addRel(".config/gemini")
        }
        if shareOtherAgentConfigs {
            for rel in [
                ".cursor", ".config/cursor",
                ".config/amp", ".local/share/amp",
                ".pi",
                ".aider", ".aider.conf.yml", ".aider.model.settings.yml", ".aider.model.metadata.json",
                ".config/goose",
                ".factory",
                ".cline",
                ".augment",
                ".codeium",
                ".kimi",
                ".qwen",
                ".vibe",
            ] {
                addRel(rel)
            }
        }
        if shareGHConfig {
            addRel(".config/gh")
        }
        addRel(".mcp-auth", createIfMissing: true)
        addRel(".wrangler")
        addRel(".config/.wrangler")
        for raw in extraConfigPaths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let expanded = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath).resolvingSymlinksInPath().path
            guard expanded.hasPrefix(realHome + "/") else { continue }
            let rel = String(expanded.dropFirst(realHome.count + 1))
            guard !rel.isEmpty, !seen.contains(expanded) else { continue }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: expanded, isDirectory: &isDir) {
                guard !isPathDenied(expanded, denied: denied) else { continue }
                seen.insert(expanded)
                out.append(SharedConfigMapping(relativePath: rel, hostPath: expanded, isFile: !isDir.boolValue))
            }
        }
        return out
    }
    static func riskWarning(for rawPath: String) -> String? {
        let realHome = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        let expanded = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath).resolvingSymlinksInPath().path
        if expanded == "/" || expanded == "/Users" || expanded == realHome {
            return "Exposes your entire home directory (including credentials and private files)!"
        }
        let sensitivePrefixes: [(String, String)] = [
            ("\(realHome)/.ssh", "Exposes SSH private keys"),
            ("\(realHome)/.aws", "Exposes AWS credentials"),
            ("\(realHome)/.gnupg", "Exposes GPG private keys"),
            ("\(realHome)/Library/Keychains", "Exposes macOS Keychain files"),
            ("\(realHome)/.config", "May contain CLI auth tokens under ~/.config"),
            ("\(realHome)/Desktop", "Exposes personal Desktop files"),
            ("\(realHome)/Documents", "Exposes personal Documents"),
            ("\(realHome)/boo_box", "Exposes boo_box config.json and other sessions"),
        ]
        for (prefix, reason) in sensitivePrefixes {
            if expanded == prefix || expanded.hasPrefix(prefix + "/") {
                return reason
            }
        }
        return nil
    }

    struct ResolvedDeniedPath: Equatable, Sendable {
        let raw: String
        let resolved: String
        let isFile: Bool
    }

    func resolvedDeniedPaths() -> [ResolvedDeniedPath] {
        let fm = FileManager.default
        var out: [ResolvedDeniedPath] = []
        var seen = Set<String>()
        for entry in deniedReadPaths {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            var expanded = (trimmed as NSString).expandingTildeInPath
            if expanded.count > 1, expanded.hasSuffix("/") {
                expanded = String(expanded.dropLast())
            }
            guard expanded.hasPrefix("/") else { continue }
            let resolved = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().path
            let key = "\(expanded)|\(resolved)"
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            var isDir: ObjCBool = false
            let exists = fm.fileExists(atPath: resolved, isDirectory: &isDir)
            out.append(ResolvedDeniedPath(raw: expanded, resolved: resolved, isFile: exists && !isDir.boolValue))
        }
        return out
    }

    func isPathDenied(_ candidatePath: String, denied: [ResolvedDeniedPath]? = nil) -> Bool {
        let list = denied ?? resolvedDeniedPaths()
        guard !list.isEmpty else { return false }
        let cleanRaw = candidatePath.count > 1 && candidatePath.hasSuffix("/")
            ? String(candidatePath.dropLast())
            : candidatePath
        let cleanResolved = URL(fileURLWithPath: cleanRaw).resolvingSymlinksInPath().path
        for item in list {
            for target in [item.raw, item.resolved] {
                if cleanRaw == target || cleanResolved == target {
                    return true
                }
                if !item.isFile {
                    let prefix = target == "/" ? "/" : target + "/"
                    if cleanRaw.hasPrefix(prefix) || cleanResolved.hasPrefix(prefix) {
                        return true
                    }
                }
            }
        }
        return false
    }

    static func denyRiskWarning(for rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var expanded = (trimmed as NSString).expandingTildeInPath
        if expanded.count > 1, expanded.hasSuffix("/") {
            expanded = String(expanded.dropLast())
        }
        let criticalRoots: Set<String> = [
            "/", "/System", "/usr", "/usr/bin", "/usr/lib", "/bin", "/sbin",
            "/dev", "/private/etc", "/etc", "/Library/Frameworks",
        ]
        if criticalRoots.contains(expanded) {
            return "Blocking \(expanded) may prevent the sandbox shell (/bin/zsh) from starting. Block a specific binary or subfolder instead."
        }
        return nil
    }
}

enum SessionSecretAccessMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case inheritGlobal = "inherit"
    case custom = "custom"
    case none = "none"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .inheritGlobal: "Inherit Global"
        case .custom: "Selected Secrets"
        case .none: "None (0 Secrets)"
        }
    }
}

enum SandboxCPUPriority: String, Codable, CaseIterable, Sendable, Identifiable {
    case normal = "normal"
    case background = "background"
    case low = "low"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .normal: "Normal (nice 0)"
        case .background: "Background (nice 10)"
        case .low: "Low (nice 19)"
        }
    }

    var niceValue: Int {
        switch self {
        case .normal: 0
        case .background: 10
        case .low: 19
        }
    }
}

struct SandboxOverrideConfig: Codable, Equatable, Sendable {
    var egressMode: EgressNetworkMode? = nil
    var extraAllowedDomains: [String] = []
    var blockLocalNetwork: Bool? = nil
    var secretAccessMode: SessionSecretAccessMode = .inheritGlobal
    var allowedSecretIDs: [UUID] = []

    var envVars: [EnvVarEntry] = []
    var useGlobalEnvTools: Bool? = nil
    var extraReadPaths: [String] = []
    var allowHostGitConfig: Bool? = nil
    var allowSSHAgent: Bool? = nil
    var allowDockerSocket: Bool? = nil

    var cpuPriority: SandboxCPUPriority = .normal
    var maxCPUSeconds: Int? = nil
    var maxOpenFiles: Int? = nil
    var maxFileSizeMB: Int? = nil
    var vmCPUCount: Int? = nil
    var vmMemoryMB: Int? = nil
    var vmNetworkMode: PrivateVMNetworkMode? = nil
    var vmSharedHostPath: String? = nil
    var vmSharedHostReadOnly: Bool? = nil
    var vmDockerfilePath: String? = nil
    var vmDockerfileCopyContext: Bool? = nil

    static let `default` = SandboxOverrideConfig()

    var cleanedEnvVars: [(key: String, value: String)] {
        var ordered: [String] = []
        var map: [String: String] = [:]
        for e in envVars {
            let k = e.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !k.isEmpty,
                  k.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil else {
                continue
            }
            if map[k] == nil { ordered.append(k) }
            map[k] = e.value
        }
        return ordered.compactMap { k in map[k].map { (key: k, value: $0) } }
    }

    var hasMacSandboxOverrides: Bool {
        egressMode != nil
            || !extraAllowedDomains.isEmpty
            || blockLocalNetwork != nil
            || secretAccessMode != .inheritGlobal
            || !cleanedEnvVars.isEmpty
            || useGlobalEnvTools != nil
            || !extraReadPaths.isEmpty
            || allowHostGitConfig != nil
            || allowSSHAgent != nil
            || allowDockerSocket != nil
            || cpuPriority != .normal
            || maxCPUSeconds != nil
            || maxOpenFiles != nil
            || maxFileSizeMB != nil
    }

    var hasPrivateVMOverrides: Bool {
        vmCPUCount != nil
            || vmMemoryMB != nil
            || vmNetworkMode != nil
            || vmSharedHostPath != nil
            || vmSharedHostReadOnly != nil
            || vmDockerfilePath != nil
            || vmDockerfileCopyContext != nil
            || !cleanedEnvVars.isEmpty
    }

    var hasResourceLimits: Bool {
        cpuPriority != .normal || maxCPUSeconds != nil || maxOpenFiles != nil || maxFileSizeMB != nil
    }

    func shortBadge(isLinuxVM: Bool) -> String? {
        if isLinuxVM {
            guard hasPrivateVMOverrides else { return nil }
            if vmNetworkMode == .offline { return "Offline" }
            if let df = vmDockerfilePath, !df.isEmpty { return "Dockerfile" }
            if let c = vmCPUCount, let m = vmMemoryMB {
                let mStr = m >= 1024 ? "\(m / 1024)G" : "\(m)M"
                return "\(c)c·\(mStr)"
            }
            if let c = vmCPUCount { return "\(c) vCPU" }
            if let m = vmMemoryMB { return m >= 1024 ? "\(m / 1024) GB" : "\(m) MB" }
            return "Custom"
        } else {
            guard hasMacSandboxOverrides else { return nil }
            if let mode = egressMode {
                switch mode {
                case .offline: return "Offline"
                case .allowlist: return "Allowlist"
                case .full: break
                }
            }
            if secretAccessMode == .none { return "0 Secrets" }
            if hasResourceLimits { return "Capped" }
            return "Custom"
        }
    }

    init(
        egressMode: EgressNetworkMode? = nil,
        extraAllowedDomains: [String] = [],
        blockLocalNetwork: Bool? = nil,
        secretAccessMode: SessionSecretAccessMode = .inheritGlobal,
        allowedSecretIDs: [UUID] = [],
        envVars: [EnvVarEntry] = [],
        useGlobalEnvTools: Bool? = nil,
        extraReadPaths: [String] = [],
        allowHostGitConfig: Bool? = nil,
        allowSSHAgent: Bool? = nil,
        allowDockerSocket: Bool? = nil,
        cpuPriority: SandboxCPUPriority = .normal,
        maxCPUSeconds: Int? = nil,
        maxOpenFiles: Int? = nil,
        maxFileSizeMB: Int? = nil,
        vmCPUCount: Int? = nil,
        vmMemoryMB: Int? = nil,
        vmNetworkMode: PrivateVMNetworkMode? = nil,
        vmSharedHostPath: String? = nil,
        vmSharedHostReadOnly: Bool? = nil,
        vmDockerfilePath: String? = nil,
        vmDockerfileCopyContext: Bool? = nil
    ) {
        self.egressMode = egressMode
        self.extraAllowedDomains = extraAllowedDomains
        self.blockLocalNetwork = blockLocalNetwork
        self.secretAccessMode = secretAccessMode
        self.allowedSecretIDs = allowedSecretIDs
        self.envVars = envVars
        self.useGlobalEnvTools = useGlobalEnvTools
        self.extraReadPaths = extraReadPaths
        self.allowHostGitConfig = allowHostGitConfig
        self.allowSSHAgent = allowSSHAgent
        self.allowDockerSocket = allowDockerSocket
        self.cpuPriority = cpuPriority
        self.maxCPUSeconds = maxCPUSeconds
        self.maxOpenFiles = maxOpenFiles
        self.maxFileSizeMB = maxFileSizeMB
        self.vmCPUCount = vmCPUCount
        self.vmMemoryMB = vmMemoryMB
        self.vmNetworkMode = vmNetworkMode
        self.vmSharedHostPath = vmSharedHostPath
        self.vmSharedHostReadOnly = vmSharedHostReadOnly
        self.vmDockerfilePath = vmDockerfilePath
        self.vmDockerfileCopyContext = vmDockerfileCopyContext
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.egressMode = try c.decodeIfPresent(EgressNetworkMode.self, forKey: .egressMode)
        self.extraAllowedDomains = try c.decodeIfPresent([String].self, forKey: .extraAllowedDomains) ?? []
        self.blockLocalNetwork = try c.decodeIfPresent(Bool.self, forKey: .blockLocalNetwork)
        self.secretAccessMode = try c.decodeIfPresent(SessionSecretAccessMode.self, forKey: .secretAccessMode) ?? .inheritGlobal
        self.allowedSecretIDs = try c.decodeIfPresent([UUID].self, forKey: .allowedSecretIDs) ?? []
        self.envVars = try c.decodeIfPresent([EnvVarEntry].self, forKey: .envVars) ?? []
        self.useGlobalEnvTools = try c.decodeIfPresent(Bool.self, forKey: .useGlobalEnvTools)
        self.extraReadPaths = try c.decodeIfPresent([String].self, forKey: .extraReadPaths) ?? []
        self.allowHostGitConfig = try c.decodeIfPresent(Bool.self, forKey: .allowHostGitConfig)
        self.allowSSHAgent = try c.decodeIfPresent(Bool.self, forKey: .allowSSHAgent)
        self.allowDockerSocket = try c.decodeIfPresent(Bool.self, forKey: .allowDockerSocket)
        self.cpuPriority = try c.decodeIfPresent(SandboxCPUPriority.self, forKey: .cpuPriority) ?? .normal
        self.maxCPUSeconds = try c.decodeIfPresent(Int.self, forKey: .maxCPUSeconds)
        self.maxOpenFiles = try c.decodeIfPresent(Int.self, forKey: .maxOpenFiles)
        self.maxFileSizeMB = try c.decodeIfPresent(Int.self, forKey: .maxFileSizeMB)
        self.vmCPUCount = try c.decodeIfPresent(Int.self, forKey: .vmCPUCount)
        self.vmMemoryMB = try c.decodeIfPresent(Int.self, forKey: .vmMemoryMB)
        self.vmNetworkMode = try c.decodeIfPresent(PrivateVMNetworkMode.self, forKey: .vmNetworkMode)
        self.vmSharedHostPath = try c.decodeIfPresent(String.self, forKey: .vmSharedHostPath)
        self.vmSharedHostReadOnly = try c.decodeIfPresent(Bool.self, forKey: .vmSharedHostReadOnly)
        self.vmDockerfilePath = try c.decodeIfPresent(String.self, forKey: .vmDockerfilePath)
        self.vmDockerfileCopyContext = try c.decodeIfPresent(Bool.self, forKey: .vmDockerfileCopyContext)
    }
}

struct ConnectionAccount: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var enabled: Bool = true
    var envVar: String
    var accountLabel: String? = nil

    init(id: String, enabled: Bool = true, envVar: String, accountLabel: String? = nil) {
        self.id = id
        self.enabled = enabled
        self.envVar = envVar
        self.accountLabel = accountLabel
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.envVar = try c.decodeIfPresent(String.self, forKey: .envVar) ?? ""
        self.accountLabel = try c.decodeIfPresent(String.self, forKey: .accountLabel)
    }
}

struct ConnectionsConfig: Codable, Equatable, Sendable {
    var accounts: [ConnectionAccount] = []
    var mcpTargetAgents: [String] = []
    var shareMCPAuth: Bool = true

    init(
        accounts: [ConnectionAccount] = [],
        mcpTargetAgents: [String] = [],
        shareMCPAuth: Bool = true
    ) {
        self.accounts = accounts
        self.mcpTargetAgents = mcpTargetAgents
        self.shareMCPAuth = shareMCPAuth
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.accounts = try c.decodeIfPresent([ConnectionAccount].self, forKey: .accounts) ?? []
        self.mcpTargetAgents = try c.decodeIfPresent([String].self, forKey: .mcpTargetAgents) ?? []
        self.shareMCPAuth = try c.decodeIfPresent(Bool.self, forKey: .shareMCPAuth) ?? true
    }
}

struct BooBoxConfig: Codable, Equatable, Sendable {
    var version: Int = 1
    var general: GeneralConfig = GeneralConfig()
    var connections: ConnectionsConfig = ConnectionsConfig()
    var ephemeralSetup: EphemeralSetupConfig = EphemeralSetupConfig()
    var sandboxAccess: SandboxAccessConfig = SandboxAccessConfig()
    var privateVM: PrivateVMConfig = PrivateVMConfig()
    var secretsNetwork: SecretsNetworkConfig = SecretsNetworkConfig()
    var packageCache: PackageCacheConfig = PackageCacheConfig()
    var appearance: AppearanceConfig = AppearanceConfig()

    static let `default` = BooBoxConfig()

    init(
        version: Int = 1,
        general: GeneralConfig = GeneralConfig(),
        connections: ConnectionsConfig = ConnectionsConfig(),
        ephemeralSetup: EphemeralSetupConfig = EphemeralSetupConfig(),
        sandboxAccess: SandboxAccessConfig = SandboxAccessConfig(),
        privateVM: PrivateVMConfig = PrivateVMConfig(),
        secretsNetwork: SecretsNetworkConfig = SecretsNetworkConfig(),
        packageCache: PackageCacheConfig = PackageCacheConfig(),
        appearance: AppearanceConfig = AppearanceConfig()
    ) {
        self.version = version
        self.general = general
        self.connections = connections
        self.ephemeralSetup = ephemeralSetup
        self.sandboxAccess = sandboxAccess
        self.privateVM = privateVM
        self.secretsNetwork = secretsNetwork
        self.packageCache = packageCache
        self.appearance = appearance
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.general = try c.decodeIfPresent(GeneralConfig.self, forKey: .general) ?? GeneralConfig()
        self.connections = try c.decodeIfPresent(ConnectionsConfig.self, forKey: .connections) ?? ConnectionsConfig()
        let ephem = try c.decodeIfPresent(EphemeralSetupConfig.self, forKey: .ephemeralSetup) ?? EphemeralSetupConfig()
        self.ephemeralSetup = ephem
        var access = try c.decodeIfPresent(SandboxAccessConfig.self, forKey: .sandboxAccess) ?? SandboxAccessConfig()
        if access.extraReadPaths.isEmpty && !ephem.sandboxExtraReadPaths.isEmpty {
            access.extraReadPaths = ephem.sandboxExtraReadPaths
        }
        self.sandboxAccess = access
        self.privateVM = try c.decodeIfPresent(PrivateVMConfig.self, forKey: .privateVM) ?? PrivateVMConfig()
        self.secretsNetwork = try c.decodeIfPresent(SecretsNetworkConfig.self, forKey: .secretsNetwork) ?? SecretsNetworkConfig()
        self.packageCache = try c.decodeIfPresent(PackageCacheConfig.self, forKey: .packageCache) ?? PackageCacheConfig()
        self.appearance = try c.decodeIfPresent(AppearanceConfig.self, forKey: .appearance) ?? AppearanceConfig()
    }
    func applying(overrides o: SandboxOverrideConfig) -> BooBoxConfig {
        var copy = self

        if let mode = o.egressMode {
            copy.secretsNetwork.egressMode = mode
        }
        if !o.extraAllowedDomains.isEmpty {
            for dom in o.extraAllowedDomains {
                let cleaned = dom.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !cleaned.isEmpty && !copy.secretsNetwork.customAllowedDomains.contains(cleaned) {
                    copy.secretsNetwork.customAllowedDomains.append(cleaned)
                }
            }
        }
        switch o.secretAccessMode {
        case .inheritGlobal:
            break
        case .none:
            copy.secretsNetwork.secrets = []
        case .custom:
            let allowed = Set(o.allowedSecretIDs)
            copy.secretsNetwork.secrets = copy.secretsNetwork.secrets.filter { allowed.contains($0.id) }
        }

        if let blockLocal = o.blockLocalNetwork {
            copy.sandboxAccess.blockLocalNetwork = blockLocal
        }
        if let useGlobalTools = o.useGlobalEnvTools {
            copy.sandboxAccess.persistentSandboxTools = useGlobalTools
        }
        if !o.extraReadPaths.isEmpty {
            for p in o.extraReadPaths {
                let cleaned = p.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty && !copy.sandboxAccess.extraReadPaths.contains(cleaned) {
                    copy.sandboxAccess.extraReadPaths.append(cleaned)
                }
            }
        }
        if let git = o.allowHostGitConfig {
            copy.sandboxAccess.allowHostGitConfig = git
        }
        if let ssh = o.allowSSHAgent {
            copy.sandboxAccess.allowSSHAgent = ssh
        }
        if let docker = o.allowDockerSocket {
            copy.sandboxAccess.allowDockerSocket = docker
        }

        if !o.envVars.isEmpty {
            var merged = copy.ephemeralSetup.envVars
            for entry in o.envVars {
                let k = entry.key.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !k.isEmpty else { continue }
                merged.removeAll { $0.key.trimmingCharacters(in: .whitespacesAndNewlines) == k }
                merged.append(entry)
            }
            copy.ephemeralSetup.envVars = merged
            copy.ephemeralSetup.injectEnvIntoMacSandbox = true
            if !o.cleanedEnvVars.isEmpty {
                copy.ephemeralSetup.injectEnvIntoPrivateVM = true
            }
        }

        if let cpu = o.vmCPUCount {
            copy.privateVM.cpuCount = cpu
        }
        if let ram = o.vmMemoryMB {
            copy.privateVM.memoryMB = ram
        }
        if let vmNet = o.vmNetworkMode {
            copy.privateVM.networkMode = vmNet
        }
        if let path = o.vmSharedHostPath {
            copy.privateVM.sharedHostPath = path
        }
        if let ro = o.vmSharedHostReadOnly {
            copy.privateVM.sharedHostReadOnly = ro
        }
        if let dfPath = o.vmDockerfilePath {
            copy.privateVM.dockerfilePath = dfPath
            if dfPath.isEmpty {
                copy.privateVM.autoDetectDockerfile = false
            }
        }
        if let copyCtx = o.vmDockerfileCopyContext {
            copy.privateVM.dockerfileCopyContext = copyCtx
        }

        return copy
    }
}

struct ThemeRGB: Hashable, Sendable {
    let r: Double
    let g: Double
    let b: Double

    var swiftUIColor: Color {
        Color(red: r, green: g, blue: b)
    }

    var luminance: Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let val = UInt32(cleaned, radix: 16) else { return nil }
        self.r = Double((val >> 16) & 0xFF) / 255.0
        self.g = Double((val >> 8) & 0xFF) / 255.0
        self.b = Double(val & 0xFF) / 255.0
    }

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }
}

struct GhosttyThemeInfo: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let background: ThemeRGB
    let foreground: ThemeRGB
    let palette: [ThemeRGB]

    var isLight: Bool {
        background.luminance > 0.52
    }
}

@MainActor
final class BooBoxConfigManager: ObservableObject {
    static let shared = BooBoxConfigManager()

    static let popularThemeNames: [String] = [
        "Catppuccin Mocha",
        "Catppuccin Macchiato",
        "Catppuccin Frappe",
        "Catppuccin Latte",
        "TokyoNight",
        "TokyoNight Storm",
        "TokyoNight Moon",
        "Rose Pine",
        "Rose Pine Moon",
        "Rose Pine Dawn",
        "Dracula",
        "Gruvbox Dark",
        "Gruvbox Light",
        "Nord",
        "Kanagawa Wave",
        "Kanagawa Dragon",
        "Atom One Dark",
        "Solarized Dark Higher Contrast",
    ]

    @Published var config: BooBoxConfig {
        didSet {
            guard !suppressAutosave, config != oldValue else { return }
            updateThreadSafeSnapshot(config)
            persistConfigToDisk(config)
            _ = writeGhosttyOverlayFile()
            if config.packageCache.enabled {
                ensureCacheDirectories()
            }
            onConfigChanged?(oldValue, config)
        }
    }

    @Published private(set) var availableThemes: [GhosttyThemeInfo] = []
    @Published private(set) var cacheSizeBytes: Int64 = 0
    @Published private(set) var lastStatusMessage: String?

    var onConfigChanged: ((_ old: BooBoxConfig, _ new: BooBoxConfig) -> Void)?
    var onSyncLiveEnv: (() -> Void)?
    let rootDirURL: URL
    let configFileURL: URL
    let ghosttyOverrideURL: URL

    private nonisolated static let snapshotLock = NSLock()
    private nonisolated(unsafe) static var latestSnapshot: BooBoxConfig = .default
    private var suppressAutosave = false

    private init() {
        let root = BooBoxPaths.rootDirURL
        self.rootDirURL = root
        self.configFileURL = root.appendingPathComponent("config.json")
        self.ghosttyOverrideURL = root.appendingPathComponent(".ghostty-override.conf")

        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let loaded = Self.readConfig(from: configFileURL) ?? .default
        self.suppressAutosave = true
        self.config = loaded
        self.suppressAutosave = false
        updateThreadSafeSnapshot(loaded)

        if !FileManager.default.fileExists(atPath: configFileURL.path) {
            persistConfigToDisk(loaded)
        }
        _ = writeGhosttyOverlayFile()
        if loaded.packageCache.enabled {
            ensureCacheDirectories()
        }

        loadAvailableThemesAsync()
        refreshCacheSize()
    }

    nonisolated static func currentSnapshot() -> BooBoxConfig {
        snapshotLock.lock()
        let copy = latestSnapshot
        snapshotLock.unlock()
        return copy
    }

    private func updateThreadSafeSnapshot(_ value: BooBoxConfig) {
        Self.snapshotLock.lock()
        Self.latestSnapshot = value
        Self.snapshotLock.unlock()
    }

    func reloadFromDisk() {
        let old = config
        guard let loaded = Self.readConfig(from: configFileURL) else {
            lastStatusMessage = "Could not parse \(configFileURL.path)"
            return
        }
        suppressAutosave = true
        config = loaded
        suppressAutosave = false
        updateThreadSafeSnapshot(loaded)
        _ = writeGhosttyOverlayFile()
        if loaded.packageCache.enabled {
            ensureCacheDirectories()
        }
        refreshCacheSize()
        onConfigChanged?(old, loaded)
        lastStatusMessage = "Reloaded config.json"
    }

    func resetToDefaults() {
        config = .default
        lastStatusMessage = "Reset to defaults"
    }

    func openConfigInEditor() {
        if !FileManager.default.fileExists(atPath: configFileURL.path) {
            persistConfigToDisk(config)
        }
        NSWorkspace.shared.open(configFileURL)
    }

    func revealConfigInFinder() {
        if !FileManager.default.fileExists(atPath: configFileURL.path) {
            persistConfigToDisk(config)
        }
        NSWorkspace.shared.activateFileViewerSelecting([configFileURL])
    }

    func revealCacheInFinder() {
        let url = config.packageCache.resolvedCacheURL()
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func persistConfigToDisk(_ cfg: BooBoxConfig) {
        try? FileManager.default.createDirectory(at: rootDirURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(cfg) {
            try? data.write(to: configFileURL, options: .atomic)
            chmod(configFileURL.path, 0o600)
        }
    }

    private static func readConfig(from url: URL) -> BooBoxConfig? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BooBoxConfig.self, from: data)
    }

    @discardableResult
    func writeGhosttyOverlayFile() -> String? {
        var lines: [String] = [
            "# Managed by boo_box Settings (~/boo_box/config.json)",
            "clipboard-read = ask",
        ]
        if let theme = config.appearance.themeName,
           !theme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("theme = \(theme)")
        }
        if let fontSize = config.appearance.fontSize {
            let clamped = min(max(fontSize, 9.0), 32.0)
            lines.append(String(format: "font-size = %.1f", clamped))
        }
        if config.appearance.backgroundOpacity < 0.999 {
            let clamped = min(max(config.appearance.backgroundOpacity, 0.70), 1.0)
            lines.append(String(format: "background-opacity = %.2f", clamped))
        }

        let body = lines.joined(separator: "\n") + "\n"
        do {
            try FileManager.default.createDirectory(at: rootDirURL, withIntermediateDirectories: true)
            try body.write(to: ghosttyOverrideURL, atomically: true, encoding: .utf8)
            return ghosttyOverrideURL.path
        } catch {
            return nil
        }
    }

    func ensureCacheDirectories() {
        let base = config.packageCache.resolvedCacheURL()
        let fm = FileManager.default
        let subdirs = ["pnpm", "npm", "bun", "uv", "pip", "cargo"]
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        for sub in subdirs {
            try? fm.createDirectory(at: base.appendingPathComponent(sub, isDirectory: true), withIntermediateDirectories: true)
        }
    }

    func refreshCacheSize() {
        let base = config.packageCache.resolvedCacheURL()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let bytes = Self.directoryByteSize(base)
            DispatchQueue.main.async { [weak self] in
                self?.cacheSizeBytes = bytes
            }
        }
    }

    func clearPackageCache() {
        let base = config.packageCache.resolvedCacheURL()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let fm = FileManager.default
            if let children = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) {
                for child in children {
                    try? fm.removeItem(at: child)
                }
            }
            DispatchQueue.main.async { [weak self] in
                self?.ensureCacheDirectories()
                self?.refreshCacheSize()
                self?.lastStatusMessage = "Cleared shared package cache"
            }
        }
    }

    var formattedCacheSize: String {
        ByteCountFormatter.string(fromByteCount: cacheSizeBytes, countStyle: .file)
    }

    private nonisolated static func directoryByteSize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                  vals.isRegularFile == true else { continue }
            total += Int64(vals.totalFileAllocatedSize ?? vals.fileSize ?? 0)
        }
        return total
    }

    private func loadAvailableThemesAsync() {
        let themesDir = Self.resolveGhosttyThemesDirectory()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let themesDir else { return }
            let parsed = Self.scanGhosttyThemes(in: themesDir)
            DispatchQueue.main.async { [weak self] in
                self?.availableThemes = parsed
            }
        }
    }

    private static func resolveGhosttyThemesDirectory() -> URL? {
        let fm = FileManager.default
        let candidates: [String?] = [
            ProcessInfo.processInfo.environment["GHOSTTY_RESOURCES_DIR"].map { "\($0)/themes" },
            Bundle.main.resourceURL?.appendingPathComponent("ghostty/themes").path,
            "/Applications/Ghostty.app/Contents/Resources/ghostty/themes",
        ]
        for case let path? in candidates {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return nil
    }

    private nonisolated static func scanGhosttyThemes(in directory: URL) -> [GhosttyThemeInfo] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }

        var results: [GhosttyThemeInfo] = []
        results.reserveCapacity(names.count)

        for name in names where !name.hasPrefix(".") {
            let fileURL = directory.appendingPathComponent(name)
            guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }

            var bg = ThemeRGB(r: 0.11, g: 0.12, b: 0.15)
            var fg = ThemeRGB(r: 0.90, g: 0.92, b: 0.95)
            var paletteMap: [Int: ThemeRGB] = [:]

            for rawLine in content.split(separator: "\n", omittingEmptySubsequences: true) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("#") { continue }
                guard let eqIdx = line.firstIndex(of: "=") else { continue }
                let key = line[..<eqIdx].trimmingCharacters(in: .whitespaces)
                let val = line[line.index(after: eqIdx)...].trimmingCharacters(in: .whitespaces)

                switch key {
                case "background":
                    if let parsed = ThemeRGB(hex: val) { bg = parsed }
                case "foreground":
                    if let parsed = ThemeRGB(hex: val) { fg = parsed }
                case "palette":
                    if let innerEq = val.firstIndex(of: "="),
                       let idx = Int(val[..<innerEq].trimmingCharacters(in: .whitespaces)),
                       (1...6).contains(idx),
                       let parsed = ThemeRGB(hex: String(val[val.index(after: innerEq)...])) {
                        paletteMap[idx] = parsed
                    }
                default:
                    break
                }
            }

            let orderedAccents = (1...6).compactMap { paletteMap[$0] }
            results.append(GhosttyThemeInfo(
                name: name,
                background: bg,
                foreground: fg,
                palette: orderedAccents.isEmpty ? [fg] : orderedAccents
            ))
        }

        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
