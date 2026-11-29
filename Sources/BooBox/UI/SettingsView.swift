import AppKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General"
    case connections = "Connections"
    case secretsNetwork = "Secrets & Network"
    case privateVM = "Private VM"
    case globalEnv = "Global Env"
    case access = "Sandbox Access"
    case setup = "Ephemeral Setup"
    case cache = "Package Cache"
    case themes = "Themes"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .connections: "link.circle.fill"
        case .secretsNetwork: "key.fill"
        case .privateVM: "cpu"
        case .globalEnv: "cube.box"
        case .access: "lock.shield"
        case .setup: "shippingbox"
        case .cache: "internaldrive"
        case .themes: "paintpalette"
        }
    }
}

@MainActor
final class SettingsNavState: ObservableObject {
    static let shared = SettingsNavState()
    @Published var selectedTab: SettingsTab = .general
    var onOpenSetupAssistant: (() -> Void)?
}

struct SettingsView: View {
    @ObservedObject var configManager: BooBoxConfigManager
    @ObservedObject private var nav = SettingsNavState.shared
    var body: some View {
        HStack(spacing: 0) {
            // Left navigation rail
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 0.25, green: 0.84, blue: 0.72))
                    VStack(alignment: .leading, spacing: 0.5) {
                        Text("boo_box")
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        Text("Settings")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 14)
                .padding(.bottom, 12)

