import AppKit
import SwiftUI

@MainActor
private final class CredentialOnboardingUIState: ObservableObject {
    @Published var showImportSheet = false
}

struct MainWorkspaceView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var updateManager = UpdateManager.shared
    @ObservedObject private var configManager = BooBoxConfigManager.shared
    @StateObject private var onboardingUI = CredentialOnboardingUIState()

    var body: some View {
        HStack(spacing: 0) {
            if store.sidebarVisible && store.sidebarPosition == .left {
                SidebarView(store: store)
                    .frame(width: store.sidebarWidth)
                SidebarResizeHandle(store: store, position: .left)
            }

            // Fixed structural slot so toggling/flipping the sidebar never
            // dismantles or flickers any live Ghostty Metal surface.
            terminalColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if store.sidebarVisible && store.sidebarPosition == .right {
                SidebarResizeHandle(store: store, position: .right)
                SidebarView(store: store)
                    .frame(width: store.sidebarWidth)
            }
        }
        .background(Color(nsColor: store.themeBackground))
        .ignoresSafeArea(.all, edges: .top)
        .frame(minWidth: 780, minHeight: 500)
        .overlay {
            if store.isCommandPaletteOpen {
                CommandPaletteOverlay(store: store)
            }
        }
        .sheet(item: $store.configuringTarget) { target in
            SandboxConfigSheet(store: store, target: target)
        }
        .sheet(isPresented: $onboardingUI.showImportSheet) {
            HostCredentialImportSheet()
        }
    }
    private var needsTrafficLightPadding: Bool {
        !store.sidebarVisible || store.sidebarPosition == .right
    }

    private var terminalColumn: some View {
        let activeSession = store.selectedSession
        let isRaw = activeSession?.mode.isRawHost == true

        return VStack(spacing: 0) {
            if let session = activeSession {
                SessionHeaderBar(
                    store: store,
                    session: session,
                    leadingTrafficLightClearance: needsTrafficLightPadding
                )
            } else {
                EmptyHeaderBar(
                    store: store,
                    leadingTrafficLightClearance: needsTrafficLightPadding
                )
            }

            if updateManager.shouldShowBanner, case .available(let update) = updateManager.state {
                UpdateAvailableBanner(update: update, updateManager: updateManager)
            } else if case .downloading(let progress, let version) = updateManager.state {
                UpdateProgressBanner(text: "Downloading boo_box \(version) (\(Int(progress * 100))%)…")
            } else if case .installing(let message) = updateManager.state {
                UpdateProgressBanner(text: message)
            }

            if let session = activeSession, let alert = session.pendingProxyAlert {
                ProxyAlertBanner(store: store, session: session, alert: alert)
            }

            if configManager.config.secretsNetwork.proxyEnabled
                && configManager.config.secretsNetwork.secrets.isEmpty
                && !configManager.config.secretsNetwork.hasCompletedCredentialOnboarding {
                CredentialOnboardingBanner(
                    onImport: { onboardingUI.showImportSheet = true },
                    onDismiss: {
                        configManager.config.secretsNetwork.hasCompletedCredentialOnboarding = true
                    }
                )
            }

            ZStack(alignment: .topTrailing) {
                TerminalStageRepresentable(stageView: store.stageView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(activeSession == nil ? 0 : 1)
                    .allowsHitTesting(activeSession != nil)

                if activeSession != nil && store.isTerminalSearchOpen {
                    TerminalSearchBar(store: store)
                        .padding(.top, 10)
                        .padding(.trailing, 14)
                }

                if activeSession == nil {
                    EmptyWorkspaceView(store: store)
                }
            }
        }
        .overlay {
            if isRaw {
                Rectangle()
                    .strokeBorder(Color(red: 1.0, green: 0.34, blue: 0.32).opacity(0.65), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct UpdateAvailableBanner: View {
    let update: AvailableUpdate
    @ObservedObject var updateManager: UpdateManager

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color.accentColor)
            Text("boo_box \(update.version) is available from \(updateManager.repoSlug)")
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
            Spacer()
            Button("Notes") {
                NSWorkspace.shared.open(update.htmlURL)
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11))
            Button(update.installButtonTitle) {
                updateManager.installAvailableUpdate()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
            Button {
                updateManager.dismissBanner(for: update.version)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss until next launch")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.10))
        .overlay(alignment: .bottom) {
            Divider().opacity(0.4)
        }
    }
}

private struct CredentialOnboardingBanner: View {
    let onImport: () -> Void
    let onDismiss: () -> Void
    private let mintAccent = Color(red: 0.25, green: 0.84, blue: 0.72)

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 12))
                .foregroundStyle(mintAccent)
            Text("Pull existing Mac credentials (LLM keys, GitHub, npm, Vercel…) into boo_box's secure sidecar so every sandbox starts logged in with zero real keys.")
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
            Spacer()
            Button("Import from Mac…") { onImport() }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss (always available in Settings → Secrets & Network)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(mintAccent.opacity(0.10))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(mintAccent.opacity(0.22))
                .frame(height: 0.5)
        }
    }
}

