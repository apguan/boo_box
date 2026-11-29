import AppKit
import SwiftUI

enum OnboardingStep: Int, CaseIterable, Identifiable {
    case welcome = 0
    case keys = 1
    case protection = 2
    case ready = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .welcome: "Welcome"
        case .keys: "Keys"
        case .protection: "Protection"
        case .ready: "Done"
        }
    }
}

struct InlineManualServiceSpec: Identifiable {
    var id: String { envVar }
    let label: String
    let envVar: String
    let placeholder: String
    let allowedHosts: [String]
    let baseURLVar: String
    let baseURLPathPrefix: String
}

struct CustomOnboardingKey: Identifiable, Equatable {
    let id = UUID()
    let envVar: String
    let source: VaultSecretSource
    let secretValue: String
    let onePasswordRef: String
    let allowedHosts: [String]
    let baseURLVar: String
    let baseURLPathPrefix: String

    var previewText: String {
        source == .onePassword ? onePasswordRef : HostCredentialImporter.maskSecret(secretValue)
    }
}

@MainActor
private final class OnboardingWizardState: ObservableObject {
    @Published var step: OnboardingStep = .welcome
    @Published var isScanningCredentials = true
    @Published var discoveredCredentials: [DiscoveredHostCredential] = []
    @Published var selectedCredentialIDs: Set<String> = []
    /// Direct inline paste values keyed by `envVar` (e.g. `ANTHROPIC_API_KEY` -> `"sk-ant-..."`).
    @Published var inlinePastedValues: [String: String] = [:]
    /// Additional custom keys or 1Password (`op://`) refs staged from the collapsed disclosure.
    @Published var customKeys: [CustomOnboardingKey] = []
    @Published var showCustomKeyForm = false
    @Published var customEnvVar = ""
    @Published var customSource: VaultSecretSource = .keychain
    @Published var customSecretValue = ""
    @Published var customOnePasswordRef = ""
    @Published var customAllowedHosts = ""
    @Published var customError: String?

    @Published var showTechnicalProxyDetails = false
    @Published var cliInstalled = false
    @Published var cliStatusMessage: String?
    @Published var proxyPort: UInt16?
    @Published var keychainCATrusted = false
    @Published var caFingerprint: String?
    @Published var caBusy = false
    @Published var caStatusMessage: String?
    @Published var caStatusIsError = false
    @Published var detectedAgents: [String] = []

    /// Popular developer keys shown as direct 1-field paste rows when not already auto-detected.
    static let inlineServices: [InlineManualServiceSpec] = [
        InlineManualServiceSpec(label: "Anthropic", envVar: "ANTHROPIC_API_KEY", placeholder: "Paste sk-ant-… key", allowedHosts: ["api.anthropic.com"], baseURLVar: "ANTHROPIC_BASE_URL", baseURLPathPrefix: ""),
        InlineManualServiceSpec(label: "OpenAI", envVar: "OPENAI_API_KEY", placeholder: "Paste sk-… key", allowedHosts: ["api.openai.com"], baseURLVar: "OPENAI_BASE_URL", baseURLPathPrefix: "/v1"),
        InlineManualServiceSpec(label: "OpenRouter", envVar: "OPENROUTER_API_KEY", placeholder: "Paste sk-or-… key", allowedHosts: ["openrouter.ai"], baseURLVar: "OPENROUTER_BASE_URL", baseURLPathPrefix: "/api/v1"),
        InlineManualServiceSpec(label: "Gemini", envVar: "GEMINI_API_KEY", placeholder: "Paste AIza… key", allowedHosts: ["generativelanguage.googleapis.com"], baseURLVar: "GOOGLE_GEMINI_BASE_URL", baseURLPathPrefix: ""),
        InlineManualServiceSpec(label: "GitHub", envVar: "GH_TOKEN", placeholder: "Paste ghp_… or github_pat_… token", allowedHosts: ["github.com", "api.github.com"], baseURLVar: "", baseURLPathPrefix: ""),
        InlineManualServiceSpec(label: "npm", envVar: "NPM_TOKEN", placeholder: "Paste npm_… token", allowedHosts: ["registry.npmjs.org"], baseURLVar: "", baseURLPathPrefix: ""),
        InlineManualServiceSpec(label: "Vercel", envVar: "VERCEL_TOKEN", placeholder: "Paste Vercel token", allowedHosts: ["api.vercel.com"], baseURLVar: "", baseURLPathPrefix: ""),
        InlineManualServiceSpec(label: "Stripe", envVar: "STRIPE_API_KEY", placeholder: "Paste rk_test_… or sk_test_… key", allowedHosts: ["api.stripe.com"], baseURLVar: "", baseURLPathPrefix: ""),
    ]