                ForEach(SettingsTab.allCases) { tab in
                    Button {
                        nav.selectedTab = tab
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: tab.symbol)
                                .font(.system(size: 12, weight: .medium))
                                .frame(width: 16)
                            Text(tab.rawValue)
                                .font(.system(size: 12.5, weight: nav.selectedTab == tab ? .semibold : .regular))
                                .lineLimit(1)
                            Spacer()
                        }
                        .foregroundStyle(nav.selectedTab == tab ? Color.primary : Color.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(nav.selectedTab == tab ? Color.primary.opacity(0.11) : Color.clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                VStack(alignment: .leading, spacing: 6) {
                    Divider()
                    Button {
                        configManager.openConfigInEditor()
                    } label: {
                        Label("Open config.json", systemImage: "doc.text")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)

                    Button {
                        configManager.reloadFromDisk()
                    } label: {
                        Label("Reload from Disk", systemImage: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
            .padding(.horizontal, 8)
            .frame(width: 196)
            .background(Color.primary.opacity(0.035))

            Divider()

            Group {
                switch nav.selectedTab {
                case .general:
                    GeneralSettingsTab(configManager: configManager)
                case .connections:
                    ConnectionsSettingsTab(configManager: configManager)
                case .secretsNetwork:
                    SecretsNetworkSettingsTab(configManager: configManager)
                case .privateVM:
                    PrivateVMSettingsTab(configManager: configManager)
                case .globalEnv:
                    GlobalEnvSettingsTab(configManager: configManager)
                case .access:
                    SandboxAccessSettingsTab(configManager: configManager)
                case .setup:
                    EphemeralSetupSettingsTab(configManager: configManager)
                case .cache:
                    PackageCacheSettingsTab(configManager: configManager)
                case .themes:
                    ThemesSettingsTab(configManager: configManager)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 760, height: 560)
    }
}

// MARK: - General Tab

private struct GeneralSettingsTab: View {
    @ObservedObject var configManager: BooBoxConfigManager
    @ObservedObject private var updateManager = UpdateManager.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SettingsHeader(
                    title: "General",
                    subtitle: "Semantic session naming, auto-updates, safety prompts, and config management."
                )

                SettingsCard(title: "Sessions") {
                    SettingsToggleRow(
                        title: "Semantic auto-naming for sessions",
                        subtitle: "Automatically names sessions from repo, Git branch, sub-package, or agent title (e.g. my-app · feat/auth) until you manually rename.",
                        isOn: $configManager.config.general.autoNameSessions
                    )
                    Divider()

                    SettingsToggleRow(
                        title: "Persistent detached sessions (booboxd)",
                        subtitle: "Runs macOS Sandbox shells & coding agents inside a detached PTY daemon so live processes survive app quits, crashes, and auto-updates with scrollback replay.",
                        isOn: $configManager.config.general.persistentSessionsEnabled
                    )

                    Divider()

                    SettingsToggleRow(
                        title: "Reopen active sessions on launch",
                        subtitle: "Automatically restores your open tabs (reattaching straight to live booboxd sessions) and remembers window size/position across restarts.",
                        isOn: $configManager.config.general.restoreSessionsOnLaunch
                    )

                    Divider()

                    SettingsToggleRow(
                        title: "macOS notifications for background tabs",
                        subtitle: "Shows clickable notifications and a Dock badge when unfocused tabs finish long commands (≥5s), ring bells, emit agent alerts, or block secret leaks.",
                        isOn: $configManager.config.general.desktopNotificationsEnabled
                    )

                    Divider()

                    SettingsToggleRow(
                        title: "Confirm before permanently deleting sessions",
                        subtitle: "Shows a warning alert explaining that the entire session folder will be deleted. Re-enable this here if you previously checked \"Don't ask again\".",
                        isOn: $configManager.config.general.confirmBeforeDeletingSession
                    )

                    Divider()

                    SettingsToggleRow(
                        title: "Confirm before opening websites from sandboxes",
                        subtitle: "Shows a dismissible prompt when clicking http(s) links inside sandboxed tabs (non-web URL schemes always ask). Re-enable here if you checked \"Don't ask again\".",
                        isOn: $configManager.config.general.confirmOpeningWebLinks
                    )
                }
                SettingsCard(title: "Updates (\(updateManager.repoSlug))") {
                    VStack(alignment: .leading, spacing: 10) {
                        SettingsToggleRow(
                            title: "Automatically check for updates",
                            subtitle: "Checks github.com/\(updateManager.repoSlug) on launch and every 6 hours. Turn off to disable all automatic update checks.",
                            isOn: $configManager.config.general.autoUpdateEnabled
                        )

                        Divider()

                        SettingsToggleRow(
                            title: "Auto-download verified release updates",
                            subtitle: "When a signed GitHub Release .zip is published, download and stage it automatically. Local main-branch updates always ask first.",
                            isOn: $configManager.config.general.autoDownloadUpdates
                        )
                        .disabled(!configManager.config.general.autoUpdateEnabled)
                        .opacity(configManager.config.general.autoUpdateEnabled ? 1 : 0.5)

                        Divider()

                        HStack(spacing: 8) {
                            let commitBadge = updateManager.currentCommit.isEmpty
                                ? "v\(updateManager.currentVersion)"
                                : "v\(updateManager.currentVersion) · \(updateManager.currentCommit)"
                            Text(commitBadge)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.primary.opacity(0.06))
                                )

                            updateStatusBadge

                            Spacer()

                            Button("GitHub") {
                                NSWorkspace.shared.open(updateManager.repoURL)
                            }
                            .controlSize(.small)

                            if case .available(let update) = updateManager.state {
                                Button(update.installButtonTitle) {
                                    updateManager.installAvailableUpdate()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }

                            Button("Check Now") {
                                updateManager.checkForUpdates(userInitiated: true)
                            }
                            .controlSize(.small)
                            .disabled(isUpdateBusy)
                        }

                        if case .downloading(let progress, let version) = updateManager.state {
                            ProgressView(value: progress) {
                                Text("Downloading \(version) (\(Int(progress * 100))%)…")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .controlSize(.small)
                        } else if case .installing(let msg) = updateManager.state {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text(msg)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        } else if case .error(let msg) = updateManager.state {
                            Text(msg)
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                                .textSelection(.enabled)
                        }
                    }
                }

                SettingsCard(title: "Project Workspaces (boo <dir>)") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Workspace isolation engine")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text("Instant CoW Overlay mounts any size folder (even multi-million-file monorepos or entire partitions) in ~20 ms via read-only host lower layer + isolated upper layer. APFS Full Clone creates a frozen point-in-time copy.")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 12)
                            Picker("", selection: $configManager.config.general.workspaceMode) {
                                ForEach(WorkspaceIsolationMode.allCases) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 245)
                        }
                    }

                    Divider()

                    SettingsToggleRow(
                        title: "Exclude .env* files from host folder",
                        subtitle: "Off by default so local dev servers work immediately. Turn on (or run `boo --no-env .`) to hide host `.env` / `.env.local` while keeping `.env.example` (you can still create sandbox-local `.env` files).",
                        isOn: $configManager.config.general.excludeEnvFilesWhenCloning
                    )

                    if configManager.config.general.workspaceMode == .apfsClone {
                        Divider()

                        SettingsToggleRow(
                            title: "Slim APFS clone (skip node_modules & build caches)",
                            subtitle: "Only applies in APFS Full Clone mode. Skips heavy ignored dirs for faster cold clones.",
                            isOn: $configManager.config.general.skipHeavyDirsWhenCloning
                        )
                    }
                }

                SettingsCard(title: "Configuration File") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Text("~/boo_box/config.json")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.primary.opacity(0.06))
                                )
                            Spacer()
                            Button("Reveal") {
                                configManager.revealConfigInFinder()
                            }
                            .controlSize(.small)
                            Button("Edit in Text Editor") {
                                configManager.openConfigInEditor()
                            }
                            .controlSize(.small)
                        }

                        Text("All settings are stored as pretty-printed JSON so you can version, back up, or hand-edit them directly.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        HStack {
                            Button("Reload from Disk") {
                                configManager.reloadFromDisk()
                            }
                            .controlSize(.small)

                            Button("Run Setup Assistant…") {
                                SettingsNavState.shared.onOpenSetupAssistant?()
                            }
                            .controlSize(.small)
                            Spacer()

                            Button("Reset All Settings to Defaults", role: .destructive) {
                                configManager.resetToDefaults()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
            .padding(22)
        }
    }

    private var isUpdateBusy: Bool {
        switch updateManager.state {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    @ViewBuilder
    private var updateStatusBadge: some View {
        switch updateManager.state {
        case .idle:
            Text(configManager.config.general.autoUpdateEnabled ? "Auto-update on" : "Auto-update off")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case .checking:
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("Checking…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        case .upToDate(let date):
            Text("Up to date · \(date.formatted(date: .omitted, time: .shortened))")
                .font(.system(size: 11))
                .foregroundStyle(.green)
        case .available(let update):
            Text("Update available: \(update.version)")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.accentColor)
        case .downloading(_, let version):
            Text("Downloading \(version)…")
                .font(.system(size: 11))
                .foregroundStyle(Color.accentColor)
        case .installing:
            Text("Installing…")
                .font(.system(size: 11))
                .foregroundStyle(Color.accentColor)
        case .error:
            Text("Check failed")
                .font(.system(size: 11))
                .foregroundStyle(.red)
        }
    }
}

// MARK: - Secrets & Network Tab (Host Vault + boobox-proxy Sidecar)

@MainActor
private final class SecretsNetworkViewState: ObservableObject {
    @Published var newEnvVar = ""
    @Published var newSource: VaultSecretSource = .keychain
    @Published var newSecretValue = ""
    @Published var newOnePasswordRef = ""
    @Published var newAllowedHosts = ""
    @Published var newBaseURLVar = ""
    @Published var newBaseURLPrefix = ""
    @Published var newDomainText = ""
    @Published var statusMessage: String?
    @Published var statusIsError = false
    @Published var proxyPort: UInt16?
    @Published var auditEvents: [ProxyAuditEventItem] = []
    @Published var keychainCATrusted = false
    @Published var caFingerprint: String?
    @Published var caBusy = false
    @Published var showImportSheet = false
    @Published var showAdvancedProxy = false
}
private struct SecretsNetworkSettingsTab: View {
    @ObservedObject var configManager: BooBoxConfigManager
    @StateObject private var state = SecretsNetworkViewState()
    private let mintAccent = Color(red: 0.25, green: 0.84, blue: 0.72)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SettingsHeader(
                    title: "Secrets & Network",
                    subtitle: "Keep your real API keys on your Mac while sandboxes only see temporary fake tokens."
                )

                // 1. Internet Access
                SettingsCard(title: "Internet Access") {
                    VStack(alignment: .leading, spacing: 11) {
                        Picker("", selection: $configManager.config.secretsNetwork.egressMode) {
                            Text("Standard (Recommended)").tag(EgressNetworkMode.full)
                            Text("Dev Allowlist").tag(EgressNetworkMode.allowlist)
                            Text("Offline").tag(EgressNetworkMode.offline)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        Text(simpleEgressSummary(for: configManager.config.secretsNetwork.egressMode))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        if configManager.config.secretsNetwork.egressMode == .allowlist {
                            Divider()
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Extra allowed domains (added to built-in AI APIs, GitHub, npm, PyPI, crates, Go)")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)

                                HStack(spacing: 6) {
                                    TextField("api.stripe.com or *.vercel.com", text: $state.newDomainText)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .onSubmit { addCustomDomain() }
                                    Button("Add Domain") { addCustomDomain() }
                                        .controlSize(.small)
                                        .disabled(state.newDomainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }

                                if !configManager.config.secretsNetwork.customAllowedDomains.isEmpty {
                                    FlowChipLayout(spacing: 6) {
                                        ForEach(configManager.config.secretsNetwork.customAllowedDomains, id: \.self) { domain in
                                            HStack(spacing: 4) {
                                                Text(domain)
                                                    .font(.system(size: 10.5, design: .monospaced))
                                                Button {
                                                    configManager.config.secretsNetwork.customAllowedDomains.removeAll { $0 == domain }
                                                } label: {
                                                    Image(systemName: "xmark")
                                                        .font(.system(size: 8.5, weight: .bold))
                                                }
                                                .buttonStyle(.plain)
                                            }
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                                        }
                                    }
                                }
                            }
                        }

                        Divider()

                        // Optional Mac Go CLI local cert row
                        HStack(alignment: .top, spacing: 10) {
                            Circle()
                                .fill(state.keychainCATrusted ? mintAccent : Color.secondary.opacity(0.45))
                                .frame(width: 7, height: 7)
                                .padding(.top, 4)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(state.keychainCATrusted
                                     ? "Mac Go CLIs protected (gh, fly, stripe, supabase)"
                                     : "Optional: Protect Mac Go CLIs (gh, fly, stripe, supabase)")
                                    .font(.system(size: 11.5, weight: .medium))
                                Text(state.keychainCATrusted
                                     ? "Local proxy certificate is trusted in Login Keychain. Removable anytime."
                                     : "git, npm, Node, Bun, Python, curl, and Linux VMs already work automatically. Trust the local cert once (Touch ID) to cover Go CLIs on Mac too.")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            if state.keychainCATrusted {
                                Button("Remove Cert") { removeLocalCAFromKeychain() }
                                    .controlSize(.small)
                                    .disabled(state.caBusy)
                            } else {
                                Button("Trust Cert…") { trustLocalCAInKeychain() }
                                    .controlSize(.small)
                                    .disabled(state.caBusy || state.proxyPort == nil)
                            }
                        }

                        // Collapsible advanced proxy controls
                        Button {
                            state.showAdvancedProxy.toggle()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: state.showAdvancedProxy ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("Advanced proxy settings")
                                    .font(.system(size: 11, weight: .medium))
                                Spacer()
                                Text(state.proxyPort.map { "Proxy on :\($0)" } ?? "Proxy off")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)

                        if state.showAdvancedProxy {
                            VStack(alignment: .leading, spacing: 10) {
                                SettingsToggleRow(
                                    title: "Enable local proxy sidecar (boobox-proxy)",
                                    subtitle: "Keeps real API keys off sandboxes using fake tokens.",
                                    isOn: $configManager.config.secretsNetwork.proxyEnabled
                                )
                                SettingsToggleRow(
                                    title: "Swap keys on HTTPS tools (Selective TLS MITM)",
                                    subtitle: "Intercepts HTTPS only for domains tied to a saved key; all other sites stay passthrough.",
                                    isOn: $configManager.config.secretsNetwork.selectiveMITMEnabled
                                )
                                if configManager.config.secretsNetwork.egressMode == .full {
                                    SettingsToggleRow(
                                        title: "Force all sockets through proxy in Standard mode",
                                        subtitle: "Blocks direct outbound IP sockets so even tools ignoring HTTPS_PROXY are logged.",
                                        isOn: $configManager.config.secretsNetwork.strictProxyRouting
                                    )
                                }
                                if let fp = state.caFingerprint, !fp.isEmpty {
                                    Text("Local CA SHA-256: \(fp.prefix(16))…\(fp.suffix(8))")
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.03)))
                        }
                    }
                }

                // 3. Saved Keys
                SettingsCard(title: "Saved Keys") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .top, spacing: 10) {
                            Text("Stored only on your Mac (~/boo_box/vault/) or 1Password. Every tab gets unique fake tokens revoked on close.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button {
                                state.showImportSheet = true
                            } label: {
                                Label("Import from Mac…", systemImage: "square.and.arrow.down")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Quick Presets:")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            FlowChipLayout(spacing: 5) {
                                ForEach(VaultSecretEntry.presets) { preset in
                                    Button(preset.label) {
                                        state.newEnvVar = preset.envVar
                                        state.newAllowedHosts = preset.allowedHosts.joined(separator: ", ")
                                        state.newBaseURLVar = preset.baseURLVar
                                        state.newBaseURLPrefix = preset.baseURLPathPrefix
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                TextField("ENV_VAR (e.g. ANTHROPIC_API_KEY)", text: $state.newEnvVar)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11.5, design: .monospaced))
                                Picker("", selection: $state.newSource) {
                                    ForEach(VaultSecretSource.allCases) { src in
                                        Text(src.label).tag(src)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 155)
                            }

                            if state.newSource == .keychain {
                                SecureField("Secret value (saved to host-only Vault)", text: $state.newSecretValue)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11.5, design: .monospaced))
                            } else {
                                HStack(spacing: 6) {
                                    TextField("op://Vault/Item/credential", text: $state.newOnePasswordRef)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 11.5, design: .monospaced))
                                    if !SecretsVaultManager.shared.isOnePasswordAvailable {
                                        Text("`op` CLI not installed")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }

                            HStack(spacing: 8) {
                                TextField("Allowed hosts (e.g. api.anthropic.com)", text: $state.newAllowedHosts)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11.5, design: .monospaced))
                                TextField("Base URL var (optional)", text: $state.newBaseURLVar)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .frame(width: 175)
                            }

                            HStack {
                                if let msg = state.statusMessage {
                                    Text(msg)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(state.statusIsError ? Color.orange : mintAccent)
                                }
                                Spacer()
                                Button("Save Secret to Vault") {
                                    addVaultSecret()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(mintAccent)
                                .controlSize(.small)
                                .disabled(!canSaveNewSecret)
                            }
                        }

                        if !configManager.config.secretsNetwork.secrets.isEmpty {
                            Divider()
                            VStack(spacing: 8) {
                                ForEach($configManager.config.secretsNetwork.secrets) { $entry in
                                    HStack(spacing: 10) {
                                        Toggle("", isOn: $entry.enabled)
                                            .toggleStyle(.switch)
                                            .controlSize(.mini)
                                            .labelsHidden()

                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(entry.envVar)
                                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                                Text(entry.source == .keychain ? "Host Vault" : "1Password")
                                                    .font(.system(size: 9.5, weight: .medium))
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1.5)
                                                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                                                    .foregroundStyle(.secondary)
                                                if !entry.baseURLVar.isEmpty {
                                                    Text("→ \(entry.baseURLVar)")
                                                        .font(.system(size: 10, design: .monospaced))
                                                        .foregroundStyle(mintAccent)
                                                }
                                            }
                                            Text("Allowed hosts: \(entry.allowedHosts.joined(separator: ", "))")
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }

                                        Spacer()

                                        Button(role: .destructive) {
                                            deleteVaultSecret(entry)
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 11))
                                        }
                                        .buttonStyle(.borderless)
                                    }
                                    .padding(8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(Color.primary.opacity(0.04))
                                    )
                                }
                            }
                        }
                    }
                }

                // 3. Live Egress Audit Log
                SettingsCard(title: "Live Egress Activity") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("\(state.auditEvents.count) recent request(s)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Refresh") { refreshProxyState() }
                                .controlSize(.mini)
                            Button("Clear") {
                                SecretsVaultManager.shared.clearAuditEvents {
                                    state.auditEvents = []
                                }
                            }
                            .controlSize(.mini)
                            .disabled(state.auditEvents.isEmpty)
                        }

                        if state.auditEvents.isEmpty {
                            Text("No proxied requests recorded yet.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 4)
                        } else {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(state.auditEvents.prefix(20)) { ev in
                                    HStack(spacing: 8) {
                                        Text(ev.formattedTime)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                        Text(badgeText(for: ev.decision))
                                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(badgeColor(for: ev.decision))
                                            .frame(width: 66, alignment: .leading)
                                        Text(ev.host)
                                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                            .lineLimit(1)
                                        Spacer()
                                        Text(ev.reason)
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(22)
        }
        .onAppear { refreshProxyState() }
        .onChange(of: configManager.config.secretsNetwork.proxyEnabled) { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { refreshProxyState() }
        }
        .sheet(isPresented: $state.showImportSheet) {
            HostCredentialImportSheet(onImported: { count in
                if count > 0 {
                    state.statusMessage = "Imported \(count) credential(s) into Host Vault — active sandboxes hot-reloaded with phantom tokens"
                    state.statusIsError = false
                    refreshProxyState()
                }
            })
        }
    }

    private var canSaveNewSecret: Bool {
        let env = state.newEnvVar.trimmingCharacters(in: .whitespacesAndNewlines)
        let hosts = state.newAllowedHosts.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !env.isEmpty, !hosts.isEmpty else { return false }
        switch state.newSource {
        case .keychain:
            return !state.newSecretValue.isEmpty
        case .onePassword:
            return state.newOnePasswordRef.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("op://")
        }
    }

    private func addVaultSecret() {
        let envVar = state.newEnvVar.trimmingCharacters(in: .whitespacesAndNewlines)
        let hosts = state.newAllowedHosts
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !envVar.isEmpty, !hosts.isEmpty else { return }

        let entryID = UUID()
        if state.newSource == .keychain {
            do {
                try SecretsVaultManager.shared.saveKeychainSecret(state.newSecretValue, for: entryID)
            } catch {
                state.statusMessage = error.localizedDescription
                state.statusIsError = true
                return
            }
        }

        let entry = VaultSecretEntry(
            id: entryID,
            envVar: envVar,
            source: state.newSource,
            onePasswordRef: state.newSource == .onePassword ? state.newOnePasswordRef.trimmingCharacters(in: .whitespacesAndNewlines) : "",
            allowedHosts: hosts,
            baseURLVar: state.newBaseURLVar.trimmingCharacters(in: .whitespacesAndNewlines),
            baseURLPathPrefix: state.newBaseURLPrefix.trimmingCharacters(in: .whitespacesAndNewlines),
            enabled: true
        )
        configManager.config.secretsNetwork.secrets.append(entry)
        state.newEnvVar = ""
        state.newSecretValue = ""
        state.newOnePasswordRef = ""
        state.newAllowedHosts = ""
        state.newBaseURLVar = ""
        state.newBaseURLPrefix = ""
        state.statusMessage = "Saved \(envVar) to host vault (new sandboxes get a phantom token)"
        state.statusIsError = false
        refreshProxyState()
    }

    private func deleteVaultSecret(_ entry: VaultSecretEntry) {
        if entry.source == .keychain {
            SecretsVaultManager.shared.deleteKeychainSecret(for: entry.id)
        }
        configManager.config.secretsNetwork.secrets.removeAll { $0.id == entry.id }
    }

    private func addCustomDomain() {
        let cleaned = state.newDomainText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return }
        if !configManager.config.secretsNetwork.customAllowedDomains.contains(cleaned) {
            configManager.config.secretsNetwork.customAllowedDomains.append(cleaned)
        }
        state.newDomainText = ""
    }

    private func refreshProxyState() {
        state.proxyPort = SecretsVaultManager.shared.currentProxyPort
        state.caFingerprint = SecretsVaultManager.shared.caFingerprintSHA256
        DispatchQueue.global(qos: .userInitiated).async {
            let trusted = SecretsVaultManager.shared.isLocalCATrustedInKeychain(forceRefresh: true)
            DispatchQueue.main.async {
                state.keychainCATrusted = trusted
            }
        }
        SecretsVaultManager.shared.fetchAuditEvents { events in
            state.auditEvents = events
        }
    }

    private func trustLocalCAInKeychain() {
        state.caBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try SecretsVaultManager.shared.trustLocalCAInLoginKeychain()
                DispatchQueue.main.async {
                    state.caBusy = false
                    state.keychainCATrusted = true
                    state.statusMessage = "Local proxy CA trusted in Login Keychain — macOS Go & native CLIs now use phantom tokens"
                    state.statusIsError = false
                    BooBoxConfigManager.shared.onSyncLiveEnv?()
                }
            } catch {
                DispatchQueue.main.async {
                    state.caBusy = false
                    state.statusMessage = error.localizedDescription
                    state.statusIsError = true
                }
            }
        }
    }

    private func removeLocalCAFromKeychain() {
        state.caBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try SecretsVaultManager.shared.removeLocalCAFromLoginKeychain()
                DispatchQueue.main.async {
                    state.caBusy = false
                    state.keychainCATrusted = false
                    state.statusMessage = "Removed local proxy CA from Login Keychain (env-var CA remains active for git, npm, Node, Bun, Python, Linux VMs)"
                    state.statusIsError = false
                    BooBoxConfigManager.shared.onSyncLiveEnv?()
                }
            } catch {
                DispatchQueue.main.async {
                    state.caBusy = false
                    state.statusMessage = error.localizedDescription
                    state.statusIsError = true
                }
            }
        }
    }

    private func simpleEgressSummary(for mode: EgressNetworkMode) -> String {
        switch mode {
        case .full: "Day-to-day default: download packages and call APIs freely while your real keys and Mac files stay protected."
        case .allowlist: "Strict mode: only AI APIs, GitHub, package registries, and custom domains below are reachable."
        case .offline: "Air-gapped: all outbound internet and DNS are blocked."
        }
    }
    private func badgeText(for decision: String) -> String {
        switch decision {
        case "secret_injected": "SECRET"
        case "leak_blocked": "LEAK!"
        case "blocked": "BLOCKED"
        default: "ALLOW"
        }
    }

    private func badgeColor(for decision: String) -> Color {
        switch decision {
        case "secret_injected": mintAccent
        case "leak_blocked": .red
        case "blocked": .orange
        default: .secondary
        }
    }
}