private struct UpdateProgressBanner: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.mini)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.08))
        .overlay(alignment: .bottom) {
            Divider().opacity(0.4)
        }
    }
}

private struct ProxyAlertBanner: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var session: TerminalSession
    let alert: ProxyAuditEventItem

    private var isLeak: Bool {
        alert.decision == "leak_blocked"
    }

    private var isOffline: Bool {
        alert.reason.lowercased().contains("offline")
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isLeak ? "exclamationmark.shield.fill" : "hand.raised.fill")
                .font(.system(size: 12))
                .foregroundStyle(isLeak ? Color.red : Color.orange)

            if isLeak {
                Text("Blocked secret exfiltration → \(alert.host) (\(alert.reason))")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.red)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("Blocked \(alert.host) — \(alert.reason)")
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            if isLeak {
                Button("Inspect") {
                    SettingsNavState.shared.selectedTab = .secretsNetwork
                    store.openSettings()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.mini)
            } else if isOffline {
                Button("Configure") {
                    store.openSandboxConfig(for: session.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            } else {
                Button("Allow (this tab)") {
                    store.allowBlockedDomainForSession(alert.host, sessionID: session.id)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)

                Button("Allow globally") {
                    store.allowBlockedDomainGlobally(alert.host, sessionID: session.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            Button {
                store.dismissProxyAlert(for: session.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background((isLeak ? Color.red : Color.orange).opacity(isLeak ? 0.16 : 0.11))
        .overlay(alignment: .bottom) {
            Divider().opacity(0.4)
        }
    }
}

private struct TerminalSearchBar: View {
    @ObservedObject var store: SessionStore

    private var matchLabel: String {
        let q = store.terminalSearchQuery
        guard !q.isEmpty else { return "" }
        guard let total = store.terminalSearchTotal else { return "" }
        if total == 0 { return "0/0" }
        if let sel = store.terminalSearchSelected {
            return "\(sel + 1)/\(total)"
        }
        return "\(total)"
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            TerminalFindTextField(
                text: Binding(
                    get: { store.terminalSearchQuery },
                    set: { store.updateTerminalSearchQuery($0) }
                ),
                focusToken: store.terminalSearchFocusToken,
                placeholder: "Find in terminal…",
                onNext: { store.navigateTerminalSearch(next: true) },
                onPrevious: { store.navigateTerminalSearch(next: false) },
                onClose: { store.closeTerminalSearch() }
            )
            .frame(width: 190, height: 20)

            if !matchLabel.isEmpty {
                Text(matchLabel)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(store.terminalSearchTotal == 0 ? Color.red.opacity(0.85) : Color.secondary)
                    .fixedSize()
            }

            Divider()
                .frame(height: 14)
                .opacity(0.4)

            Button {
                store.navigateTerminalSearch(next: false)
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 10.5, weight: .semibold))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Previous Match (⇧⌘G)")

            Button {
                store.navigateTerminalSearch(next: true)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10.5, weight: .semibold))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Next Match (⌘G)")

            Button {
                store.closeTerminalSearch()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Close Find (Esc)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThickMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.28), radius: 12, y: 4)
    }
}

private struct TerminalFindTextField: NSViewRepresentable {
    @Binding var text: String
    let focusToken: Int
    let placeholder: String
    let onNext: () -> Void
    let onPrevious: () -> Void
    let onClose: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> FindAutoFocusField {
        let field = FindAutoFocusField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 12.5)
        field.placeholderString = placeholder
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        field.stringValue = text
        return field
    }

    func updateNSView(_ nsView: FindAutoFocusField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if nsView.lastFocusToken != focusToken {
            nsView.lastFocusToken = focusToken
            nsView.claimFocus(selectAll: true)
        }
    }

    final class FindAutoFocusField: NSTextField {
        var lastFocusToken: Int = -1

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            claimFocus(selectAll: true)
        }

        func claimFocus(selectAll: Bool) {
            guard let win = window else { return }
            DispatchQueue.main.async { [weak self, weak win] in
                guard let self, let win else { return }
                win.makeFirstResponder(self)
                if selectAll, let editor = self.currentEditor() {
                    editor.selectAll(nil)
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: TerminalFindTextField

        init(parent: TerminalFindTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                if NSEvent.modifierFlags.contains(.shift) {
                    parent.onPrevious()
                } else {
                    parent.onNext()
                }
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onClose()
                return true
            default:
                return false
            }
        }
    }
}

private struct EmptyHeaderBar: View {
    @ObservedObject var store: SessionStore
    let leadingTrafficLightClearance: Bool

    var body: some View {
        ZStack {
            WindowDragArea()
            HStack(spacing: 8) {
                if leadingTrafficLightClearance {
                    Spacer().frame(width: 68)
                }
                if !store.sidebarVisible {
                    ChromeIconButton(
                        systemName: store.sidebarPosition == .left ? "sidebar.left" : "sidebar.right",
                        helpText: "Show Sidebar (⌘B)",
                        size: 12.5
                    ) {
                        store.toggleSidebarVisibility()
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 12)
        }
        .frame(height: 38)
    }
}

private struct EmptyWorkspaceView: View {
    @ObservedObject var store: SessionStore

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "terminal")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)

            Text("No open sessions")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                SoftPillButton(
                    title: "New Session",
                    systemName: "plus",
                    shortcut: "⌘T",
                    tint: Color.primary.opacity(0.9),
                    hoverTint: .primary,
                    baseFill: Color.primary.opacity(0.08),
                    hoverFill: Color.primary.opacity(0.14),
                    helpText: "New Sandboxed Session (⌘T)"
                ) {
                    store.newSession(mode: .sandbox)
                }
                .frame(width: 165)

                SoftPillButton(
                    title: "Open Folder…",
                    systemName: "folder.badge.plus",
                    shortcut: "⇧⌘O",
                    tint: Color(red: 0.25, green: 0.84, blue: 0.72),
                    hoverTint: Color(red: 0.25, green: 0.84, blue: 0.72),
                    baseFill: Color(red: 0.25, green: 0.84, blue: 0.72).opacity(0.10),
                    hoverFill: Color(red: 0.25, green: 0.84, blue: 0.72).opacity(0.18),
                    helpText: "Choose a host folder to open in an isolated sandbox (⇧⌘O)"
                ) {
                    store.openProjectFolderPicker()
                }
                .frame(width: 175)
            }

            Text("⌘T new session · ⇧⌘O open folder · ⇧⌘N private VM · ⌥⌘T host shell")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
private final class HeaderRenameState: ObservableObject {
    @Published var isEditing = false
    @Published var isHoveringTitle = false
    @Published var draftName = ""
}

private struct SessionHeaderBar: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var session: TerminalSession
    let leadingTrafficLightClearance: Bool
    @StateObject private var renameState = HeaderRenameState()
    @FocusState private var headerRenameFocused: Bool

    var body: some View {
        if session.mode.isRawHost {
            rawHostHeader
        } else {
            sandboxHeader
        }
    }

    // MARK: - Refined Sandbox Header (Unified with Titlebar)

    private var sandboxHeader: some View {
        ZStack {
            WindowDragArea()

            HStack(spacing: 8) {
                if leadingTrafficLightClearance {
                    Spacer().frame(width: 68)
                }

                if !store.sidebarVisible {
                    ChromeIconButton(
                        systemName: store.sidebarPosition == .left ? "sidebar.left" : "sidebar.right",
                        helpText: "Show Sidebar (⌘B)",
                        size: 12.5
                    ) {
                        store.toggleSidebarVisibility()
                    }
                }

                HStack(spacing: 6) {
                    Circle()
                        .fill(vmStatusColor)
                        .frame(width: 7, height: 7)

                    if renameState.isEditing {
                        TextField("Rename session…", text: $renameState.draftName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .frame(minWidth: 110, maxWidth: 220)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Color.primary.opacity(0.10))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1)
                                    )
                            )
                            .focused($headerRenameFocused)
                            .onSubmit {
                                store.renameSession(session.id, to: renameState.draftName)
                                renameState.isEditing = false
                            }
                            .onExitCommand {
                                renameState.isEditing = false
                                store.refocusActiveTerminal()
                            }
                            .onAppear {
                                renameState.draftName = session.customTitle ?? session.displayTitle
                                headerRenameFocused = true
                            }
                    } else {
                        Button {
                            renameState.draftName = session.customTitle ?? session.displayTitle
                            renameState.isEditing = true
                        } label: {
                            HStack(spacing: 4) {
                                Text(session.displayTitle)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Color.primary.opacity(0.9))
                                    .lineLimit(1)
                                Image(systemName: "pencil")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .opacity(renameState.isHoveringTitle ? 0.85 : 0.28)
                            }
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(renameState.isHoveringTitle ? Color.primary.opacity(0.08) : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            withAnimation(.easeOut(duration: 0.10)) {
                                renameState.isHoveringTitle = hovering
                            }
                        }
                        .help("Click to rename session (⇧⌘E)")
                    }
                    if let pwd = session.displayPwd {
                        Text("—")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.primary.opacity(0.22))

                        Text(pwd)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Color.primary.opacity(0.42))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Text(vmPillText)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(vmStatusColor.opacity(0.9))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(vmStatusColor.opacity(0.11))
                        )
                        .help(vmTooltip)

                    if session.mode.isLinuxVM && !session.forwardedVMPorts.isEmpty {
                        vmForwardedPortsBar(session.forwardedVMPorts)
                    }
                }

                Spacer(minLength: 8)


                if session.paneCount > 1 {
                    Text("\(session.paneCount) panes")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }

                paneToolbarButtons
            }
            .padding(.horizontal, 12)
        }
        .frame(height: 38)
        .background(Color(nsColor: store.themeBackground))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.07))
                .frame(height: 0.5)
        }
    }

    // MARK: - Modern Unmistakable Raw Host Warning Header

    private var rawHostHeader: some View {
        ZStack {
            WindowDragArea()

            HStack(spacing: 8) {
                if leadingTrafficLightClearance {
                    Spacer().frame(width: 68)
                }

                if !store.sidebarVisible {
                    ChromeIconButton(
                        systemName: store.sidebarPosition == .left ? "sidebar.left" : "sidebar.right",
                        helpText: "Show Sidebar (⌘B)",
                        tint: Color(red: 1.0, green: 0.45, blue: 0.42),
                        activeTint: Color(red: 1.0, green: 0.55, blue: 0.52),
                        size: 12.5
                    ) {
                        store.toggleSidebarVisibility()
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text("HOST SHELL · UNSANDBOXED")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .tracking(0.6)
                }
                .foregroundStyle(Color(red: 1.0, green: 0.48, blue: 0.45))
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(
                    Capsule()
                        .fill(Color.red.opacity(0.18))
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.red.opacity(0.32), lineWidth: 0.5)
                        )
                )

                Text("Full macOS access")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color(red: 1.0, green: 0.65, blue: 0.62).opacity(0.78))
                    .lineLimit(1)

                Spacer(minLength: 8)

                SoftPillButton(
                    title: "New Session",
                    systemName: "plus",
                    tint: Color.primary.opacity(0.85),
                    hoverTint: .primary,
                    baseFill: Color.primary.opacity(0.08),
                    hoverFill: Color.primary.opacity(0.14),
                    helpText: "Open a Sandboxed Session (⌘T)"
                ) {
                    store.newSession(mode: .sandbox)
                }
                .scaleEffect(0.90)

                paneToolbarButtons
            }
            .padding(.horizontal, 12)
        }
        .frame(height: 38)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.42, green: 0.09, blue: 0.10).opacity(0.55),
                    Color(red: 0.30, green: 0.06, blue: 0.08).opacity(0.38),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .background(Color(nsColor: store.themeBackground))
        )
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(red: 1.0, green: 0.34, blue: 0.32).opacity(0.38))
                .frame(height: 0.75)
        }
    }

    private var vmStatusColor: Color {
        if session.mode == .sandbox {
            return Color(red: 0.25, green: 0.84, blue: 0.72)
        }
        switch session.vmState {
        case .booting, .provisioning: return Color.orange
        case .failed: return Color.red
        default: return Color(red: 0.38, green: 0.72, blue: 1.0)
        }
    }

    private var vmPillText: String {
        if session.mode == .sandbox {
            if let sb = session.macSandbox {
                let prefix = sb.isOverlay ? "overlay" : "sandbox"
                return "\(prefix) · \(sb.shortID)"
            }
            return "sandbox"
        }
        switch session.vmState {
        case .booting: return "booting…"
        case .provisioning: return "installing…"
        case .failed: return "vm error"
        default:
            if session.wasWarmPooled {
                return "private vm · warm"
            }
            if let ms = session.bootTimeMs {
                return "private vm · \(Int(ms.rounded()))ms"
            }
            return "private vm"
        }
    }

    private var vmTooltip: String {
        if session.mode == .sandbox, let sb = session.macSandbox {
            if sb.isOverlay {
                return "Instant CoW Overlay (Seatbelt + O_RDONLY host lower) — edits stay isolated in ~/boo_box/sessions/\(sb.shortID)/.overlay/; source folder is never modified"
            }
            return "macOS kernel sandbox (Seatbelt) — files persist in \(sb.shortDisplayPath); real $HOME & outside writes blocked"
        }
        switch session.vmState {
        case .provisioning: return "Running Private VM startup script (/var/log/boobox-setup.log)"
        case .failed(let msg): return "VM error: \(msg)"
        default: return "Private Linux microVM (Virtualization.framework) — zero Mac access, wiped on close"
        }
    }

    @ViewBuilder
    private func vmForwardedPortsBar(_ ports: [VMForwardedPort]) -> some View {
        let blueAccent = Color(red: 0.38, green: 0.72, blue: 1.0)
        if ports.count <= 2 {
            ForEach(ports) { fwd in
                Button {
                    if let url = URL(string: fwd.localURLString) {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("\(fwd.guestPort)→:\(fwd.hostPort)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 8.5, weight: .semibold))
                    }
                    .foregroundStyle(blueAccent)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(blueAccent.opacity(0.12))
                            .overlay(Capsule().strokeBorder(blueAccent.opacity(0.28), lineWidth: 0.5))
                    )
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Open \(fwd.localURLString) in Browser") {
                        if let url = URL(string: fwd.localURLString) { NSWorkspace.shared.open(url) }
                    }
                    Button("Copy Local URL") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(fwd.localURLString, forType: .string)
                    }
                }
                .help("VM port \(fwd.guestPort) forwarded over vsock → \(fwd.localURLString) (click to open in browser)")
            }
        } else {
            let first = ports[0]
            Button {
                if let url = URL(string: first.localURLString) {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                HStack(spacing: 3) {
                    Text("\(first.guestPort)→:\(first.hostPort)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 8.5, weight: .semibold))
                }
                .foregroundStyle(blueAccent)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(blueAccent.opacity(0.12))
                        .overlay(Capsule().strokeBorder(blueAccent.opacity(0.28), lineWidth: 0.5))
                )
            }
            .buttonStyle(.plain)
            .help("VM port \(first.guestPort) forwarded over vsock → \(first.localURLString)")

            Menu {
                ForEach(ports) { fwd in
                    Button("Port \(fwd.guestPort) → \(fwd.localURLString)") {
                        if let url = URL(string: fwd.localURLString) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            } label: {
                Text("+\(ports.count - 1) ports ▾")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(blueAccent)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(blueAccent.opacity(0.12)))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("All forwarded Private VM ports")
        }
    }

    private var paneToolbarButtons: some View {
        HStack(spacing: 4) {
            if !session.mode.isRawHost {
                let badge = session.overrides.shortBadge(isLinuxVM: session.mode.isLinuxVM)
                let accent = session.mode.isLinuxVM
                    ? Color(red: 0.38, green: 0.72, blue: 1.0)
                    : Color(red: 0.25, green: 0.84, blue: 0.72)
                Button {
                    store.openSandboxConfig(for: session.id)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .medium))
                        if let badge {
                            Text(badge)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        }
                    }
                    .foregroundStyle(badge != nil ? accent : Color.secondary)
                    .padding(.horizontal, badge != nil ? 7 : 5)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(badge != nil ? accent.opacity(0.13) : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("Configure This Sandbox… (⌥⌘,)")
            }

            if session.macSandbox != nil {
                ChromeIconButton(
                    systemName: "folder",
                    helpText: "Reveal Session Folder in Finder",
                    size: 11.5
                ) {
                    store.revealSessionInFinder(session.id)
                }
            }

            if session.mode.isLinuxVM {
                ChromeIconButton(
                    systemName: "arrow.counterclockwise",
                    helpText: "Reset Private VM to Clean State (⇧⌘K)",
                    size: 11.5
                ) {
                    store.resetSessionVM(session.id)
                }
            }

            ChromeIconButton(
                systemName: "rectangle.split.2x1",
                helpText: "Split Right (⌘D)",
                size: 12
            ) {
                store.splitFocusedPane(direction: .right)
            }

            ChromeIconButton(
                systemName: "rectangle.split.1x2",
                helpText: "Split Down (⇧⌘D)",
                size: 12
            ) {
                store.splitFocusedPane(direction: .down)
            }
        }
    }
}

@MainActor
private final class ResizeDragState: ObservableObject {
    @Published var isHovering = false
    var dragStartWidth: CGFloat?
}

private struct SidebarResizeHandle: View {
    @ObservedObject var store: SessionStore
    let position: SidebarPosition

    @StateObject private var dragState = ResizeDragState()

    var body: some View {
        ZStack {
            Rectangle()
                .fill(dragState.isHovering ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08))
                .frame(width: dragState.isHovering ? 1.5 : 0.5)
        }
        .frame(width: 5)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                dragState.isHovering = hovering
            }
            if hovering {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragState.dragStartWidth == nil {
                        dragState.dragStartWidth = store.sidebarWidth
                    }
                    let base = dragState.dragStartWidth ?? store.sidebarWidth
                    let delta = position == .left ? value.translation.width : -value.translation.width
                    store.sidebarWidth = min(
                        max(base + delta, SessionStore.minSidebarWidth),
                        SessionStore.maxSidebarWidth
                    )
                }
                .onEnded { _ in
                    dragState.dragStartWidth = nil
                }
        )
    }
}
