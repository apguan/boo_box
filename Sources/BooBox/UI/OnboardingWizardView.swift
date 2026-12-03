import AppKit
import SwiftUI

enum OnboardingStep: Int, CaseIterable, Identifiable {
    case welcome = 0
    case keys = 1
    case ready = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .welcome: "Welcome"
        case .keys: "Keys"
        case .ready: "Ready"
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
    @Published var inlinePastedValues: [String: String] = [:]
    @Published var customKeys: [CustomOnboardingKey] = []
    @Published var showCustomKeyForm = false
    @Published var customEnvVar = ""
    @Published var customSource: VaultSecretSource = .keychain
    @Published var customSecretValue = ""
    @Published var customOnePasswordRef = ""
    @Published var customAllowedHosts = ""
    @Published var customError: String?

    @Published var showNetworkPicker = false
    @Published var showHowKeysWork = false
    @Published var cliInstalled = false
    @Published var cliStatusMessage: String?
    @Published var keychainCATrusted = false
    @Published var caBusy = false
    @Published var caStatusMessage: String?
    @Published var caStatusIsError = false
    @Published var detectedAgents: [String] = []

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

    var detectedGoCLILabels: [String] {
        var labels: [String] = []
        for item in discoveredCredentials where selectedCredentialIDs.contains(item.id) && item.usesGoCLIOnMac {
            if !labels.contains(item.label) { labels.append(item.label) }
        }
        for (spec, _) in filledInlineServices where spec.allowedHosts.allSatisfy({ SecretsNetworkConfig.macOSGoCLIHosts.contains($0) }) {
            if !labels.contains(spec.label) { labels.append(spec.label) }
        }
        return labels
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
            _ = SecretsVaultManager.shared.currentProxyPort ?? SecretsVaultManager.shared.startIfNeeded()
            let kcTrusted = SecretsVaultManager.shared.isLocalCATrustedInKeychain(forceRefresh: true)
            let found = HostCredentialImporter.shared.scanHostCredentials()
            let agents = ConnectionsManager.shared.detectInstalledAgents().map(\.displayName)

            DispatchQueue.main.async {
                guard let self else { return }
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

        let chosenAuto = discoveredCredentials.filter { selectedCredentialIDs.contains($0.id) }
        if !chosenAuto.isEmpty {
            _ = HostCredentialImporter.shared.importCredentials(chosenAuto)
        }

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
                    self.caStatusMessage = "Trusted — gh, fly, stripe, and other Mac CLIs are protected."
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
        .frame(width: 620, height: 580)
        .onAppear { state.bootstrap() }
    }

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
                        .padding(.horizontal, 9)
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

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Run AI agents without risking your Mac")
                    .font(.system(size: 20, weight: .bold))
                Text("Download packages and call APIs freely inside each tab — while your real repos, files, and API keys stay safely isolated.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(alignment: .top, spacing: 11) {
                modeCard(
                    title: "Mac Sandbox",
                    shortcut: "⌘T",
                    color: mintAccent,
                    symbol: "lock.shield.fill",
                    summary: "Isolated copy of your project. Agents can install, edit, or delete without touching your real repo."
                )
                modeCard(
                    title: "Linux VM",
                    shortcut: "⇧⌘N",
                    color: vmBlue,
                    symbol: "cpu",
                    summary: "A separate disposable Linux machine for untrusted repos, Dockerfiles, or isolated servers."
                )
                modeCard(
                    title: "Host Shell",
                    shortcut: "⌥⌘T",
                    color: hostRed,
                    symbol: "exclamationmark.triangle.fill",
                    summary: "Normal unsandboxed Mac terminal with a red bar for brew and system tasks."
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 9) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(mintAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ready for day-to-day dev out of the box")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("npm, pip, cargo, git, and AI tools work normally; Desktop, Documents, ~/.ssh, and real repos are blocked.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                Button {
                    state.showNetworkPicker.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: state.showNetworkPicker ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("Internet access: \(shortEgressLabel(configManager.config.secretsNetwork.egressMode))")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)

                if state.showNetworkPicker {
                    Picker("", selection: $configManager.config.secretsNetwork.egressMode) {
                        Text("Standard (All sites)").tag(EgressNetworkMode.full)
                        Text("Dev sites only").tag(EgressNetworkMode.allowlist)
                        Text("Offline").tag(EgressNetworkMode.offline)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
            .padding(13)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
            )

            HStack(spacing: 8) {
                Image(systemName: state.cliInstalled ? "checkmark.circle.fill" : "terminal")
                    .font(.system(size: 13))
                    .foregroundStyle(state.cliInstalled ? mintAccent : .secondary)
                Text(state.cliInstalled
                     ? "Tip: run \"boo .\" in any terminal to open a project in a sandbox."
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
        .frame(maxWidth: .infinity, minHeight: 124, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(color.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(color.opacity(0.18), lineWidth: 1)
                )
        )
    }

    private var keysStep: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Bring your API keys & logins")
                    .font(.system(size: 20, weight: .bold))
                Text("Add keys once so every sandbox starts logged in automatically. Sandboxes only see temporary fake tokens — never your real keys.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if state.isScanningCredentials {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Checking your Mac for existing keys and CLI logins…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
            } else if !state.discoveredCredentials.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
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
                                    .frame(width: 94, alignment: .leading)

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
                            .padding(.vertical, 8)
                            .background(Color.primary.opacity(checked ? 0.05 : 0.02))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }

            if !state.keychainCATrusted && !state.detectedGoCLILabels.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 13))
                        .foregroundStyle(vmBlue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Protect Mac Go CLIs (\(state.detectedGoCLILabels.joined(separator: ", ")))")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("macOS Go binaries ignore env certs. Trust boo_box's local cert once (Touch ID) so they use fake tokens too.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Button(state.caBusy ? "Waiting…" : "Trust Cert…") { state.trustLocalCA() }
                        .controlSize(.small)
                        .disabled(state.caBusy)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(vmBlue.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(vmBlue.opacity(0.24), lineWidth: 1)
                        )
                )
            }

            if let msg = state.caStatusMessage, !state.showHowKeysWork {
                Text(msg)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(state.caStatusIsError ? .red : mintAccent)
            }

            VStack(alignment: .leading, spacing: 7) {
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
                                .frame(width: 86, alignment: .leading)

                            SecureField(spec.placeholder, text: Binding(
                                get: { state.inlinePastedValues[spec.envVar] ?? "" },
                                set: { state.inlinePastedValues[spec.envVar] = $0 }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                        }
                    }
                }
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.03)))
            }

            if !state.customKeys.isEmpty {
                VStack(spacing: 5) {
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
                                Image(systemName: "xmark").font(.system(size: 10))
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(mintAccent.opacity(0.08)))
                    }
                }
            }

            HStack(spacing: 16) {
                Button {
                    state.showCustomKeyForm.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: state.showCustomKeyForm ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("Custom key or 1Password")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Button {
                    state.showHowKeysWork.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: state.showHowKeysWork ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("How keys stay safe & Mac Go CLIs")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Spacer()
            }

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
                        Text(err).font(.system(size: 10.5)).foregroundStyle(.red)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.03)))
            }

            if state.showHowKeysWork {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        miniFlowBox("Sandbox Tab", "Fake token only", .secondary)
                        Image(systemName: "arrow.right").font(.system(size: 10)).foregroundStyle(.tertiary)
                        miniFlowBox("boo_box Proxy", "Swaps real key / blocks leaks", mintAccent)
                        Image(systemName: "arrow.right").font(.system(size: 10)).foregroundStyle(.tertiary)
                        miniFlowBox("API / GitHub", "Works normally", vmBlue)
                    }
                    HStack(spacing: 8) {
                        Text(state.keychainCATrusted
                             ? "Local certificate trusted — gh, fly, stripe & all Mac CLIs are covered."
                             : "Works automatically for git, npm, Node, Bun, Python, curl & Linux VMs. Optional: trust local cert (Touch ID) for gh/fly/stripe on Mac.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        if !state.keychainCATrusted {
                            Button(state.caBusy ? "Waiting…" : "Trust Cert…") { state.trustLocalCA() }
                                .controlSize(.mini)
                                .disabled(state.caBusy)
                        }
                    }
                    if let msg = state.caStatusMessage {
                        Text(msg)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(state.caStatusIsError ? .red : mintAccent)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.03)))
            }
        }
    }

    private func miniFlowBox(_ title: String, _ sub: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(color == .secondary ? .primary : color)
            Text(sub).font(.system(size: 9.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(color.opacity(0.07)))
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
                Text("Open any folder or press ⌘T to launch a fresh sandboxed terminal.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }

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
                    label: "Internet access"
                )
                statusTile(
                    icon: "lock.shield.fill",
                    color: mintAccent,
                    value: "Isolated",
                    label: "Real repos protected"
                )
            }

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
        case .full: "Standard"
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
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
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
                        state.step = .ready
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Continue") {
                        state.step = .ready
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }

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