// MARK: - 1-Click Host Credential Import Sheet

@MainActor
private final class HostCredentialImportState: ObservableObject {
    @Published var isScanning = true
    @Published var items: [DiscoveredHostCredential] = []
    @Published var selectedIDs: Set<String> = []
    @Published var keychainCATrusted = false
}

struct HostCredentialImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var state = HostCredentialImportState()
    var onImported: (Int) -> Void = { _ in }
    private let mintAccent = Color(red: 0.25, green: 0.84, blue: 0.72)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(mintAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import Credentials into Host Sidecar")
                        .font(.system(size: 14, weight: .semibold))
                    Text("Pulls existing keys from your Mac into ~/boo_box/vault/ (Seatbelt-denied) so every sandbox & Linux VM starts logged in with worthless phantom tokens.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            .padding(16)

            Divider()

            if state.isScanning {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Scanning shell environment and local CLI logins (gh, npm, Vercel, Fly, Stripe, Cloudflare)…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 210)
            } else if state.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "key.slash")
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                    Text("No existing developer credentials detected")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("Checked login shell env, ~/.zshrc, gh CLI, ~/.npmrc, Vercel, Fly, Stripe, and Wrangler. You can add keys manually or via 1Password (op://) in Settings → Secrets & Network.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity, minHeight: 210)
                .padding(16)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(state.items) { item in
                            let isSelected = state.selectedIDs.contains(item.id)
                            HStack(alignment: .top, spacing: 10) {
                                Toggle("", isOn: Binding(
                                    get: { isSelected },
                                    set: { checked in
                                        if checked { state.selectedIDs.insert(item.id) } else { state.selectedIDs.remove(item.id) }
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
                                    HStack(spacing: 6) {
                                        Text("From \(item.sourceDescription)")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                        Text("·")
                                            .foregroundStyle(.tertiary)
                                        Text("Bound to \(item.allowedHosts.joined(separator: ", "))")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    if item.usesGoCLIOnMac && !state.keychainCATrusted {
                                        Text("Works in Linux VMs & git immediately; trust Local CA in Settings for macOS Go CLI")
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(.orange)
                                    }
                                }
                                Spacer()
                            }
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.primary.opacity(isSelected ? 0.06 : 0.025))
                            )
                        }
                    }
                    .padding(14)
                }
                .frame(minHeight: 200, maxHeight: 340)
            }

            Divider()

            HStack(spacing: 8) {
                if !state.items.isEmpty {
                    Button(state.selectedIDs.count == state.items.count ? "Deselect All" : "Select All") {
                        if state.selectedIDs.count == state.items.count {
                            state.selectedIDs.removeAll()
                        } else {
                            state.selectedIDs = Set(state.items.map(\.id))
                        }
                    }
                    .controlSize(.small)
                }
                Button("Rescan") { runScan() }
                    .controlSize(.small)
                    .disabled(state.isScanning)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Import \(state.selectedIDs.count) into Sidecar") {
                    let chosen = state.items.filter { state.selectedIDs.contains($0.id) }
                    let count = HostCredentialImporter.shared.importCredentials(chosen)
                    onImported(count)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.isScanning || state.selectedIDs.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 580)
        .onAppear { runScan() }
    }

    private func runScan() {
        state.isScanning = true
        DispatchQueue.global(qos: .userInitiated).async {
            let found = HostCredentialImporter.shared.scanHostCredentials()
            let kcTrusted = SecretsVaultManager.shared.isLocalCATrustedInKeychain()
            DispatchQueue.main.async {
                state.items = found
                state.keychainCATrusted = kcTrusted
                // Pre-select all discovered credentials not yet in Vault (or all if re-importing)
                let fresh = found.filter { !$0.alreadyInVault }.map(\.id)
                state.selectedIDs = Set(fresh.isEmpty ? found.map(\.id) : fresh)
                state.isScanning = false
            }
        }
    }
}

// MARK: - Private Linux MicroVM Tab

