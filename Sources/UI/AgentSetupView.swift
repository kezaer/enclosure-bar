import SwiftUI

struct AgentSetupView: View {
    var installer = AgentInstaller()
    var onContinue: (() -> Void)?
    var onDone: (() -> Void)?
    @State private var rows: [AgentInstallStatus] = []
    @State private var deselected = Set<AgentProvider>()
    @State private var copiedConfig = false
    @State private var command: URL?
    @State private var busy = true
    @State private var message: String?

    @Bindable private var preferences = Preferences.shared

    private var onboarding: Bool { onContinue != nil }

    private func canInstall(_ row: AgentInstallStatus) -> Bool {
        row.detected && row.issue == nil && !row.complete()
    }

    private var selected: Set<AgentProvider> {
        Set(rows.filter(canInstall).map(\.provider)).subtracting(deselected)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !onboarding {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Allow agents to control Enclosure Bar").font(.callout)
                        Text("Coding agents can hide and restore menu bar icons while they test an app")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle("Allow agents to control Enclosure Bar", isOn: $preferences.allowAgents)
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                        // Agents without MCP tools use the command, so it comes with the switch.
                        .onChange(of: preferences.allowAgents) { if preferences.allowAgents { installCommand() } }
                }
            }
            if onboarding || preferences.allowAgents {
                if !onboarding { Divider() }
                connect
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack {
                Spacer()
                if let onContinue { Button("Skip", action: onContinue).keyboardShortcut(.cancelAction) }
                if (onboarding || preferences.allowAgents) && rows.contains(where: canInstall) {
                    Button("Install for \(selected.count)") { change(.install, selected, finish: onboarding) }
                        .buttonStyle(.borderedProminent)
                        .disabled(selected.isEmpty)
                }
                if let onDone { Button("Done", action: onDone).keyboardShortcut(.defaultAction) }
            }
        }
        .disabled(busy)
        .task {
            busy = true
            await reload()
            if !Task.isCancelled { busy = false }
            // Agents connected before the command came with them get it now.
            if !onboarding, preferences.allowAgents, rows.contains(where: \.hasInstall) { installCommand() }
        }
    }

    /// The skill and MCP tools for each agent app, and the command.
    private var connect: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Connect your agents")
                    .font(onboarding ? .title2.weight(.semibold) : .headline)
                Text("Installs the Enclosure Bar skill for menu bar tests and its MCP tools in each agent app.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if rows.isEmpty {
                ProgressView("Checking providers…").frame(maxWidth: .infinity, minHeight: 160)
            } else {
                let cards = rows.map { AnyView(card($0)) } + [AnyView(otherAppsCard)]
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                    ForEach(Array(stride(from: 0, to: cards.count, by: 2)), id: \.self) { i in
                        GridRow {
                            cards[i]
                            if i + 1 < cards.count { cards[i + 1] } else { Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]) }
                        }
                    }
                }
            }
        }
    }

    /// For agent apps without a card: what to tell them, ready to paste.
    private var otherAppsCard: some View {
        CardFrame(title: "Other agent apps", icon: Image(systemName: "ellipsis.circle"),
                  caption: "Copies setup steps to paste into an agent app that isn’t listed: the MCP settings and where the skill is") {
            Text(copiedConfig ? "Copied. Paste it into the app" : "Setup steps for any agent app").font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 2)
            Button("Copy Steps") { copyInstructions() }
        }
        .help("Copies the MCP server configuration and where to find the skill, for an agent app not listed here")
    }

    private func card(_ row: AgentInstallStatus) -> some View {
        let p = row.provider
        let selectable = canInstall(row)
        return CardFrame(title: p.name, icon: Self.icon(p),
                         caption: p == .agents ? "The skill for other agents that read skills from ~/.agents/skills" : nil, accessory: {
            if selectable {
                Toggle("Select \(p.name)", isOn: Binding(get: { selected.contains(p) }, set: {
                    if $0 { deselected.remove(p) } else { deselected.insert(p) }
                })).labelsHidden().toggleStyle(.checkbox)
            }
        }) {
            Text(row.label).font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 2)
            if !row.complete() {
                Button(row.needsUpdate ? "Update" : "Install") { change(.install, [p]) }
                    .disabled(!selectable)
            }
            if row.hasInstall { Button("Remove") { change(.remove, [p]) } }
            if let issue = row.issue { Button("Details") { message = "\(p.name): \(issue)" } }
        }
        .opacity(row.detected || row.hasInstall ? 1 : 0.55)
    }

    /// The agent app's own mark, drawn in the text color like a symbol.
    static func icon(_ p: AgentProvider) -> Image {
        guard p != .agents,
              let url = AgentTools.appBundle.resourceURL?.appendingPathComponent("agent-icons/\(p.rawValue).svg"),
              let image = NSImage(contentsOf: url) else { return Image(systemName: "folder") }
        image.isTemplate = true
        return Image(nsImage: image)
    }

    private func reload() async {
        let (fresh, link) = await Task.detached { [installer] in
            (AgentProvider.allCases.map { installer.status($0) }, installer.installedCommand)
        }.value
        guard !Task.isCancelled else { return }
        rows = fresh
        command = link
    }

    private func installCommand() {
        guard command == nil else { return }
        perform { [installer] in try installer.installCommand() }
    }

    private func change(_ action: AgentInstallAction, _ providers: Set<AgentProvider>, finish: Bool = false) {
        perform(finish: finish) { [installer] in
            var errors: [String] = []
            // Agents without MCP tools use the command, so installing adds it too.
            if action == .install {
                do { try installer.installCommand() } catch { errors.append("enclosure-bar command: \(error.localizedDescription)") }
            }
            for p in AgentProvider.allCases where providers.contains(p) {
                do { try installer.apply(action, to: p, mcp: true) }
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

    private func copyInstructions() {
        do {
            let config = ["mcpServers": ["enclosure-bar": ["command": installer.executable.path, "args": ["mcp"]] as JSONObject]]
            let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .withoutEscapingSlashes])
            let text = """
            Set up Enclosure Bar for menu bar app tests:

            1. Add this MCP server to the agent app's MCP configuration:

            \(String(decoding: data, as: UTF8.self))

            2. Install the skill that explains when and how to use it: copy
               \(installer.skillResource.path)
               into the agent's skills folder as enclosure-bar/SKILL.md.

            Without MCP, agents can run \(command?.path ?? installer.executable.path) ctl --help.
            """
            NSPasteboard.general.clearContents()
            copiedConfig = NSPasteboard.general.setString(text, forType: .string)
        } catch { message = error.localizedDescription }
    }
}

/// One tile in the agents grid: an icon and title, then a status line with buttons.
private struct CardFrame<Accessory: View, Status: View>: View {
    let title: String
    let icon: Image
    var caption: String?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var status: Status

    init(title: String, icon: Image, caption: String? = nil, @ViewBuilder accessory: () -> Accessory = { EmptyView() },
         @ViewBuilder status: () -> Status) {
        self.title = title
        self.icon = icon
        self.caption = caption
        self.accessory = accessory()
        self.status = status()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                icon.resizable().scaledToFit().frame(width: 15, height: 15)
                    .foregroundStyle(.secondary).accessibilityHidden(true)
                Text(title).font(.headline)
                Spacer()
                accessory
            }
            if let caption {
                Text(caption).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // A card without a button keeps the height of the ones with one.
            HStack(spacing: 5) { status }.controlSize(.small).frame(minHeight: 22)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }
}
