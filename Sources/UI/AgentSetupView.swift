import SwiftUI

struct AgentSetupView: View {
    var installer = AgentInstaller()
    var onContinue: (() -> Void)?
    var onDone: (() -> Void)?
    @State private var rows: [AgentInstallStatus] = []
    @State private var deselected = Set<AgentProvider>()
    @State private var includeMCP = true
    @State private var copiedConfig = false
    @State private var command: URL?
    @State private var busy = true
    @State private var message: String?

    private var onboarding: Bool { onContinue != nil }

    private func canInstall(_ row: AgentInstallStatus) -> Bool {
        row.detected && row.issue == nil && !row.complete(includeMCP: includeMCP)
    }

    private var selected: Set<AgentProvider> {
        Set(rows.filter(canInstall).map(\.provider)).subtracting(deselected)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Connect your agents")
                    .font(.title2.weight(.semibold))
                Text("Install the Enclosure Bar skill for menu bar tests. Add MCP tools to control the app directly from your agent.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Toggle("Also add MCP tools", isOn: $includeMCP).toggleStyle(.checkbox)
                Spacer()
                Button(copiedConfig ? "MCP config copied" : "Other agent apps…") { copyConfig() }
                    .buttonStyle(.link)
                    .controlSize(.small)
                    .help("Copy the MCP stdio configuration for another agent app")
            }

            if rows.isEmpty {
                ProgressView("Checking providers…").frame(maxWidth: .infinity, minHeight: 160)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                    ForEach(Array(stride(from: 0, to: rows.count, by: 2)), id: \.self) { i in
                        GridRow {
                            card(rows[i])
                            if i + 1 < rows.count { card(rows[i + 1]) }
                        }
                    }
                }
            }

            HStack {
                if let command {
                    Label("Command installed", systemImage: "checkmark.circle")
                    Text(command.path.replacingOccurrences(of: installer.home.path + "/", with: "~/"))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                } else {
                    Button("Install enclosure-bar command") { perform { try installer.installCommand() } }
                }
            }

            if !onboarding {
                Divider()
                Toggle("Allow agents to control Enclosure Bar", isOn: Bindable(Preferences.shared).allowAgents)
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack {
                Spacer()
                if let onContinue { Button("Skip", action: onContinue).keyboardShortcut(.cancelAction) }
                if rows.contains(where: canInstall) {
                    Button("Install for \(selected.count)") { change(.install, selected, finish: onboarding) }
                        .buttonStyle(.borderedProminent)
                        .disabled(selected.isEmpty)
                }
                if let onDone { Button("Done", action: onDone).keyboardShortcut(.defaultAction) }
            }
        }
        .disabled(busy)
        .task(id: includeMCP) {
            busy = true
            await reload()
            if !Task.isCancelled { busy = false }
        }
    }

    private func card(_ row: AgentInstallStatus) -> some View {
        let p = row.provider
        let selectable = canInstall(row)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: symbol(p)).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(p.name).font(.headline)
                Spacer()
                if selectable {
                    Toggle("Select \(p.name)", isOn: Binding(get: { selected.contains(p) }, set: {
                        if $0 { deselected.remove(p) } else { deselected.insert(p) }
                    })).labelsHidden().toggleStyle(.checkbox)
                }
            }
            HStack(spacing: 5) {
                Text(row.label).font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 2)
                if !row.complete(includeMCP: includeMCP) {
                    Button(row.needsUpdate ? "Update" : "Install") { change(.install, [p]) }
                        .disabled(!selectable)
                }
                if row.hasInstall { Button("Remove") { change(.remove, [p]) } }
                if let issue = row.issue { Button("Details") { message = "\(p.name): \(issue)" } }
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
        .opacity(row.detected || row.hasInstall ? 1 : 0.55)
    }

    private func symbol(_ p: AgentProvider) -> String {
        switch p {
        case .claude: "asterisk"
        case .codex: "terminal"
        case .cursor: "cursorarrow"
        case .gemini: "sparkles"
        case .agents: "folder"
        }
    }

    private func reload() async {
        let (fresh, link) = await Task.detached { [installer, includeMCP] in
            (AgentProvider.allCases.map { installer.status($0, includeMCP: includeMCP) }, installer.installedCommand)
        }.value
        guard !Task.isCancelled else { return }
        rows = fresh
        command = link
    }

    private func change(_ action: AgentInstallAction, _ providers: Set<AgentProvider>, finish: Bool = false) {
        perform(finish: finish) { [installer, includeMCP] in
            var errors: [String] = []
            for p in AgentProvider.allCases where providers.contains(p) {
                do { try installer.apply(action, to: p, mcp: action == .remove || includeMCP) }
                catch { errors.append("\(p.name): \(error.localizedDescription)") }
            }
            if !errors.isEmpty { throw BarError(errors.joined(separator: "\n")) }
        }
    }

    private func perform(finish: Bool = false, _ work: @escaping @Sendable () throws -> Void) {
        busy = true
        message = nil
        Task {
            do { try await Task.detached(operation: work).value }
            catch { message = error.localizedDescription }
            await reload()
            busy = false
            if finish && message == nil { onContinue?() }
        }
    }

    private func copyConfig() {
        do {
            let config = ["mcpServers": ["enclosure-bar": ["command": installer.executable.path, "args": ["mcp"]] as JSONObject]]
            let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .withoutEscapingSlashes])
            NSPasteboard.general.clearContents()
            copiedConfig = NSPasteboard.general.setString(String(decoding: data, as: UTF8.self), forType: .string)
        } catch { message = error.localizedDescription }
    }
}