@MainActor
private final class PrivateVMUIState: ObservableObject {
    @Published var showGeneratedScript = false
}

/// Shared live Dockerfile inspection preview used by Settings → Private VM and Per-VM Configuration.
struct DockerfileInspectionPreview: View {
    let parsed: ParsedDockerfile
    let autoDetected: Bool
    let copyContextEnabled: Bool
    let isOffline: Bool
    @Binding var showScript: Bool

    private let vmBlue = Color(red: 0.38, green: 0.72, blue: 1.0)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(vmBlue)
                Text(parsed.sourceURL.lastPathComponent)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                Text(autoDetected ? "Auto-detected" : "Selected")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(vmBlue)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(vmBlue.opacity(0.14)))
                Spacer()
                Button(showScript ? "Hide Script" : "Preview Script") {
                    showScript.toggle()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(vmBlue)
            }

            Text(parsed.summaryLine)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !parsed.baseRuntimePackages.isEmpty || parsed.installsBun {
                let pkgs = parsed.baseRuntimePackages + (parsed.installsBun ? ["bun"] : [])
                HStack(spacing: 5) {
                    Image(systemName: "shippingbox")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(red: 0.25, green: 0.84, blue: 0.72))
                    Text("Alpine runtime auto-install: \(pkgs.joined(separator: ", "))")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }

            if let cmd = parsed.defaultCommand, !cmd.isEmpty {
                Text("CMD / ENTRYPOINT (saved to /root/.boobox-dockerfile-cmd): \(cmd)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }

            if !parsed.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(parsed.warnings, id: \.self) { warn in
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 10))
                                .foregroundStyle(.orange)
                                .padding(.top, 1.5)
                            Text(warn)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            if showScript {
                let ctxPoint = (parsed.requiresCopyContext && copyContextEnabled) ? "/mnt/context" : nil
                let preview = parsed.generateProvisioningScript(contextMountPoint: ctxPoint, isOffline: isOffline)
                ScrollView(.vertical) {
                    Text(preview)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(8)
                }
                .frame(maxHeight: 150)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.black.opacity(0.22))
                )
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(vmBlue.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(vmBlue.opacity(0.20), lineWidth: 0.75)
                )
        )
    }
}

private struct PrivateVMSettingsTab: View {
    @ObservedObject var configManager: BooBoxConfigManager
    @StateObject private var uiState = PrivateVMUIState()

    private var memoryOptionsMB: [Int] {
        let maxMB = PrivateVMConfig.maxMemoryMB
        return [512, 1024, 2048, 4096, 8192, 16384].filter { $0 <= maxMB }
    }

    var body: some View {
        let vmCfg = configManager.config.privateVM
        let resolvedDF = DockerfileParser.resolveDockerfile(for: vmCfg)
        let parsedDF = resolvedDF.flatMap { try? DockerfileParser.parse(at: $0.url, contextDirectoryURL: $0.contextDir) }

        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SettingsHeader(
                    title: "Private Linux MicroVM",
                    subtitle: "Configure CPU, memory, networking, warm pool, Dockerfile setup, and optional VirtioFS sharing for arm64 Linux microVMs (`⇧⌘N`). Changes apply to newly created VMs."
                )

                SettingsCard(title: "Compute & Warm Pool") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Virtual CPUs")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text("Allocated vCPU cores per Linux microVM (host has \(PrivateVMConfig.maxCPUCount) cores).")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Stepper(
                                "\(configManager.config.privateVM.clampedCPUCount) vCPU",
                                value: $configManager.config.privateVM.cpuCount,
                                in: 1...PrivateVMConfig.maxCPUCount
                            )
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                        }

                        Divider()

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Memory (RAM)")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text("Lazily faulted by Apple Silicon Virtualization.framework (only used pages consume host RAM).")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("", selection: $configManager.config.privateVM.memoryMB) {
                                ForEach(memoryOptionsMB, id: \.self) { mb in
                                    Text(mb >= 1024 ? "\(mb / 1024) GB" : "\(mb) MB").tag(mb)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 110)
                        }

                        Divider()

                        SettingsToggleRow(
                            title: "Keep 1 standby warm VM ready",
                            subtitle: "Pre-boots one idle Alpine Linux VM after your first Private VM launch so subsequent `⌘⌥N` presses open in <1 ms. Turn off to save ~40 MB idle RAM.",
                            isOn: $configManager.config.privateVM.prewarmPool
                        )
                    }
                }

                SettingsCard(title: "Network Isolation & Host Proxy") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("", selection: $configManager.config.privateVM.networkMode) {
                            ForEach(PrivateVMNetworkMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        Text(configManager.config.privateVM.networkMode.summary)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        Divider()

                        SettingsToggleRow(
                            title: "Route Private VMs through Host Secrets Proxy (vsock:5125)",
                            subtitle: "Relays guest HTTP/HTTPS (127.0.0.1:18080) over vsock to host boobox-proxy and installs the public proxy CA in Linux /etc/ssl/certs — so even Offline (0-NIC) VMs get allowlisted LLM APIs, git, gh, and npm using phantom tokens with zero direct internet escape.",
                            isOn: $configManager.config.privateVM.useHostProxy
                        )
                    }
                }

                SettingsCard(title: "Optional Host Folder Share (VirtioFS → /mnt/host)") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Private VMs are air-gapped from your Mac by default. Optionally share one folder via VirtioFS mounted at `/mnt/host` inside the guest.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 8) {
                            Text(configManager.config.privateVM.sharedHostPath.isEmpty
                                 ? "None (air-gapped)"
                                 : configManager.config.privateVM.sharedHostPath)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(configManager.config.privateVM.sharedHostPath.isEmpty ? .secondary : .primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.primary.opacity(0.06))
                                )

                            Button("Browse…") { pickSharedVMFolder() }
                                .controlSize(.small)

                            if !configManager.config.privateVM.sharedHostPath.isEmpty {
                                Button("Clear") {
                                    configManager.config.privateVM.sharedHostPath = ""
                                }
                                .controlSize(.small)
                            }
                        }

                        if !configManager.config.privateVM.sharedHostPath.isEmpty {
                            SettingsToggleRow(
                                title: "Mount shared folder Read-Only",
                                subtitle: "Recommended. Unchecking grants the Linux VM write access to the selected Mac folder.",
                                isOn: $configManager.config.privateVM.sharedHostReadOnly
                            )
                        }
                    }
                }

                SettingsCard(title: "Dockerfile / Containerfile Setup") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Point to any Dockerfile / Containerfile (or let boo_box auto-detect one inside your shared folder) to automatically configure base runtimes, `ENV`, `WORKDIR`, `COPY`, and `RUN` steps on VM boot — zero Docker daemon required.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 8) {
                            let displayLabel: String = {
                                if !vmCfg.dockerfilePath.isEmpty { return vmCfg.dockerfilePath }
                                if let resolvedDF {
                                    return "Auto-detected: \(resolvedDF.url.path)"
                                }
                                return "None (default Alpine 3.21 arm64)"
                            }()
                            Text(displayLabel)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle((vmCfg.dockerfilePath.isEmpty && resolvedDF == nil) ? .secondary : .primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.primary.opacity(0.06))
                                )

                            Button("Browse…") { pickDockerfile() }
                                .controlSize(.small)

                            if !vmCfg.dockerfilePath.isEmpty {
                                Button("Clear") {
                                    configManager.config.privateVM.dockerfilePath = ""
                                }
                                .controlSize(.small)
                            }
                        }

                        SettingsToggleRow(
                            title: "Auto-detect Dockerfile in shared folder (/mnt/host)",
                            subtitle: "Recognizes `Dockerfile`, `Containerfile`, `Dockerfile.dev`, `.devcontainer/Dockerfile`, and `docker/Dockerfile` when no explicit file is chosen.",
                            isOn: $configManager.config.privateVM.autoDetectDockerfile
                        )

                        SettingsToggleRow(
                            title: "Allow Read-Only COPY from Dockerfile directory",
                            subtitle: "Temporarily mounts the Dockerfile's context folder strictly read-only during boot provisioning for `COPY` instructions, then unmounts it if the VM has no host share.",
                            isOn: $configManager.config.privateVM.dockerfileCopyContext
                        )

                        if let parsedDF, let resolvedDF {
                            DockerfileInspectionPreview(
                                parsed: parsedDF,
                                autoDetected: resolvedDF.autoDetected,
                                copyContextEnabled: vmCfg.dockerfileCopyContext,
                                isOffline: vmCfg.networkMode == .offline,
                                showScript: $uiState.showGeneratedScript
                            )
                        } else if !vmCfg.dockerfilePath.isEmpty {
                            Text("File not found or unreadable at \(vmCfg.dockerfilePath)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
            .padding(22)
        }
    }

    private func pickSharedVMFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Host Folder to Share into Private VM (/mnt/host)"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        let resolved = url.resolvingSymlinksInPath().path
        configManager.config.privateVM.sharedHostPath = resolved.hasPrefix(home + "/")
            ? "~/" + String(resolved.dropFirst(home.count + 1))
            : resolved
    }

    private func pickDockerfile() {
        let panel = NSOpenPanel()
        panel.title = "Choose Dockerfile or Containerfile for Private Linux VM"
        panel.message = "Select a Dockerfile, Containerfile, or project directory containing one."
        panel.prompt = "Select Dockerfile"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        let resolved = url.resolvingSymlinksInPath().path
        configManager.config.privateVM.dockerfilePath = resolved.hasPrefix(home + "/")
            ? "~/" + String(resolved.dropFirst(home.count + 1))
            : resolved
    }
}

// MARK: - Ephemeral Box Setup Tab

@MainActor
private final class SetupInputState: ObservableObject {
    @Published var newEnvKey = ""
    @Published var newEnvValue = ""
    @Published var showNewValue = false
}

@MainActor
private final class EnvVarRowState: ObservableObject {
    @Published var isRevealed = false
    @Published var justCopied = false
}

private struct EphemeralSetupSettingsTab: View {
    @ObservedObject var configManager: BooBoxConfigManager
    @StateObject private var input = SetupInputState()
    @FocusState private var focusNewValue: Bool
    private let suggestedEnvVars = [
        "OPENAI_API_KEY",
        "ANTHROPIC_API_KEY",
        "OPENROUTER_API_KEY",
        "GEMINI_API_KEY",
        "GITHUB_TOKEN",
    ]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SettingsHeader(
                    title: "Ephemeral Box Setup",
                    subtitle: "Define what gets installed and executed automatically in every new Private VM or macOS Sandbox session."
                )

