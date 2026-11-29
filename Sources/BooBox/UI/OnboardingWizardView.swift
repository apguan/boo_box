import AppKit
import SwiftUI

enum OnboardingStep: Int, CaseIterable, Identifiable {
    case welcome = 0
    case credentials = 1
    case proxyCA = 2
    case ready = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .welcome: "Welcome"
        case .credentials: "Credentials"
        case .proxyCA: "Proxy CA"
        case .ready: "Ready"
        }
    }

    var symbol: String {
        switch self {
        case .welcome: "lock.shield.fill"
        case .credentials: "key.fill"
        case .proxyCA: "checkmark.seal.fill"
        case .ready: "sparkles"
        }
    }
}

struct ManualOnboardingCredential: Identifiable, Equatable {
    let id = UUID()
    let label: String
    let envVar: String
    let source: VaultSecretSource
    let secretValue: String
    let onePasswordRef: String
    let allowedHosts: [String]
    let baseURLVar: String
    let baseURLPathPrefix: String

    var previewText: String {
        switch source {
        case .keychain:
            return HostCredentialImporter.maskSecret(secretValue)
        case .onePassword:
            return onePasswordRef
        }
    }
}

@MainActor
private final class OnboardingWizardState: ObservableObject {
    @Published var step: OnboardingStep = .welcome
    @Published var isScanningCredentials = true
    @Published var discoveredCredentials: [DiscoveredHostCredential] = []
    @Published var selectedCredentialIDs: Set<String> = []
    @Published var importedCount: Int = 0
    @Published var manualCredentials: [ManualOnboardingCredential] = []
    @Published var manualEnvVar = ""
    @Published var manualSource: VaultSecretSource = .keychain
    @Published var manualSecretValue = ""
    @Published var manualOnePasswordRef = ""
    @Published var manualAllowedHosts = ""
    @Published var manualBaseURLVar = ""
    @Published var manualBaseURLPrefix = ""
    @Published var showManualBaseURL = false
    @Published var manualError: String?
    @Published var cliInstalled = false
    @Published var cliStatusMessage: String?
    @Published var proxyPort: UInt16?
    @Published var keychainCATrusted = false
    @Published var caFingerprint: String?
    @Published var caBusy = false
    @Published var caStatusMessage: String?
    @Published var caStatusIsError = false
    @Published var detectedAgents: [String] = []