    /// Services not already auto-detected on this Mac so Step 2 never shows duplicates.
    var missingInlineServices: [InlineManualServiceSpec] {
        let detectedVars = Set(discoveredCredentials.map { $0.envVar.uppercased() })
        return Self.inlineServices.filter { !detectedVars.contains($0.envVar.uppercased()) }
    }

    var filledInlineServices: [(spec: InlineManualServiceSpec, value: String)] {
        missingInlineServices.compactMap { spec in
            let raw = (inlinePastedValues[spec.envVar] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return raw.isEmpty ? nil : (spec, raw)
        }
    }

    var canStageCustomKey: Bool {
        let env = customEnvVar.trimmingCharacters(in: .whitespacesAndNewlines)
        let hosts = parsedCustomHosts
        guard !env.isEmpty, !hosts.isEmpty else { return false }
        switch customSource {
        case .keychain:
            return !customSecretValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .onePassword:
            return customOnePasswordRef.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("op://")
        }
    }

    var totalKeysToSave: Int {
        let autoCount = isScanningCredentials ? 0 : selectedCredentialIDs.count
        return autoCount + filledInlineServices.count + customKeys.count + (canStageCustomKey ? 1 : 0)
    }

    private var parsedCustomHosts: [String] {
        customAllowedHosts
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    func bootstrap() {
        if let forcedRaw = ProcessInfo.processInfo.environment["BOOBOX_FORCE_ONBOARDING_STEP"],
           let forcedIdx = Int(forcedRaw),
           let forcedStep = OnboardingStep(rawValue: forcedIdx - 1) {
            step = forcedStep
        }

        cliInstalled = Self.isBooCLIInstalled()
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

    @discardableResult
    func stageCustomKey() -> Bool {
        let env = customEnvVar.trimmingCharacters(in: .whitespacesAndNewlines)
        let hosts = parsedCustomHosts
        guard !env.isEmpty else {
            customError = "Enter an environment variable name (e.g. MY_API_KEY)."
            return false
        }
        guard !hosts.isEmpty else {
            customError = "Enter the allowed domain for this key (e.g. api.example.com)."
            return false
        }
        let val = customSecretValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let opRef = customOnePasswordRef.trimmingCharacters(in: .whitespacesAndNewlines)
        switch customSource {
        case .keychain:
            guard !val.isEmpty else {
                customError = "Paste a key value."
                return false
            }
        case .onePassword:
            guard opRef.hasPrefix("op://") else {
                customError = "1Password reference must start with op://."
                return false
            }
        }

        let item = CustomOnboardingKey(
            envVar: env,
            source: customSource,
            secretValue: val,
            onePasswordRef: opRef,
            allowedHosts: hosts,
            baseURLVar: "",
            baseURLPathPrefix: ""
        )
        customKeys.removeAll { $0.envVar.caseInsensitiveCompare(env) == .orderedSame }
        customKeys.append(item)
        customEnvVar = ""
        customSecretValue = ""
        customOnePasswordRef = ""
        customAllowedHosts = ""
        customError = nil
        return true
    }

    func commitAllKeys() {
        if canStageCustomKey {
            _ = stageCustomKey()
        }

        // 1. Auto-detected checked keys
        let chosenAuto = discoveredCredentials.filter { selectedCredentialIDs.contains($0.id) }
        if !chosenAuto.isEmpty {
            _ = HostCredentialImporter.shared.importCredentials(chosenAuto)
        }

        // 2. Direct inline-pasted keys (convert to DiscoveredHostCredential so they share one clean import path)
        let inlineItems: [DiscoveredHostCredential] = filledInlineServices.map { spec, value in
            DiscoveredHostCredential(
                label: spec.label,
                envVar: spec.envVar,
                sourceDescription: "Manual entry",
                allowedHosts: spec.allowedHosts,
                baseURLVar: spec.baseURLVar,
                baseURLPathPrefix: spec.baseURLPathPrefix,
                maskedPreview: HostCredentialImporter.maskSecret(value),
                alreadyInVault: false,
                usesGoCLIOnMac: spec.allowedHosts.allSatisfy { SecretsNetworkConfig.macOSGoCLIHosts.contains($0) },
                rawValue: value
            )
        }
        if !inlineItems.isEmpty {
            _ = HostCredentialImporter.shared.importCredentials(inlineItems)
            inlinePastedValues.removeAll()
        }

        // 3. Custom / 1Password keys
        var touchedCustom = false
        for item in customKeys {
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
                try? SecretsVaultManager.shared.saveKeychainSecret(item.secretValue, for: entryID)
            }
            touchedCustom = true
        }
        if touchedCustom {
            BooBoxConfigManager.shared.config.secretsNetwork.hasCompletedCredentialOnboarding = true
            BooBoxConfigManager.shared.config.secretsNetwork.proxyEnabled = true
            SecretsVaultManager.shared.syncPolicyToProxy()
            customKeys.removeAll()
        }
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
            if fm.fileExists(atPath: dstPath) { try fm.removeItem(atPath: dstPath) }
            try fm.copyItem(atPath: src, toPath: dstPath)
            chmod(dstPath, 0o755)
            cliInstalled = true
            cliStatusMessage = "Installed to ~/.local/bin/boo"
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
                    self.caStatusMessage = "Trusted — gh, fly, stripe, and other Mac CLIs are now protected."
                    BooBoxConfigManager.shared.onSyncLiveEnv?()
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.caBusy = false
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
                    self.caStatusMessage = "Removed from Login Keychain."
                    BooBoxConfigManager.shared.onSyncLiveEnv?()
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.caBusy = false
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

/// Clean, plain-English 4-step Setup Assistant for first launch and re-configuration.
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
            topBar
            Divider().opacity(0.6)

            ScrollView {
                Group {
                    switch state.step {
                    case .welcome: welcomeStep
                    case .keys: keysStep
                    case .protection: protectionStep
                    case .ready: readyStep
                    }
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 22)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().opacity(0.6)
            footerBar
        }
        .frame(width: 640, height: 520)
        .onAppear { state.bootstrap() }
    }

    // MARK: - Top Navigation Bar

    private var topBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(mintAccent)
                Text("boo_box")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
            }

            Spacer()

            HStack(spacing: 4) {
                ForEach(OnboardingStep.allCases) { step in
                    let isCurrent = state.step == step
                    let isDone = step.rawValue < state.step.rawValue
                    Button {
                        state.step = step
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: isDone ? "checkmark.circle.fill" : "\(step.rawValue + 1).circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(isCurrent || isDone ? mintAccent : Color.secondary.opacity(0.55))
                            Text(step.title)
                                .font(.system(size: 11.5, weight: isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? .primary : .secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(isCurrent ? mintAccent.opacity(0.14) : Color.clear))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.02))
    }

    // MARK: - Step 1: Welcome

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Run AI agents without risking your Mac")
                    .font(.system(size: 20, weight: .bold))
                Text("Every tab opens in its own isolated sandbox. Your real files and API keys stay safe on your Mac.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 3 simple mode cards
            HStack(alignment: .top, spacing: 12) {
                modeCard(
                    title: "Mac Sandbox",
                    shortcut: "⌘T",
                    color: mintAccent,
                    symbol: "lock.shield.fill",
                    summary: "Isolated copy of your folder. Agents can edit or delete freely without touching your real repo."
                )
                modeCard(
                    title: "Linux VM",
                    shortcut: "⇧⌘N",
                    color: vmBlue,
                    symbol: "cpu",
                    summary: "A disposable Linux machine for untrusted code, Dockerfiles, or isolated dev servers."
                )
                modeCard(
                    title: "Host Shell",
                    shortcut: "⌥⌘T",
                    color: hostRed,
                    symbol: "exclamationmark.triangle.fill",
                    summary: "Normal unsandboxed Mac terminal with a red banner for brew and host admin."
                )
            }

            // Simple internet access picker
            VStack(alignment: .leading, spacing: 8) {
                Text("Default internet access for sandboxes")
                    .font(.system(size: 12.5, weight: .semibold))
                Picker("", selection: $configManager.config.secretsNetwork.egressMode) {
                    Text("All websites").tag(EgressNetworkMode.full)
                    Text("Dev sites only").tag(EgressNetworkMode.allowlist)
                    Text("Offline").tag(EgressNetworkMode.offline)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(simpleEgressDescription(for: configManager.config.secretsNetwork.egressMode))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
            )

            // Quiet CLI tip / install button
            HStack(spacing: 8) {
                Image(systemName: state.cliInstalled ? "checkmark.circle.fill" : "terminal")
                    .font(.system(size: 13))
                    .foregroundStyle(state.cliInstalled ? mintAccent : .secondary)
                Text(state.cliInstalled
                     ? "Tip: run \"boo .\" from any terminal to open a folder in a sandbox."
                     : (state.cliStatusMessage ?? "Install the \"boo\" command to launch sandboxes from any terminal."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                if !state.cliInstalled {
                    Button("Install CLI") { state.installBooCLI() }
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func simpleEgressDescription(for mode: EgressNetworkMode) -> String {
        switch mode {
        case .full: "Sandboxes can reach any website, while your real API keys stay protected on your Mac."
        case .allowlist: "Only AI APIs, GitHub, and package registries (npm, PyPI, crates, Go) are allowed."
        case .offline: "No internet access at all. Everything stays completely local."
        }
    }

    private func modeCard(title: String, shortcut: String, color: Color, symbol: String, summary: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(color)
                Spacer()
                Text(shortcut)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(color.opacity(0.14)))
            }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            Text(summary)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 126, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(color.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(color.opacity(0.18), lineWidth: 1)
                )
        )
    }

    // MARK: - Step 2: Keys (Auto-Detected + Direct Inline Paste)

    private var keysStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Bring your API keys & logins")
                    .font(.system(size: 20, weight: .bold))
                Text("Add keys once so every sandbox starts logged in automatically. Sandboxes only see temporary fake tokens — never your real keys.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // A. Found automatically on this Mac
            if state.isScanningCredentials {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Checking your Mac for existing API keys and CLI logins…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
            } else if !state.discoveredCredentials.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Found on your Mac")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(mintAccent)
                        Spacer()
                        Button("Rescan") { state.rescanCredentials() }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    VStack(spacing: 1) {
                        ForEach(state.discoveredCredentials) { item in
                            let checked = state.selectedCredentialIDs.contains(item.id)
                            HStack(spacing: 10) {
                                Toggle("", isOn: Binding(
                                    get: { checked },
                                    set: { isOn in
                                        if isOn { state.selectedCredentialIDs.insert(item.id) } else { state.selectedCredentialIDs.remove(item.id) }
                                    }
                                ))
                                .toggleStyle(.checkbox)
                                .labelsHidden()

                                Text(item.label)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .frame(width: 96, alignment: .leading)

                                Text(item.maskedPreview)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)

                                Spacer()

                                Text(shortSourceLabel(item.sourceDescription))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.primary.opacity(0.05)))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(checked ? 0.05 : 0.02))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }

            // B. Direct inline paste for keys that weren't auto-detected
            VStack(alignment: .leading, spacing: 8) {
                Text("Add other keys (optional)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)

                VStack(spacing: 6) {
                    ForEach(state.missingInlineServices.prefix(5)) { spec in
                        let val = state.inlinePastedValues[spec.envVar] ?? ""
                        let hasValue = !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        HStack(spacing: 10) {
                            Image(systemName: hasValue ? "checkmark.circle.fill" : "plus.circle")
                                .font(.system(size: 12.5))
                                .foregroundStyle(hasValue ? mintAccent : Color.secondary.opacity(0.45))

                            Text(spec.label)
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 88, alignment: .leading)

                            SecureField(spec.placeholder, text: Binding(
                                get: { state.inlinePastedValues[spec.envVar] ?? "" },
                                set: { state.inlinePastedValues[spec.envVar] = $0 }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                        }
                    }
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.03))
                )
            }

            // C. Staged custom keys (if added)
            if !state.customKeys.isEmpty {
                VStack(spacing: 6) {
                    ForEach(state.customKeys) { item in
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(mintAccent)
                            Text(item.envVar)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            Text(item.previewText)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Button(role: .destructive) {
                                state.customKeys.removeAll { $0.id == item.id }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10))
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(mintAccent.opacity(0.08)))
                    }
                }
            }

            // D. Collapsible Custom Key / 1Password disclosure (keeps default UI uncluttered)
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    state.showCustomKeyForm.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: state.showCustomKeyForm ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Add custom env var or 1Password (op://)")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                if state.showCustomKeyForm {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            TextField("ENV_VAR (e.g. MY_API_KEY)", text: $state.customEnvVar)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))
                            Picker("", selection: $state.customSource) {
                                ForEach(VaultSecretSource.allCases) { src in
                                    Text(src.label).tag(src)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 140)
                        }
                        if state.customSource == .keychain {
                            SecureField("Secret value", text: $state.customSecretValue)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))
                        } else {
                            TextField("op://Vault/Item/credential", text: $state.customOnePasswordRef)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))
                        }
                        HStack(spacing: 8) {
                            TextField("Allowed domain (e.g. api.example.com)", text: $state.customAllowedHosts)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))
                            Button("Add") { _ = state.stageCustomKey() }
                                .controlSize(.small)
                                .disabled(!state.canStageCustomKey)
                        }
                        if let err = state.customError {
                            Text(err)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.03)))
                }
            }
        }
    }

    private func shortSourceLabel(_ raw: String) -> String {
        if raw.contains("gh CLI") { return "gh CLI" }
        if raw.contains("Login shell") { return "Shell env" }
        if raw.contains("npmrc") { return "~/.npmrc" }
        if raw.contains("Vercel") { return "Vercel CLI" }
        if raw.contains("fly") { return "Fly CLI" }
        if raw.contains("stripe") { return "Stripe CLI" }
        if raw.contains("Wrangler") { return "Wrangler" }
        return raw
    }

    // MARK: - Step 3: Protection (Visual Flow + Optional Mac CLI Trust)

    private var protectionStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("How your keys stay protected")
                    .font(.system(size: 20, weight: .bold))
                Text("Your real keys stay on your Mac. Sandboxes only receive fake tokens that boo_box swaps automatically when requests go to the right API.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 1-second visual diagram
            HStack(spacing: 8) {
                flowBox(
                    icon: "terminal",
                    color: .secondary,
                    title: "Sandbox Tab",
                    subtitle: "Only sees fake\nbbx_ph_… tokens"
                )
                Image(systemName: "arrow.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
                flowBox(
                    icon: "lock.shield.fill",
                    color: mintAccent,
                    title: "boo_box Proxy",
                    subtitle: "Swaps real key or\nblocks leaks (403)"
                )
                Image(systemName: "arrow.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
                flowBox(
                    icon: "cloud.fill",
                    color: vmBlue,
                    title: "API / GitHub",
                    subtitle: "Works normally;\nno re-login"
                )
            }

            // Clean compatibility & optional Login Keychain trust card
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(mintAccent)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Works automatically right now")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("Covers git, npm, curl, Node, Bun (omp & opencode), Python, AI SDKs, and everything inside Linux VMs.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Divider()

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: state.keychainCATrusted ? "checkmark.seal.fill" : "plus.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(state.keychainCATrusted ? mintAccent : vmBlue)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(state.keychainCATrusted
                             ? "Mac Go CLIs are also protected"
                             : "Optional: Also protect gh, fly, stripe & supabase on Mac")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("These tools check your Mac's Login Keychain instead of environment variables. Trust boo_box's local certificate once (Touch ID, no sudo) to protect them too — removable in 1 click.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        if let msg = state.caStatusMessage {
                            Text(msg)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(state.caStatusIsError ? .red : mintAccent)
                        }

                        HStack(spacing: 8) {
                            if state.keychainCATrusted {
                                Button("Remove Certificate") { state.removeLocalCA() }
                                    .controlSize(.small)
                                    .disabled(state.caBusy)
                            } else {
                                Button(state.caBusy ? "Waiting for Touch ID…" : "Trust Local Certificate…") {
                                    state.trustLocalCA()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(state.caBusy || !configManager.config.secretsNetwork.selectiveMITMEnabled)
                            }
                        }
                        .padding(.top, 2)
                    }
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
            )

            // Collapsed technical details
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    state.showTechnicalProxyDetails.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: state.showTechnicalProxyDetails ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Technical details")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                if state.showTechnicalProxyDetails {
                    VStack(alignment: .leading, spacing: 8) {
                        SettingsToggleRow(
                            title: "Selective HTTPS inspection for saved key domains",
                            subtitle: "Only domains tied to a saved key are inspected; all other HTTPS traffic passes through untouched. Private CA key stays in ~/boo_box/vault/ (blocked from sandboxes).",
                            isOn: $configManager.config.secretsNetwork.selectiveMITMEnabled
                        )
                        if let fp = state.caFingerprint, !fp.isEmpty {
                            Text("Local CA SHA-256: \(fp.prefix(16))…\(fp.suffix(8))")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.03)))
                }
            }
        }
    }

    private func flowBox(icon: String, color: Color, title: String, subtitle: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(color)
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
            Text(subtitle)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(color.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(color.opacity(0.18), lineWidth: 1)
                )
        )
    }

    // MARK: - Step 4: Done

    private var readyStep: some View {
        let activeVaultCount = configManager.config.secretsNetwork.secrets.filter { $0.enabled }.count
        return VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(mintAccent)
                    Text("You're all set")
                        .font(.system(size: 20, weight: .bold))
                }
                Text("Open any folder or press ⌘T to start a fresh sandboxed terminal.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }

            // 3 compact status pills
            HStack(spacing: 10) {
                statusTile(
                    icon: "key.fill",
                    color: activeVaultCount > 0 ? mintAccent : .secondary,
                    value: activeVaultCount > 0 ? "\(activeVaultCount) key\(activeVaultCount == 1 ? "" : "s")" : "No keys yet",
                    label: activeVaultCount > 0 ? "Protected on Mac" : "Add anytime in Settings"
                )
                statusTile(
                    icon: "network",
                    color: mintAccent,
                    value: shortEgressLabel(configManager.config.secretsNetwork.egressMode),
                    label: "Internet policy"
                )
                statusTile(
                    icon: "lock.shield.fill",
                    color: state.keychainCATrusted ? mintAccent : vmBlue,
                    value: state.keychainCATrusted ? "All CLIs" : "Standard + VMs",
                    label: "HTTPS protection"
                )
            }

            // Optional MCP OAuth link
            HStack(spacing: 10) {
                Image(systemName: "link.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(mintAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.detectedAgents.isEmpty
                         ? "Connect MCP tools (Notion, Linear, Vercel…)"
                         : "Detected agents: \(state.detectedAgents.joined(separator: ", "))")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("Sign in once to MCP servers in Settings → Connections and sync across your agents.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Connections…") {
                    completeSetup()
                    SettingsNavState.shared.selectedTab = .connections
                    store.openSettings()
                }
                .controlSize(.small)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))

            // 4 core shortcuts
            HStack(spacing: 10) {
                shortcutPill("⌘T", "New Sandbox")
                shortcutPill("⇧⌘O", "Open Folder")
                shortcutPill("⇧⌘N", "Linux VM")
                shortcutPill("⌘P", "Commands")
            }
        }
    }

    private func shortEgressLabel(_ mode: EgressNetworkMode) -> String {
        switch mode {
        case .full: "All websites"
        case .allowlist: "Dev sites only"
        case .offline: "Offline"
        }
    }

    private func statusTile(icon: String, color: Color, value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(color)
            Text(value)
                .font(.system(size: 13.5, weight: .semibold))
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
    }

    private func shortcutPill(_ key: String, _ label: String) -> some View {
        VStack(spacing: 4) {
            Text(key)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.08)))
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.025)))
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 10) {
            if state.step != .ready {
                Button("Skip") {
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
                Button("Continue") {
                    state.step = .keys
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)

            case .keys:
                let count = state.totalKeysToSave
                if count > 0 {
                    Button("Save \(count) Key\(count == 1 ? "" : "s") & Continue") {
                        state.commitAllKeys()
                        state.step = .protection
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Continue") {
                        state.step = .protection
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }

            case .protection:
                Button("Continue") {
                    state.step = .ready
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)

            case .ready:
                Button("Open Folder…") {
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
        .padding(.horizontal, 20)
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