                SettingsCard(title: "Private VM — Startup Script (/bin/sh)") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Runs automatically inside every new Private VM (Alpine Linux; base includes zsh, git, curl, python3, ripgrep, jq, vim). Logs saved to `/var/log/boobox-setup.log`.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        CodeEditorBox(
                            text: $configManager.config.ephemeralSetup.privateVMSetupScript,
                            placeholder: "# Example:\n# apk add --no-cache nodejs npm tmux\n# git config --global init.defaultBranch main"
                        )
                    }
                }

                SettingsCard(title: "macOS Sandbox — First-Run Setup Script (/bin/zsh)") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Runs once inside `sandbox-exec` the first time a new macOS Sandbox session opens (never re-runs on saved session resume).")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        CodeEditorBox(
                            text: $configManager.config.ephemeralSetup.sandboxSetupScript,
                            placeholder: "# Example:\n# git config --global init.defaultBranch main"
                        )
                    }
                }

                SettingsCard(title: "Environment Variables") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Loaded via a private `0600` `.boobox-env.sh` file sourced by `.zshrc` (never exposed in `ps` args). Stored owner-only (`0600`) in `~/boo_box/config.json`.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 16) {
                            Toggle("macOS Sandbox sessions", isOn: $configManager.config.ephemeralSetup.injectEnvIntoMacSandbox)
                                .toggleStyle(.checkbox)
                                .font(.system(size: 11.5, weight: .medium))
                            Toggle("Private VMs (Linux)", isOn: $configManager.config.ephemeralSetup.injectEnvIntoPrivateVM)
                                .toggleStyle(.checkbox)
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .padding(.bottom, 2)

                        if !configManager.config.ephemeralSetup.envVars.isEmpty {
                            VStack(spacing: 6) {
                                ForEach($configManager.config.ephemeralSetup.envVars) { $entry in
                                    EnvVarRowView(
                                        entry: $entry,
                                        onDelete: {
                                            let targetID = entry.id
                                            configManager.config.ephemeralSetup.envVars.removeAll { $0.id == targetID }
                                        }
                                    )
                                }
                            }
                        }
                        // New KEY = VALUE entry row
                        HStack(spacing: 6) {
                            TextField("NAME", text: $input.newEnvKey)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))
                                .frame(width: 170)
                                .onSubmit { focusNewValue = true }

                            Text("=")
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(.tertiary)

                            Group {
                                if input.showNewValue {
                                    TextField("value", text: $input.newEnvValue)
                                } else {
                                    SecureField("value", text: $input.newEnvValue)
                                }
                            }
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                            .focused($focusNewValue)
                            .onSubmit { addEnvVar() }

                            Button {
                                input.showNewValue.toggle()
                            } label: {
                                Image(systemName: input.showNewValue ? "eye.slash" : "eye")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, height: 22)
                            }
                            .buttonStyle(.plain)
                            .help(input.showNewValue ? "Hide value" : "Show value")

                            Button("Add") { addEnvVar() }
                                .controlSize(.small)
                                .disabled(input.newEnvKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        HStack(spacing: 6) {
                            Text("Quick key:")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.tertiary)
                            FlowChipLayout(spacing: 5) {
                                ForEach(suggestedEnvVars, id: \.self) { key in
                                    Button {
                                        input.newEnvKey = key
                                        focusNewValue = true
                                    } label: {
                                        Text(key)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2.5)
                                            .background(Capsule().fill(Color.primary.opacity(0.055)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
            .padding(22)
        }
    }

    private func addEnvVar() {
        let cleanedKey = input.newEnvKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedKey.isEmpty else { return }
        if let idx = configManager.config.ephemeralSetup.envVars.firstIndex(where: { $0.key == cleanedKey }) {
            configManager.config.ephemeralSetup.envVars[idx].value = input.newEnvValue
        } else {
            configManager.config.ephemeralSetup.envVars.append(
                EnvVarEntry(key: cleanedKey, value: input.newEnvValue)
            )
        }
        input.newEnvKey = ""
        input.newEnvValue = ""
        input.showNewValue = false
    }
}

private struct EnvVarRowView: View {
    @Binding var entry: EnvVarEntry
    let onDelete: () -> Void
    @StateObject private var state = EnvVarRowState()

    var body: some View {
        HStack(spacing: 6) {
            TextField("NAME", text: $entry.key)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .frame(width: 170)

            Text("=")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)

            Group {
                if state.isRevealed {
                    TextField("value", text: $entry.value)
                } else {
                    SecureField("value", text: $entry.value)
                }
            }
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 11.5, design: .monospaced))

            Button {
                state.isRevealed.toggle()
            } label: {
                Image(systemName: state.isRevealed ? "eye.slash" : "eye")
                    .font(.system(size: 11))
                    .foregroundStyle(state.isRevealed ? Color.primary : Color.secondary)
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.plain)
            .help(state.isRevealed ? "Hide value" : "Show value")

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.value, forType: .string)
                state.justCopied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    state.justCopied = false
                }
            } label: {
                Image(systemName: state.justCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11))
                    .foregroundStyle(state.justCopied ? Color(red: 0.25, green: 0.84, blue: 0.72) : Color.secondary)
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.plain)
            .help("Copy value")

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.plain)
            .help("Delete variable")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
    }
}


// MARK: - Sandbox Access Tab

// MARK: - Global Env Tab

@MainActor
private final class GlobalEnvViewState: ObservableObject {
    @Published var inventory: GlobalEnvInventory = .empty
    @Published var isLoading = false
    @Published var installScript = ""
    @Published var isRunningAction = false
    @Published var outputLog: String? = nil
    @Published var outputIsError = false
}

private struct GlobalEnvSettingsTab: View {
    @ObservedObject var configManager: BooBoxConfigManager
    @StateObject private var state = GlobalEnvViewState()

    private let mintAccent = Color(red: 0.25, green: 0.84, blue: 0.72)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SettingsHeader(
                    title: "Global Sandbox Environment",
                    subtitle: "Run any install script inside an isolated sandbox targeting ~/boo_box/env. Every directory with executables is automatically discovered and added to PATH across all sessions."
                )

                SettingsCard(title: "Install Into Global Env (Sandboxed)") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Paste any install command (curl | sh, npm i -g, bun add -g, uv tool install, go install, cargo install, tarball extract…). Runs inside Seatbelt with HOME=\(configManager.config.sandboxAccess.sandboxToolsPath) — your Mac stays untouched.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        CodeEditorBox(
                            text: $state.installScript,
                            placeholder: "# Example:\n# curl -LsSf https://astral.sh/uv/install.sh | sh\n# npm install -g @openai/codex"
                        )
                        .frame(height: 82)

                        HStack(spacing: 8) {
                            Text("boo env run '<script>'  ·  boo env shell  ·  boo tools")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .textSelection(.enabled)
                                .lineLimit(1)
                            Spacer()
                            Button(state.isRunningAction ? "Running…" : "Run in Sandbox") {
                                runScript(state.installScript)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(
                                state.isRunningAction
                                    || !configManager.config.sandboxAccess.persistentSandboxTools
                                    || state.installScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            )
                        }

                        if state.isRunningAction {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text("Executing inside Seatbelt sandbox (HOME=\(configManager.config.sandboxAccess.sandboxToolsPath))…")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        } else if let log = state.outputLog, !log.isEmpty {
                            ScrollView {
                                Text(log)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(state.outputIsError ? Color.orange : mintAccent)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(maxHeight: 96)
                            .padding(8)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.primary.opacity(0.05))
                            )
                        }
                    }
                }

                SettingsCard(title: "Installed Toolchains (by Directory Path)") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Text("\(state.inventory.directories.count) path\(state.inventory.directories.count == 1 ? "" : "s") · \(state.inventory.totalBinaries) executable\(state.inventory.totalBinaries == 1 ? "" : "s") on sandbox PATH")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                refreshInventory()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(state.isLoading)
                            .help("Rescan ~/boo_box/env for executable directories")
                        }

                        if state.inventory.directories.isEmpty {
                            Text("No custom toolchains installed yet. Paste an install command above or run boo env run '<script>' — agents can also install global tools directly inside any sandbox.")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                                .padding(.vertical, 6)
                        } else {
                            VStack(spacing: 8) {
                                ForEach(state.inventory.directories) { entry in
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 6) {
                                            Image(systemName: "folder.fill")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(mintAccent)
                                            Text(entry.displayPath)
                                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                                .textSelection(.enabled)
                                            Spacer()
                                            Button("Reveal") {
                                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
                                            }
                                            .controlSize(.mini)
                                            if entry.path != state.inventory.envRoot + "/bin" {
                                                Button("Remove") {
                                                    removeDir(entry.path)
                                                }
                                                .controlSize(.mini)
                                                .disabled(state.isRunningAction)
                                            }
                                        }

                                        FlowChipLayout(spacing: 4) {
                                            ForEach(entry.binaries.prefix(32), id: \.self) { bin in
                                                Text(bin)
                                                    .font(.system(size: 10, design: .monospaced))
                                                    .foregroundStyle(.secondary)
                                                    .padding(.horizontal, 6.5)
                                                    .padding(.vertical, 2)
                                                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                                            }
                                            if entry.binaries.count > 32 {
                                                Text("+\(entry.binaries.count - 32) more")
                                                    .font(.system(size: 10, design: .monospaced))
                                                    .foregroundStyle(.tertiary)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                            }
                                        }
                                    }
                                    .padding(9)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(Color.primary.opacity(0.04))
                                    )
                                }
                            }
                        }
                    }
                }

                SettingsCard(title: "Environment Location") {
                    VStack(alignment: .leading, spacing: 10) {
                        SettingsToggleRow(
                            title: "Share Global Environment Across All Sandboxes",
                            subtitle: "Confines all installed toolchains and global packages to one isolated directory so sessions share them without ever modifying host /opt/homebrew.",
                            isOn: $configManager.config.sandboxAccess.persistentSandboxTools
                        )

                        if configManager.config.sandboxAccess.persistentSandboxTools {
                            Divider()
                            HStack(spacing: 6) {
                                TextField("~/boo_box/env", text: $configManager.config.sandboxAccess.sandboxToolsPath)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11.5, design: .monospaced))
                                Button("Browse…") { pickEnvFolder() }
                                    .controlSize(.small)
                                Button("Reveal") {
                                    let url = configManager.config.sandboxAccess.resolvedToolsURL()
                                    GlobalEnvManager.shared.ensureLayout(at: url)
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                }
                                .controlSize(.small)
                                Button("Reset", role: .destructive) {
                                    resetEnv()
                                }
                                .controlSize(.small)
                                .disabled(state.isRunningAction)
                            }
                        }
                    }
                }
            }
            .padding(22)
        }
        .onAppear {
            refreshInventory()
        }
    }

    private func refreshInventory() {
        let url = configManager.config.sandboxAccess.resolvedToolsURL()
        state.isLoading = true
        GlobalEnvManager.shared.fetchInventory(at: url) { inv in
            state.inventory = inv
            state.isLoading = false
        }
    }

    private func runScript(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !state.isRunningAction else { return }
        let url = configManager.config.sandboxAccess.resolvedToolsURL()
        state.isRunningAction = true
        state.outputLog = nil
        state.outputIsError = false
        GlobalEnvManager.shared.runInstallScript(trimmed, at: url) { result in
            state.isRunningAction = false
            switch result {
            case .success(let out):
                state.outputLog = out
                state.outputIsError = false
                state.installScript = ""
                refreshInventory()
            case .failure(let err):
                state.outputLog = err.localizedDescription
                state.outputIsError = true
                refreshInventory()
            }
        }
    }

    private func removeDir(_ path: String) {
        guard !state.isRunningAction else { return }
        let url = configManager.config.sandboxAccess.resolvedToolsURL()
        state.isRunningAction = true
        GlobalEnvManager.shared.removeDirectory(path, at: url) { result in
            state.isRunningAction = false
            switch result {
            case .success(let out):
                state.outputLog = out
                state.outputIsError = false
                refreshInventory()
            case .failure(let err):
                state.outputLog = err.localizedDescription
                state.outputIsError = true
            }
        }
    }

    private func resetEnv() {
        guard !state.isRunningAction else { return }
        let url = configManager.config.sandboxAccess.resolvedToolsURL()
        state.isRunningAction = true
        GlobalEnvManager.shared.reset(at: url) { result in
            state.isRunningAction = false
            switch result {
            case .success(let out):
                state.outputLog = out
                state.outputIsError = false
                refreshInventory()
            case .failure(let err):
                state.outputLog = err.localizedDescription
                state.outputIsError = true
            }
        }
    }

    private func pickEnvFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Global Sandbox Environment Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        let resolved = url.resolvingSymlinksInPath().path
        configManager.config.sandboxAccess.sandboxToolsPath = resolved.hasPrefix(home + "/")
            ? "~/" + String(resolved.dropFirst(home.count + 1))
            : resolved
        refreshInventory()
    }
}