    func bootstrap() {
        if let forcedRaw = ProcessInfo.processInfo.environment["BOOBOX_FORCE_ONBOARDING_STEP"],
           let forcedIdx = Int(forcedRaw),
           let forcedStep = OnboardingStep(rawValue: forcedIdx - 1) {
            step = forcedStep
        }

        cliInstalled = Self.isBooCLIInstalled()

        // Pre-warm proxy sidecar + scan host credentials & CA trust in background so Steps 2-4 are instant
        isScanningCredentials = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let port = SecretsVaultManager.shared.currentProxyPort ?? SecretsVaultManager.shared.startIfNeeded()
            let fp = SecretsVaultManager.shared.caFingerprintSHA256
            let kcTrusted = SecretsVaultManager.shared.isLocalCATrustedInKeychain(forceRefresh: true)
            let found = HostCredentialImporter.shared.scanHostCredentials()
            let agents = ConnectionsManager.shared.detectInstalledAgents().map(\.displayName)

            DispatchQueue.main.async {
                guard let self else { return }
                self.proxyPort = port
                self.caFingerprint = fp
                self.keychainCATrusted = kcTrusted
                self.discoveredCredentials = found
                let fresh = found.filter { !$0.alreadyInVault }.map(\.id)
                self.selectedCredentialIDs = Set(fresh.isEmpty ? found.map(\.id) : fresh)
                self.detectedAgents = agents
                self.isScanningCredentials = false
            }
        }
    }

    func rescanCredentials() {
        isScanningCredentials = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = HostCredentialImporter.shared.scanHostCredentials()
            let kcTrusted = SecretsVaultManager.shared.isLocalCATrustedInKeychain(forceRefresh: true)
            DispatchQueue.main.async {
                guard let self else { return }
                self.discoveredCredentials = found
                self.keychainCATrusted = kcTrusted
                let fresh = found.filter { !$0.alreadyInVault }.map(\.id)
                self.selectedCredentialIDs = Set(fresh.isEmpty ? found.map(\.id) : fresh)
                self.isScanningCredentials = false
            }
        }
    }
    var canStageManualCredential: Bool {
        let env = manualEnvVar.trimmingCharacters(in: .whitespacesAndNewlines)
        let hosts = parsedManualHosts
        guard !env.isEmpty, !hosts.isEmpty else { return false }
        switch manualSource {
        case .keychain:
            return !manualSecretValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .onePassword:
            return manualOnePasswordRef.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("op://")
        }
    }

    var totalPendingCredentialCount: Int {
        let autoCount = isScanningCredentials ? 0 : selectedCredentialIDs.count
        return autoCount + manualCredentials.count + (canStageManualCredential ? 1 : 0)
    }

    private var parsedManualHosts: [String] {
        manualAllowedHosts
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    func applyManualPreset(_ preset: VaultSecretEntry.Preset) {
        manualEnvVar = preset.envVar
        manualAllowedHosts = preset.allowedHosts.joined(separator: ", ")
        manualBaseURLVar = preset.baseURLVar
        manualBaseURLPrefix = preset.baseURLPathPrefix
        manualError = nil
    }

    @discardableResult
    func stageManualCredential() -> Bool {
        let env = manualEnvVar.trimmingCharacters(in: .whitespacesAndNewlines)
        let hosts = parsedManualHosts
        guard !env.isEmpty else {
            manualError = "Enter an environment variable name (e.g. ANTHROPIC_API_KEY)."
            return false
        }
        guard !hosts.isEmpty else {
            manualError = "Enter at least one allowed upstream host (e.g. api.anthropic.com)."
            return false
        }
        let secretVal = manualSecretValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let opRef = manualOnePasswordRef.trimmingCharacters(in: .whitespacesAndNewlines)
        switch manualSource {
        case .keychain:
            guard !secretVal.isEmpty else {
                manualError = "Paste a secret value or switch to 1Password (op://)."
                return false
            }
        case .onePassword:
            guard opRef.hasPrefix("op://") else {
                manualError = "1Password reference must start with op://."
                return false
            }
        }

        let matchedLabel = VaultSecretEntry.presets.first {
            $0.envVar.caseInsensitiveCompare(env) == .orderedSame
        }?.label ?? env

        let item = ManualOnboardingCredential(
            label: matchedLabel,
            envVar: env,
            source: manualSource,
            secretValue: secretVal,
            onePasswordRef: opRef,
            allowedHosts: hosts,
            baseURLVar: manualBaseURLVar.trimmingCharacters(in: .whitespacesAndNewlines),
            baseURLPathPrefix: manualBaseURLPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        manualCredentials.removeAll { $0.envVar.caseInsensitiveCompare(env) == .orderedSame }
        manualCredentials.append(item)

        // Clear inputs for quick next key entry
        manualEnvVar = ""
        manualSecretValue = ""
        manualOnePasswordRef = ""
        manualAllowedHosts = ""
        manualBaseURLVar = ""
        manualBaseURLPrefix = ""
        manualError = nil
        return true
    }

    func removeManualCredential(_ id: UUID) {
        manualCredentials.removeAll { $0.id == id }
    }

    @discardableResult
    func commitAllSelectedCredentials() -> Int {
        if canStageManualCredential {
            _ = stageManualCredential()
        }
        var saved = 0
        let chosenAuto = discoveredCredentials.filter { selectedCredentialIDs.contains($0.id) }
        if !chosenAuto.isEmpty {
            saved += HostCredentialImporter.shared.importCredentials(chosenAuto)
        }

        var importedGitHubToken: String? = nil
        for item in manualCredentials {
            let existingIdx = BooBoxConfigManager.shared.config.secretsNetwork.secrets.firstIndex {
                $0.envVar.caseInsensitiveCompare(item.envVar) == .orderedSame
            }
            let entryID: UUID
            if let idx = existingIdx {
                entryID = BooBoxConfigManager.shared.config.secretsNetwork.secrets[idx].id
                BooBoxConfigManager.shared.config.secretsNetwork.secrets[idx].enabled = true
                BooBoxConfigManager.shared.config.secretsNetwork.secrets[idx].source = item.source
                BooBoxConfigManager.shared.config.secretsNetwork.secrets[idx].onePasswordRef = item.source == .onePassword ? item.onePasswordRef : ""
                BooBoxConfigManager.shared.config.secretsNetwork.secrets[idx].allowedHosts = item.allowedHosts
                BooBoxConfigManager.shared.config.secretsNetwork.secrets[idx].baseURLVar = item.baseURLVar
                BooBoxConfigManager.shared.config.secretsNetwork.secrets[idx].baseURLPathPrefix = item.baseURLPathPrefix
            } else {
                let entry = VaultSecretEntry(
                    envVar: item.envVar,
                    source: item.source,
                    onePasswordRef: item.source == .onePassword ? item.onePasswordRef : "",
                    allowedHosts: item.allowedHosts,
                    baseURLVar: item.baseURLVar,
                    baseURLPathPrefix: item.baseURLPathPrefix,
                    enabled: true
                )
                entryID = entry.id
                BooBoxConfigManager.shared.config.secretsNetwork.secrets.append(entry)
            }

            if item.source == .keychain {
                do {
                    try SecretsVaultManager.shared.saveKeychainSecret(item.secretValue, for: entryID)
                    saved += 1
                    if item.envVar == "GH_TOKEN" || item.envVar == "GITHUB_TOKEN" {
                        importedGitHubToken = item.secretValue
                    }
                } catch {
                    continue
                }
            } else {
                saved += 1
            }
        }

        if !manualCredentials.isEmpty {
            BooBoxConfigManager.shared.config.secretsNetwork.hasCompletedCredentialOnboarding = true
            BooBoxConfigManager.shared.config.secretsNetwork.proxyEnabled = true
            SecretsVaultManager.shared.syncPolicyToProxy()
            manualCredentials.removeAll()
        }
        if let ghTok = importedGitHubToken {
            DispatchQueue.global(qos: .utility).async {
                _ = ConnectionsManager.shared.configureHostGitForGitHub(token: ghTok)
            }
        }
        importedCount = saved
        return saved
    }


    func installBooCLI() {
        let fm = FileManager.default
        let dstDir = (NSHomeDirectory() as NSString).appendingPathComponent(".local/bin")
        let dstPath = (dstDir as NSString).appendingPathComponent("boo")

        let candidates: [String] = [
            Bundle.main.resourceURL?.appendingPathComponent("bin/boo").path ?? "",
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("scripts/boo").path,
        ].filter { !$0.isEmpty && fm.fileExists(atPath: $0) }

        guard let src = candidates.first else {
            cliStatusMessage = "Could not locate bundled boo CLI script."
            return
        }
        do {
            try fm.createDirectory(atPath: dstDir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: dstPath) {
                try fm.removeItem(atPath: dstPath)
            }
            try fm.copyItem(atPath: src, toPath: dstPath)
            chmod(dstPath, 0o755)
            cliInstalled = true
            cliStatusMessage = "Installed ~/.local/bin/boo — run \"boo .\" in any repo."
        } catch {
            cliStatusMessage = "Install failed: \(error.localizedDescription)"
        }
    }

    func trustLocalCA() {
        caBusy = true
        caStatusMessage = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try SecretsVaultManager.shared.trustLocalCAInLoginKeychain()
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.caBusy = false
                    self.keychainCATrusted = true
                    self.caStatusIsError = false
                    self.caStatusMessage = "Trusted in Login Keychain — macOS Go & native CLIs now use phantom tokens."
                    BooBoxConfigManager.shared.onSyncLiveEnv?()
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.caStatusIsError = true
                    self.caStatusMessage = error.localizedDescription
                }
            }
        }
    }

    func removeLocalCA() {
        caBusy = true
        caStatusMessage = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try SecretsVaultManager.shared.removeLocalCAFromLoginKeychain()
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.caBusy = false
                    self.keychainCATrusted = false
                    self.caStatusIsError = false
                    self.caStatusMessage = "Removed from Login Keychain (env-var CA remains active)."
                    BooBoxConfigManager.shared.onSyncLiveEnv?()
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.caStatusIsError = true
                    self.caStatusMessage = error.localizedDescription
                }
            }
        }
    }

    private static func isBooCLIInstalled() -> Bool {
        let p = (NSHomeDirectory() as NSString).appendingPathComponent(".local/bin/boo")
        return FileManager.default.isExecutableFile(atPath: p)
    }
}