@MainActor
private final class SandboxAccessInputState: ObservableObject {
    @Published var newPathText = ""
    @Published var newConfigPathText = ""
    @Published var newDeniedPathText = ""
    @Published var discoveredHostPathDirs: [String] = []
    @Published var showIndividualAgents = false
    @Published var showHighRiskBridges = false
    @Published var showAdvancedPaths = false
}

private struct SandboxAccessSettingsTab: View {
    @ObservedObject var configManager: BooBoxConfigManager
    @StateObject private var input = SandboxAccessInputState()

    private let builtInToolchains = [
        "/opt/homebrew", "/usr/bin", "fnm / nvm Node", "pnpm",
        "~/.bun/bin", "~/.cargo/bin", "~/.rustup", "~/.local/bin",
        "~/go/bin", "~/.deno/bin", "uv", "pyenv / rbenv",
    ]
    private let suggestedExtraPaths = [
        "~/bin", "~/.conda", "~/miniconda3", "~/.orbstack/bin", "~/.mix",
    ]
    private let suggestedConfigPaths = [
        "~/.config/nvim", "~/.continue", "~/.ollama", "~/.aws",
    ]
    private let suggestedDenyPaths = [
        "~/.orbstack/bin", "~/.docker/bin", "/opt/homebrew/bin/gh", "/Applications/1Password.app",
    ]
    private var riskyDeniedPaths: [(path: String, warning: String)] {
        configManager.config.sandboxAccess.deniedReadPaths.compactMap { path in
            SandboxAccessConfig.denyRiskWarning(for: path).map { (path, $0) }
        }
    }
    private var riskyConfiguredPaths: [(path: String, warning: String)] {
        configManager.config.sandboxAccess.extraReadPaths.compactMap { path in
            SandboxAccessConfig.riskWarning(for: path).map { (path, $0) }
        }
    }

    private var riskyConfigPaths: [(path: String, warning: String)] {
        configManager.config.sandboxAccess.extraConfigPaths.compactMap { path in
            SandboxAccessConfig.riskWarning(for: path).map { (path, $0) }
        }
    }

    private var allAgentConfigsSharedBinding: Binding<Bool> {
        Binding(
            get: {
                let a = configManager.config.sandboxAccess
                return a.shareOMPConfig || a.shareClaudeConfig || a.shareCodexConfig || a.shareOpenCodeConfig || a.shareGeminiConfig || a.shareOtherAgentConfigs
            },
            set: { enabled in
                configManager.config.sandboxAccess.shareOMPConfig = enabled
                configManager.config.sandboxAccess.shareClaudeConfig = enabled
                configManager.config.sandboxAccess.shareCodexConfig = enabled
                configManager.config.sandboxAccess.shareOpenCodeConfig = enabled
                configManager.config.sandboxAccess.shareGeminiConfig = enabled
                configManager.config.sandboxAccess.shareOtherAgentConfigs = enabled
            }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SettingsHeader(
                    title: "Sandbox Access",
                    subtitle: "Sandboxes let agents install packages and run tools freely while keeping your real Mac files, repos, and SSH keys locked down."
                )

                // 1. Day-to-Day Defaults (Simple & Calm)
                SettingsCard(title: "Day-to-Day Sandbox Defaults") {
                    VStack(alignment: .leading, spacing: 11) {
                        HStack(alignment: .top, spacing: 9) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(Color(red: 0.25, green: 0.84, blue: 0.72))
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Mac tools bleed in read-only; nothing writes out")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("Your installed Mac tools and runtimes work read-only inside each sandbox. Real repos, Desktop, Documents, ~/.ssh, ~/.aws, Keychain, and ~/boo_box/vault stay blocked.")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        Divider()

                        SettingsToggleRow(
                            title: "Inherit Mac $PATH tools & runtimes (read-only)",
                            subtitle: "Automatically exposes non-sensitive directories from your login shell $PATH (Homebrew, Node, Bun, Cargo, Python, Go, custom CLIs) read-only. Never exposes personal folders or secrets.",
                            isOn: $configManager.config.sandboxAccess.inheritHostPath
                        )

                        Divider()
                        SettingsToggleRow(
                            title: "Keep coding agent logins & settings synced",
                            subtitle: "Shares installed agent configs (OMP, Claude Code, Codex, OpenCode, Gemini) so you don't re-login in each sandbox.",
                            isOn: allAgentConfigsSharedBinding
                        )

                        Button {
                            input.showIndividualAgents.toggle()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: input.showIndividualAgents ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("Choose individual agents")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)

                        if input.showIndividualAgents {
                            VStack(alignment: .leading, spacing: 8) {
                                SettingsToggleRow(title: "OMP (~/.omp)", subtitle: "Settings, models, MCP servers, and auth.", isOn: $configManager.config.sandboxAccess.shareOMPConfig)
                                SettingsToggleRow(title: "Claude Code (~/.claude)", subtitle: "Settings, skills, MCP servers, and auth.", isOn: $configManager.config.sandboxAccess.shareClaudeConfig)
                                SettingsToggleRow(title: "Codex CLI (~/.codex)", subtitle: "Config and auth.", isOn: $configManager.config.sandboxAccess.shareCodexConfig)
                                SettingsToggleRow(title: "OpenCode (~/.config/opencode)", subtitle: "Config, themes, plugins, and auth.", isOn: $configManager.config.sandboxAccess.shareOpenCodeConfig)
                                SettingsToggleRow(title: "Gemini CLI (~/.gemini)", subtitle: "Settings and OAuth credentials.", isOn: $configManager.config.sandboxAccess.shareGeminiConfig)
                                SettingsToggleRow(title: "Other Agent Harnesses", subtitle: "Cursor, Amp, Pi, Aider, Goose, Cline, Kimi, Qwen.", isOn: $configManager.config.sandboxAccess.shareOtherAgentConfigs)
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.03)))
                        }
                    }
                }

                // 2. Blocked Paths (User Deny List)
                SettingsCard(title: "Blocked Paths (Deny List)") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Block specific binaries, apps, or folders inside macOS Sandboxes. Always overrides system defaults, inherited $PATH, and custom rules. Applies to new tabs, splits, and restarted sandboxes.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        if !riskyDeniedPaths.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(riskyDeniedPaths, id: \.path) { item in
                                    HStack(alignment: .top, spacing: 6) {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.orange)
                                            .padding(.top, 1)
                                        Text(item.warning)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.orange)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.orange.opacity(0.09)))
                        }

                        if !configManager.config.sandboxAccess.deniedReadPaths.isEmpty {
                            VStack(spacing: 5) {
                                ForEach(configManager.config.sandboxAccess.deniedReadPaths, id: \.self) { path in
                                    HStack(spacing: 8) {
                                        Image(systemName: "hand.raised.fill")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.38))
                                        Text(path)
                                            .font(.system(size: 11, design: .monospaced))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Button {
                                            configManager.config.sandboxAccess.deniedReadPaths.removeAll { $0 == path }
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Remove from Deny List")
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(Color(red: 1.0, green: 0.42, blue: 0.38).opacity(0.08))
                                    )
                                }
                            }
                        }

                        HStack(spacing: 6) {
                            TextField("/Applications/1Password.app or /opt/homebrew/bin/gh", text: $input.newDeniedPathText)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11, design: .monospaced))
                                .onSubmit { addDeniedPath() }
                            Button("Block") { addDeniedPath() }
                                .controlSize(.small)
                                .disabled(input.newDeniedPathText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Button("Browse…") { pickDeniedPath() }
                                .controlSize(.small)
                        }

                        let remainingSuggestions = suggestedDenyPaths.filter {
                            !configManager.config.sandboxAccess.deniedReadPaths.contains($0)
                        }
                        if !remainingSuggestions.isEmpty {
                            HStack(spacing: 5) {
                                Text("Examples:")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                                FlowChipLayout(spacing: 5) {
                                    ForEach(remainingSuggestions, id: \.self) { suggestion in
                                        Button {
                                            configManager.config.sandboxAccess.deniedReadPaths.append(suggestion)
                                        } label: {
                                            Text("+ \(suggestion)")
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 6.5)
                                                .padding(.vertical, 2)
                                                .background(Capsule().fill(Color.primary.opacity(0.055)))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                }

                // 2. Host Integration & Local Services
                SettingsCard(title: "Host Integration & Local Services") {
                    VStack(alignment: .leading, spacing: 11) {
                        SettingsToggleRow(
                            title: "Share git name & email (~/.gitconfig)",
                            subtitle: "Read-only access to your git author info and aliases (does not expose git credentials).",
                            isOn: $configManager.config.sandboxAccess.allowHostGitConfig
                        )

                        Divider()

                        SettingsToggleRow(
                            title: "Block local Mac services (localhost)",
                            subtitle: "Prevent sandboxes from reaching local databases or dev servers running on your Mac's 127.0.0.1.",
                            isOn: $configManager.config.sandboxAccess.blockLocalNetwork
                        )

                        Divider()

                        Button {
                            input.showHighRiskBridges.toggle()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: input.showHighRiskBridges ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("High-risk host bridges (SSH Agent, Docker, gh CLI)")
                                    .font(.system(size: 11, weight: .medium))
                                Spacer()
                                let activeRisky = (configManager.config.sandboxAccess.allowSSHAgent ? 1 : 0)
                                    + (configManager.config.sandboxAccess.allowDockerSocket ? 1 : 0)
                                    + (configManager.config.sandboxAccess.shareGHConfig ? 1 : 0)
                                if activeRisky > 0 {
                                    Text("\(activeRisky) enabled")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.orange)
                                } else {
                                    Text("All off")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)

                        if input.showHighRiskBridges {
                            VStack(alignment: .leading, spacing: 10) {
                                SettingsToggleRow(
                                    title: "Host SSH Agent (SSH_AUTH_SOCK)",
                                    subtitle: "Lets sandboxes sign git/SSH requests with loaded ssh-agent keys without reading ~/.ssh files.",
                                    isOn: $configManager.config.sandboxAccess.allowSSHAgent
                                )
                                SettingsToggleRow(
                                    title: "Host Docker / OrbStack Socket",
                                    subtitle: "High risk: Docker daemon access can bind-mount host folders and bypass the sandbox.",
                                    isOn: $configManager.config.sandboxAccess.allowDockerSocket
                                )
                                SettingsToggleRow(
                                    title: "Share Host ~/.config/gh directly",
                                    subtitle: "Exposes host gh CLI config directly instead of routing through the Secrets Vault.",
                                    isOn: $configManager.config.sandboxAccess.shareGHConfig
                                )
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.06)))
                        }
                    }
                }

                // 3. Collapsed Advanced: Custom Paths & Built-in Toolchains
                SettingsCard(title: "Advanced: Custom Paths & Binaries") {
                    VStack(alignment: .leading, spacing: 10) {
                        Button {
                            input.showAdvancedPaths.toggle()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: input.showAdvancedPaths ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("Custom read-only binaries & config folders")
                                    .font(.system(size: 11.5, weight: .medium))
                                Spacer()
                                let customCount = configManager.config.sandboxAccess.extraReadPaths.count + configManager.config.sandboxAccess.extraConfigPaths.count
                                Text(customCount > 0 ? "\(customCount) custom" : "Defaults")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)
                            }
                            .foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)

                        if input.showAdvancedPaths {
                            Divider()
                            if configManager.config.sandboxAccess.inheritHostPath {
                                Text("Inherited read-only Mac $PATH directories (click Block to deny any):")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                if input.discoveredHostPathDirs.isEmpty {
                                    Text("Loading inherited $PATH directories…")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.tertiary)
                                } else {
                                    VStack(spacing: 4) {
                                        ForEach(input.discoveredHostPathDirs, id: \.self) { dir in
                                            HStack(spacing: 8) {
                                                Text(abbreviateHomePath(dir))
                                                    .font(.system(size: 10.5, design: .monospaced))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                                Spacer()
                                                let isSystemCore = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"].contains(dir)
                                                if !isSystemCore {
                                                    Button("Block") {
                                                        let display = abbreviateHomePath(dir)
                                                        if !configManager.config.sandboxAccess.deniedReadPaths.contains(display) {
                                                            configManager.config.sandboxAccess.deniedReadPaths.append(display)
                                                            refreshDiscoveredHostPaths()
                                                        }
                                                    }
                                                    .controlSize(.mini)
                                                }
                                            }
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3)
                                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.035)))
                                        }
                                    }
                                }
                            } else {
                                Text("Built-in read-only toolchains:")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                FlowChipLayout(spacing: 5) {
                                    ForEach(builtInToolchains, id: \.self) { label in
                                        Text(label)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2.5)
                                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                                    }
                                }
                            }
                            Divider()
                            Text("Extra Read-Only Paths & Binaries (added to sandbox PATH)")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)

                            if !riskyConfiguredPaths.isEmpty {
                                ForEach(riskyConfiguredPaths, id: \.path) { item in
                                    Text("Warning: \(item.path) — \(item.warning)")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.orange)
                                }
                            }

                            ForEach(configManager.config.sandboxAccess.extraReadPaths, id: \.self) { path in
                                HStack(spacing: 8) {
                                    Text(path)
                                        .font(.system(size: 11, design: .monospaced))
                                        .lineLimit(1)
                                    Spacer()
                                    Button {
                                        configManager.config.sandboxAccess.extraReadPaths.removeAll { $0 == path }
                                    } label: {
                                        Image(systemName: "trash").font(.system(size: 10.5)).foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.04)))
                            }

                            HStack(spacing: 6) {
                                TextField("~/my-tools/bin", text: $input.newPathText)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11, design: .monospaced))
                                    .onSubmit { addPath() }
                                Button("Add") { addPath() }
                                    .controlSize(.small)
                                    .disabled(input.newPathText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                Button("Browse…") { pickExtraFolder() }
                                    .controlSize(.small)
                            }

                            Divider()
                            Text("Extra Read-Write Config Folders")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)

                            if !riskyConfigPaths.isEmpty {
                                ForEach(riskyConfigPaths, id: \.path) { item in
                                    Text("Warning: \(item.path) — \(item.warning)")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.orange)
                                }
                            }

                            ForEach(configManager.config.sandboxAccess.extraConfigPaths, id: \.self) { path in
                                HStack(spacing: 8) {
                                    Text(path)
                                        .font(.system(size: 11, design: .monospaced))
                                        .lineLimit(1)
                                    Spacer()
                                    Button {
                                        configManager.config.sandboxAccess.extraConfigPaths.removeAll { $0 == path }
                                    } label: {
                                        Image(systemName: "trash").font(.system(size: 10.5)).foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.04)))
                            }

                            HStack(spacing: 6) {
                                TextField("~/.my-agent-cli", text: $input.newConfigPathText)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11, design: .monospaced))
                                    .onSubmit { addConfigPath() }
                                Button("Add") { addConfigPath() }
                                    .controlSize(.small)
                                    .disabled(input.newConfigPathText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                Button("Browse…") { pickConfigFolder() }
                                    .controlSize(.small)
                            }
                        }
                    }
                }
            }
            .padding(22)
        }
        .onAppear { refreshDiscoveredHostPaths() }
        .onChange(of: configManager.config.sandboxAccess.deniedReadPaths) {
            refreshDiscoveredHostPaths()
        }
        .onChange(of: configManager.config.sandboxAccess.inheritHostPath) {
            refreshDiscoveredHostPaths()
        }
    }

    private func addPath() {
        let trimmed = input.newPathText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !configManager.config.sandboxAccess.extraReadPaths.contains(trimmed) {
            configManager.config.sandboxAccess.extraReadPaths.append(trimmed)
        }
        input.newPathText = ""
    }

    private func abbreviateHomePath(_ path: String) -> String {
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        if path.hasPrefix(home + "/") {
            return "~/" + String(path.dropFirst(home.count + 1))
        }
        return path
    }

    private func refreshDiscoveredHostPaths() {
        let cfg = configManager.config
        DispatchQueue.global(qos: .utility).async {
            let dirs = MacOSSandboxManager.shared.discoveredSafeHostToolchains(config: cfg).pathDirs
            DispatchQueue.main.async {
                input.discoveredHostPathDirs = dirs
            }
        }
    }

    private func addDeniedPath() {
        let trimmed = input.newDeniedPathText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !configManager.config.sandboxAccess.deniedReadPaths.contains(trimmed) {
            configManager.config.sandboxAccess.deniedReadPaths.append(trimmed)
        }
        input.newDeniedPathText = ""
    }

    private func pickDeniedPath() {
        let panel = NSOpenPanel()
        panel.title = "Block File, App, or Folder Inside Sandboxes"
        panel.message = "Selected item will be kernel-blocked from reading, executing, and writing inside macOS Sandboxes."
        panel.prompt = "Block Path"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        for url in panel.urls {
            let display = abbreviateHomePath(url.path)
            if !configManager.config.sandboxAccess.deniedReadPaths.contains(display) {
                configManager.config.sandboxAccess.deniedReadPaths.append(display)
            }
        }
    }

    private func addConfigPath() {
        let trimmed = input.newConfigPathText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !configManager.config.sandboxAccess.extraConfigPaths.contains(trimmed) {
            configManager.config.sandboxAccess.extraConfigPaths.append(trimmed)
        }
        input.newConfigPathText = ""
    }

    private func pickConfigFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose CLI Tool Config Folder (Read-Write)"
        panel.message = "Selected folder under your home directory will be mounted read-write and symlinked into sandboxed sessions."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        let resolved = url.resolvingSymlinksInPath().path
        let display = resolved.hasPrefix(home + "/")
            ? "~/" + String(resolved.dropFirst(home.count + 1))
            : resolved
        if !configManager.config.sandboxAccess.extraConfigPaths.contains(display) {
            configManager.config.sandboxAccess.extraConfigPaths.append(display)
        }
    }

    private func pickExtraFolder() {
        let panel = NSOpenPanel()
        panel.title = "Allow Read-Only Folder in macOS Sandbox"
        panel.prompt = "Allow Read-Only"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let realHome = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        let resolved = url.resolvingSymlinksInPath().path
        let display = resolved.hasPrefix(realHome + "/")
            ? "~" + resolved.dropFirst(realHome.count)
            : resolved
        if !configManager.config.sandboxAccess.extraReadPaths.contains(display) {
            configManager.config.sandboxAccess.extraReadPaths.append(display)
        }
    }
}