/// Interactive 4-step Initial Setup Assistant presented on first launch (and re-openable anytime
/// via `boo_box → Setup Assistant…`, Command Palette `⌘P`, or `Settings → General`).
struct OnboardingWizardView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var configManager = BooBoxConfigManager.shared
    @StateObject private var state = OnboardingWizardState()
    @Environment(\.dismiss) private var dismiss

    private let mintAccent = Color(red: 0.25, green: 0.84, blue: 0.72)
    private let vmBlue = Color(red: 0.38, green: 0.72, blue: 1.0)
    private let hostRed = Color(red: 1.0, green: 0.42, blue: 0.38)

    var body: some View {
        VStack(spacing: 0) {
            topStepBar
            Divider()

            ScrollView {
                Group {
                    switch state.step {
                    case .welcome:
                        welcomeStep
                    case .credentials:
                        credentialsStep
                    case .proxyCA:
                        proxyCAStep
                    case .ready:
                        readyStep
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            footerBar
        }
        .frame(width: 680, height: 540)
        .onAppear { state.bootstrap() }
    }

    // MARK: - Top Step Progress Bar

    private var topStepBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(mintAccent)
                Text("boo_box Setup")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
            }

            Spacer()

            HStack(spacing: 6) {
                ForEach(OnboardingStep.allCases) { step in
                    let isCurrent = state.step == step
                    let isDone = step.rawValue < state.step.rawValue
                    Button {
                        state.step = step
                    } label: {
                        HStack(spacing: 5) {
                            ZStack {
                                Circle()
                                    .fill(isCurrent ? mintAccent : (isDone ? mintAccent.opacity(0.22) : Color.primary.opacity(0.08)))
                                    .frame(width: 18, height: 18)
                                if isDone {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(mintAccent)
                                } else {
                                    Text("\(step.rawValue + 1)")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundStyle(isCurrent ? Color.black : Color.secondary)
                                }
                            }
                            Text(step.title)
                                .font(.system(size: 11, weight: isCurrent ? .semibold : .medium))
                                .foregroundStyle(isCurrent ? .primary : .secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(isCurrent ? mintAccent.opacity(0.14) : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.025))
    }

    // MARK: - Step 1: Welcome & Execution Modes

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Welcome to boo_box")
                    .font(.system(size: 20, weight: .bold))
                Text("A native Ghostty terminal where every tab runs inside an isolated sandbox — built for safely running AI coding agents without risking your Mac, repos, or API keys.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 3 Modes Overview
            HStack(alignment: .top, spacing: 10) {
                modeCard(
                    title: "macOS Sandbox",
                    shortcut: "⌘T · boo .",
                    color: mintAccent,
                    symbol: "lock.shield.fill",
                    summary: "~20 ms CoW Overlay + Seatbelt kernel isolation. Agents edit or rm -rf freely without touching your real repo or $HOME."
                )
                modeCard(
                    title: "Private Linux VM",
                    shortcut: "⇧⌘N",
                    color: vmBlue,
                    symbol: "cpu",
                    summary: "Ephemeral arm64 Linux microVM with Dockerfile setup, automatic port forwarding, and host proxy even in Offline mode."
                )
                modeCard(
                    title: "Host Shell",
                    shortcut: "⌥⌘T",
                    color: hostRed,
                    symbol: "exclamationmark.triangle.fill",
                    summary: "Unsandboxed escape hatch with an unmistakable red banner for brew upgrades and host administration."
                )
            }

            // Default Outbound Network Policy
            VStack(alignment: .leading, spacing: 8) {
                Text("Default Outbound Network Policy")
                    .font(.system(size: 12.5, weight: .semibold))
                Picker("", selection: $configManager.config.secretsNetwork.egressMode) {
                    ForEach(EgressNetworkMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(configManager.config.secretsNetwork.egressMode.summary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
            )

            // `boo` CLI check
            HStack(spacing: 10) {
                Image(systemName: state.cliInstalled ? "checkmark.circle.fill" : "terminal")
                    .font(.system(size: 15))
                    .foregroundStyle(state.cliInstalled ? mintAccent : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.cliInstalled ? "boo CLI ready at ~/.local/bin/boo" : "Install boo CLI helper")
                        .font(.system(size: 12, weight: .medium))
                    Text(state.cliStatusMessage ?? "Launch any project in a ~20 ms CoW sandbox directly from any terminal with \"boo .\".")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !state.cliInstalled {
                    Button("Install CLI") { state.installBooCLI() }
                        .controlSize(.small)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
            )
        }
    }

    private func modeCard(title: String, shortcut: String, color: Color, symbol: String, summary: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(color)
                Spacer()
                Text(shortcut)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(color.opacity(0.14)))
            }
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
            Text(summary)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(11)
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(color.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(color.opacity(0.22), lineWidth: 1)
                )
        )
    }

    // MARK: - Step 2: Pull Existing Mac Credentials into Secure Sidecar

    private var credentialsStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Pull Credentials into the Secure Sidecar")
                    .font(.system(size: 18, weight: .bold))
                Text("Auto-import existing keys or paste any additional API keys once so every sandbox & Linux VM starts logged in automatically. Real values stay in ~/boo_box/vault/ (Seatbelt-denied) — sandboxes only ever see unique worthless phantom tokens (bbx_ph_...).")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 1. Auto-detected credentials on this Mac
            if state.isScanningCredentials {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Scanning shell environment and CLI logins (gh, ~/.npmrc, Vercel, Fly, Stripe, Cloudflare)…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.03))
                )
            } else if state.discoveredCredentials.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "key.viewfinder")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("No credentials auto-detected in shell env or CLI logins")
                            .font(.system(size: 12, weight: .medium))
                        Text("Add any API keys below (or paste 1Password op:// references).")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Rescan") { state.rescanCredentials() }
                        .controlSize(.small)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.03))
                )
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("Auto-detected on this Mac (\(state.discoveredCredentials.count))")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(mintAccent)
                        Spacer()
                        Button(state.selectedCredentialIDs.count == state.discoveredCredentials.count ? "Deselect All" : "Select All") {
                            if state.selectedCredentialIDs.count == state.discoveredCredentials.count {
                                state.selectedCredentialIDs.removeAll()
                            } else {
                                state.selectedCredentialIDs = Set(state.discoveredCredentials.map(\.id))
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11))
                        Button("Rescan") { state.rescanCredentials() }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11))
                    }

                    ForEach(state.discoveredCredentials) { item in
                        let checked = state.selectedCredentialIDs.contains(item.id)
                        HStack(alignment: .top, spacing: 10) {
                            Toggle("", isOn: Binding(
                                get: { checked },
                                set: { isOn in
                                    if isOn { state.selectedCredentialIDs.insert(item.id) } else { state.selectedCredentialIDs.remove(item.id) }
                                }
                            ))
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                            .padding(.top, 2)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(item.label)
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(item.envVar)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    Text(item.maskedPreview)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                    if item.alreadyInVault {
                                        Text("in vault")
                                            .font(.system(size: 9.5, weight: .medium))
                                            .foregroundStyle(mintAccent)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(mintAccent.opacity(0.14)))
                                    }
                                }
                                HStack(spacing: 5) {
                                    Text("From \(item.sourceDescription)")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                    Text("·")
                                        .foregroundStyle(.tertiary)
                                    Text("Allowed only for \(item.allowedHosts.joined(separator: ", "))")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                        }
                        .padding(9)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(checked ? 0.055 : 0.025))
                        )
                    }
                }
            }

            // 2. Staged manual keys (if added)
            if !state.manualCredentials.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Queued to add manually (\(state.manualCredentials.count))")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(vmBlue)
                    ForEach(state.manualCredentials) { item in
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(mintAccent)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(item.label)
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(item.envVar)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    Text(item.previewText)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                    Text(item.source == .onePassword ? "1Password" : "manual")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(vmBlue)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(vmBlue.opacity(0.14)))
                                }
                                Text("Allowed only for \(item.allowedHosts.joined(separator: ", "))")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                state.removeManualCredential(item.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 11))
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(9)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(vmBlue.opacity(0.06))
                        )
                    }
                }
            }

            // 3. Inline manual key input (for keys not auto-detected)
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("Add Keys Manually")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Click a preset or enter any custom env var + host")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                FlowChipLayout(spacing: 5) {
                    ForEach(VaultSecretEntry.presets) { preset in
                        let isSelectedPreset = state.manualEnvVar.caseInsensitiveCompare(preset.envVar) == .orderedSame
                        Button(preset.label) {
                            state.applyManualPreset(preset)
                        }
                        .buttonStyle(.bordered)
                        .tint(isSelectedPreset ? mintAccent : nil)
                        .controlSize(.mini)
                    }
                }

                HStack(spacing: 8) {
                    TextField("ENV_VAR (e.g. ANTHROPIC_API_KEY)", text: $state.manualEnvVar)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                    Picker("", selection: $state.manualSource) {
                        ForEach(VaultSecretSource.allCases) { src in
                            Text(src.label).tag(src)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 145)
                }

                if state.manualSource == .keychain {
                    SecureField("Paste API key or token (stored only in ~/boo_box/vault/)", text: $state.manualSecretValue)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                } else {
                    TextField("op://Vault/Item/credential", text: $state.manualOnePasswordRef)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                }

                HStack(spacing: 8) {
                    TextField("Allowed hosts (e.g. api.anthropic.com)", text: $state.manualAllowedHosts)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))

                    Button {
                        state.showManualBaseURL.toggle()
                    } label: {
                        Image(systemName: state.showManualBaseURL ? "chevron.up" : "slider.horizontal.3")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Optional Base-URL override var & path prefix")

                    Button("Add Key") {
                        _ = state.stageManualCredential()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!state.canStageManualCredential)
                }

                if state.showManualBaseURL {
                    HStack(spacing: 8) {
                        TextField("Optional BASE_URL env var (e.g. OPENAI_BASE_URL)", text: $state.manualBaseURLVar)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))
                        TextField("Path prefix (e.g. /v1)", text: $state.manualBaseURLPrefix)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(width: 145)
                    }
                }

                if let err = state.manualError {
                    Text(err)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
            )
        }
    }

    // MARK: - Step 3: Selective TLS MITM & Local Proxy CA

    private var proxyCAStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("How Phantom Secrets Work Across HTTPS Tools")
                    .font(.system(size: 18, weight: .bold))
                Text("boobox-proxy uses Selective Per-Host TLS MITM: it intercepts HTTPS strictly for hosts bound to a Vault secret (like github.com, registry.npmjs.org, or api.anthropic.com) to swap phantom → real keys in host RAM. Every other website stays untouched end-to-end encrypted.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 10) {
                SettingsToggleRow(
                    title: "Enable Selective TLS MITM for secret-bound hosts",
                    subtitle: "Private CA key stays Seatbelt-denied in ~/boo_box/vault/proxy-ca-key.pem (0600, excluded from Time Machine). Sandboxes only see the public cert.",
                    isOn: $configManager.config.secretsNetwork.selectiveMITMEnabled
                )
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
            )

            // Built-in env-var coverage vs Optional Login Keychain trust
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(mintAccent)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Already active out of the box (zero macOS Keychain changes)")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Works automatically for git, npm, curl, Node, Bun (omp & opencode), Python, uv, LLM SDKs, and 100% of tools inside Private Linux VMs (including gh, fly, and stripe).")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Divider()

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: state.keychainCATrusted ? "checkmark.seal.fill" : "shield.lefthalf.filled")
                        .font(.system(size: 15))
                        .foregroundStyle(state.keychainCATrusted ? mintAccent : .orange)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(state.keychainCATrusted
                             ? "Local Proxy CA trusted in Login Keychain"
                             : "Optional: Trust CA for macOS Go & Native CLIs (gh, fly, stripe, supabase)")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Go binaries on macOS ignore SSL_CERT_FILE and check Login Keychain instead. Trusting this Mac's local CA once (Touch ID, no sudo) gives every macOS Go/Swift CLI phantom tokens too. Removable in 1 click anytime.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        if let fp = state.caFingerprint, !fp.isEmpty {
                            Text("Local CA SHA-256: \(fp.prefix(16))…\(fp.suffix(8))")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }

                        if let msg = state.caStatusMessage {
                            Text(msg)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(state.caStatusIsError ? .red : mintAccent)
                                .padding(.top, 2)
                        }

                        HStack(spacing: 8) {
                            if state.keychainCATrusted {
                                Button("Remove CA from Keychain") { state.removeLocalCA() }
                                    .controlSize(.small)
                                    .disabled(state.caBusy)
                            } else {
                                Button(state.caBusy ? "Waiting for Touch ID…" : "Trust Local CA in Login Keychain…") {
                                    state.trustLocalCA()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(state.caBusy || !configManager.config.secretsNetwork.selectiveMITMEnabled)
                            }
                        }
                        .padding(.top, 4)
                    }
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
            )
        }
    }

    // MARK: - Step 4: Ready & Shortcuts

    private var readyStep: some View {
        let activeVaultCount = configManager.config.secretsNetwork.secrets.filter { $0.enabled }.count
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(mintAccent)
                    Text("You're Ready to Sandbox")
                        .font(.system(size: 20, weight: .bold))
                }
                Text("Open any project folder or press ⌘T — your credentials and guardrails are wired into every new macOS Sandbox and Private Linux VM automatically.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Live summary
            VStack(alignment: .leading, spacing: 8) {
                summaryRow(
                    symbol: "key.fill",
                    color: activeVaultCount > 0 ? mintAccent : .secondary,
                    text: activeVaultCount > 0
                        ? "\(activeVaultCount) credential(s) protected in Host Vault (unique phantom tokens per tab)"
                        : "Host Vault ready (add API keys or 1Password op:// anytime in Settings → Secrets & Network)"
                )
                summaryRow(
                    symbol: "network.badge.shield.half.filled",
                    color: mintAccent,
                    text: "Outbound policy: \(configManager.config.secretsNetwork.egressMode.label) · Selective MITM: \(state.keychainCATrusted ? "Full macOS + Linux VM coverage" : "Env-var CA + full Linux VM coverage")"
                )
                summaryRow(
                    symbol: "cpu",
                    color: vmBlue,
                    text: "Private Linux MicroVMs route through host proxy over vsock:5125 (works even in Offline 0-NIC mode)"
                )
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(mintAccent.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(mintAccent.opacity(0.20), lineWidth: 1)
                    )
            )

            // Detected Agents + MCP Connections link
            HStack(spacing: 10) {
                Image(systemName: "link.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(mintAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.detectedAgents.isEmpty
                         ? "1-Click MCP Server OAuth (Notion, Linear, Vercel, Supabase…)"
                         : "Detected agents: \(state.detectedAgents.joined(separator: ", "))")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Connect Notion, Linear, Vercel, Supabase, Stripe, Sentry, or Cloudflare MCPs once in Settings → Connections and sync to all agents.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open Connections…") {
                    completeSetup()
                    SettingsNavState.shared.selectedTab = .connections
                    store.openSettings()
                }
                .controlSize(.small)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
            )

            // Essential shortcuts cheat sheet
            VStack(alignment: .leading, spacing: 8) {
                Text("Essential Shortcuts")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 5) {
                        shortcutRow("⌘T", "New macOS Sandbox")
                        shortcutRow("⇧⌘O", "Open Folder (~20 ms CoW Overlay)")
                        shortcutRow("⇧⌘N", "New Private Linux MicroVM")
                        shortcutRow("⌥⌘T", "Unsandboxed Host Shell")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 5) {
                        shortcutRow("⌘P", "Command Palette & Quick Switch")
                        shortcutRow("⌥⌘,", "Configure Active Sandbox")
                        shortcutRow("⌘D / ⇧⌘D", "Split Pane Right / Down")
                        shortcutRow("boo .", "Open Current Dir from Any Shell")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.03))
            )
        }
    }

    private func summaryRow(symbol: String, color: Color, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 16)
            Text(text)
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func shortcutRow(_ keys: String, _ desc: String) -> some View {
        HStack(spacing: 8) {
            Text(keys)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.08)))
                .frame(width: 68, alignment: .center)
            Text(desc)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Footer Navigation Bar

    private var footerBar: some View {
        HStack(spacing: 10) {
            if state.step != .ready {
                Button("Skip Setup") {
                    completeSetup()
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }

            Spacer()

            if state.step.rawValue > 0 {
                Button("Back") {
                    if let prev = OnboardingStep(rawValue: state.step.rawValue - 1) {
                        state.step = prev
                    }
                }
            }

            switch state.step {
            case .welcome:
                Button("Next: Credentials") {
                    state.step = .credentials
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)

            case .credentials:
                let total = state.totalPendingCredentialCount
                if total > 0 {
                    Button("Skip") {
                        state.step = .proxyCA
                    }
                    Button("Import \(total) & Continue") {
                        _ = state.commitAllSelectedCredentials()
                        state.step = .proxyCA
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Continue") {
                        state.step = .proxyCA
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }

            case .proxyCA:
                Button(state.keychainCATrusted ? "Continue" : "Continue without Keychain CA") {
                    state.step = .ready
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)

            case .ready:
                Button("Open a Project Folder…") {
                    completeSetup()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        store.openProjectFolderPicker()
                    }
                }
                Button("Start Using boo_box") {
                    completeSetup()
                    if store.sessions.isEmpty {
                        store.newSession(mode: .sandbox)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.02))
    }

    private func completeSetup() {
        configManager.config.general.hasCompletedInitialSetup = true
        configManager.config.secretsNetwork.hasCompletedCredentialOnboarding = true
        store.isInitialSetupOpen = false
        dismiss()
    }
}