// MARK: - Shared Package Cache Tab

private struct PackageCacheSettingsTab: View {
    @ObservedObject var configManager: BooBoxConfigManager

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SettingsHeader(
                    title: "Shared Package Cache",
                    subtitle: "Reuse downloaded dependencies across isolated macOS Sandbox sessions so `pnpm`, `bun`, `uv`, and `cargo` stay instant without re-downloading."
                )

                SettingsCard(title: "Cache Policy") {
                    VStack(alignment: .leading, spacing: 12) {
                        SettingsToggleRow(
                            title: "Enable Shared Package Cache",
                            subtitle: "Applies to all new and resumed macOS Sandbox sessions. Private VMs remain air-gapped.",
                            isOn: $configManager.config.packageCache.enabled
                        )

                        if configManager.config.packageCache.enabled {
                            Divider()

                            VStack(alignment: .leading, spacing: 6) {
                                Picker("Access Mode", selection: $configManager.config.packageCache.accessMode) {
                                    ForEach(PackageCacheAccessMode.allCases) { mode in
                                        Text(mode.label).tag(mode)
                                    }
                                }
                                .pickerStyle(.segmented)

                                Text(configManager.config.packageCache.accessMode.summary)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }

                            Divider()

                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Cache Location")
                                        .font(.system(size: 11.5, weight: .medium))
                                    TextField("~/boo_box/cache", text: $configManager.config.packageCache.cacheDirectory)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 11.5, design: .monospaced))
                                }

                                VStack(alignment: .trailing, spacing: 4) {
                                    Text(configManager.formattedCacheSize)
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    HStack(spacing: 6) {
                                        Button("Reveal") {
                                            configManager.revealCacheInFinder()
                                        }
                                        .controlSize(.small)
                                        Button("Clear Cache", role: .destructive) {
                                            configManager.clearPackageCache()
                                        }
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }
                    }
                }

                if configManager.config.packageCache.enabled {
                    SettingsCard(title: "Cached Ecosystems") {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            CacheEcosystemToggle(
                                title: "pnpm",
                                envVar: "PNPM_STORE_DIR",
                                isOn: $configManager.config.packageCache.pnpm
                            )
                            CacheEcosystemToggle(
                                title: "npm",
                                envVar: "npm_config_cache",
                                isOn: $configManager.config.packageCache.npm
                            )
                            CacheEcosystemToggle(
                                title: "Bun",
                                envVar: "BUN_INSTALL_CACHE_DIR",
                                isOn: $configManager.config.packageCache.bun
                            )
                            CacheEcosystemToggle(
                                title: "uv (Python)",
                                envVar: "UV_CACHE_DIR",
                                isOn: $configManager.config.packageCache.uv
                            )
                            CacheEcosystemToggle(
                                title: "pip",
                                envVar: "PIP_CACHE_DIR",
                                isOn: $configManager.config.packageCache.pip
                            )
                            CacheEcosystemToggle(
                                title: "Cargo (Rust)",
                                envVar: "CARGO_HOME",
                                isOn: $configManager.config.packageCache.cargo
                            )
                        }
                    }
                }
            }
            .padding(22)
        }
        .onAppear {
            configManager.refreshCacheSize()
        }
    }
}

private struct CacheEcosystemToggle: View {
    let title: String
    let envVar: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Text(envVar)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
        .toggleStyle(.checkbox)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }
}

// MARK: - Themes Tab (Live Ghostty Theme Switcher)

private enum ThemeFilter: String, CaseIterable, Identifiable {
    case popular = "Popular"
    case all = "All"
    case dark = "Dark"
    case light = "Light"

    var id: String { rawValue }
}

@MainActor
private final class ThemeBrowserState: ObservableObject {
    @Published var searchText = ""
    @Published var filter: ThemeFilter = .popular
}

private struct ThemesSettingsTab: View {
    @ObservedObject var configManager: BooBoxConfigManager
    @StateObject private var browser = ThemeBrowserState()

    private var displayedThemes: [GhosttyThemeInfo] {
        let query = browser.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let all = configManager.availableThemes

        if !query.isEmpty {
            return all.filter { $0.name.lowercased().contains(query) }
        }

        switch browser.filter {
        case .popular:
            let byName = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
            return BooBoxConfigManager.popularThemeNames.compactMap { byName[$0] }
        case .all:
            return all
        case .dark:
            return all.filter { !$0.isLight }
        case .light:
            return all.filter { $0.isLight }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top bar: header + search + filter
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    SettingsHeader(
                        title: "Themes",
                        subtitle: "Powered by Ghostty (\(configManager.availableThemes.count) built-in themes). Changes apply live to every open terminal."
                    )
                    Spacer()
                    if let active = configManager.config.appearance.themeName {
                        Text(active)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(red: 0.25, green: 0.84, blue: 0.72))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(Color(red: 0.25, green: 0.84, blue: 0.72).opacity(0.14))
                            )
                    } else {
                        Text("Ghostty Default")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                        TextField("Search \(configManager.availableThemes.count) themes…", text: $browser.searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                        if !browser.searchText.isEmpty {
                            Button {
                                browser.searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )

                    Picker("", selection: $browser.filter) {
                        ForEach(ThemeFilter.allCases) { f in
                            Text(f.rawValue).tag(f)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 215)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider()

            // Theme preview cards
            ScrollView {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 10),
                        GridItem(.flexible(), spacing: 10),
                        GridItem(.flexible(), spacing: 10),
                    ],
                    spacing: 10
                ) {
                    if browser.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        DefaultThemeCard(isSelected: configManager.config.appearance.themeName == nil) {
                            configManager.config.appearance.themeName = nil
                        }
                    }

                    ForEach(displayedThemes) { theme in
                        ThemePreviewCard(
                            theme: theme,
                            isSelected: configManager.config.appearance.themeName == theme.name
                        ) {
                            configManager.config.appearance.themeName = theme.name
                        }
                    }
                }
                .padding(18)
            }

            Divider()

            // Typography & Opacity bar
            HStack(spacing: 20) {
                HStack(spacing: 8) {
                    Text("Font Size")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Stepper(
                        value: Binding(
                            get: { configManager.config.appearance.fontSize ?? 13.0 },
                            set: { configManager.config.appearance.fontSize = $0 }
                        ),
                        in: 10...24,
                        step: 1
                    ) {
                        Text(configManager.config.appearance.fontSize.map { "\(Int($0)) pt" } ?? "Default")
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(width: 52, alignment: .trailing)
                    }
                    if configManager.config.appearance.fontSize != nil {
                        Button("Auto") {
                            configManager.config.appearance.fontSize = nil
                        }
                        .controlSize(.mini)
                    }
                }

                Spacer()

                HStack(spacing: 8) {
                    Text("Opacity")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Slider(
                        value: $configManager.config.appearance.backgroundOpacity,
                        in: 0.75...1.0,
                        step: 0.05
                    )
                    .frame(width: 110)
                    Text("\(Int((configManager.config.appearance.backgroundOpacity * 100).rounded()))%")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .background(Color.primary.opacity(0.025))
        }
    }
}

private struct DefaultThemeCard: View {
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(red: 0.12, green: 0.13, blue: 0.17))
                        .frame(height: 54)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("~/.config/ghostty")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.82))
                        Text("inherit user config")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.45))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                }

                HStack {
                    Text("Ghostty Default")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(red: 0.25, green: 0.84, blue: 0.72))
                    }
                }
            }
            .padding(7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(isSelected ? 0.09 : 0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                isSelected ? Color(red: 0.25, green: 0.84, blue: 0.72) : Color.primary.opacity(0.08),
                                lineWidth: isSelected ? 1.5 : 0.5
                            )
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct ThemePreviewCard: View {
    let theme: GhosttyThemeInfo
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 7) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 4) {
                        Text("boo_box")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(theme.palette.last?.swiftUIColor ?? theme.foreground.swiftUIColor)
                        Text("%")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(theme.foreground.swiftUIColor.opacity(0.7))
                        Text("ls")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(theme.foreground.swiftUIColor)
                    }

                    HStack(spacing: 4) {
                        ForEach(Array(theme.palette.prefix(6).enumerated()), id: \.offset) { _, color in
                            Circle()
                                .fill(color.swiftUIColor)
                                .frame(width: 8, height: 8)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9)
                .padding(.vertical, 10)
                .frame(height: 54)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.background.swiftUIColor)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                        )
                )

                HStack(spacing: 4) {
                    Text(theme.name)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(red: 0.25, green: 0.84, blue: 0.72))
                    }
                }
            }
            .padding(7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(isSelected ? 0.09 : 0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                isSelected ? Color(red: 0.25, green: 0.84, blue: 0.72) : Color.primary.opacity(0.08),
                                lineWidth: isSelected ? 1.5 : 0.5
                            )
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Shared UI Helpers

struct SettingsHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }
}

struct SettingsToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.tertiary)

            VStack(alignment: .leading, spacing: 10) {
                content
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
                    )
            )
        }
    }
}

private struct CodeEditorBox: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $text)
                .font(.system(size: 11.5, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(4)
        }
        .frame(height: 88)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.055))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
                )
        )
    }
}

/// Simple wrapping horizontal flow layout for package/env chips.
struct FlowChipLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 480
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > maxWidth && x > 0 {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX
                y += lineHeight + spacing
                lineHeight = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
