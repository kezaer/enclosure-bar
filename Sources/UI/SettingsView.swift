import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings section", selection: $model.showsAgents) {
                Text("Menu Bar").tag(false)
                Text("Agents").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 210)
            .padding(.top, 12)

            if model.showsAgents {
                AgentSetupView(onDone: { model.finish() })
                    .padding(UILayout.Settings.horizontalPadding)
                    .frame(width: UILayout.Settings.minWidth)
            } else {
                menuBarSettings
            }
        }
        .fixedSize(horizontal: true, vertical: true)
    }

    private var menuBarSettings: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                RowCard(model: model, row: .shown,
                        title: "Menu Bar", subtitle: "Always visible", symbol: "menubar.rectangle")
                RowCard(model: model, row: .hidden,
                        title: "Enclosure Bar", subtitle: "Click an empty spot in the menu bar or press ⌥Space",
                        symbol: "capsule.on.rectangle")
            }
            .padding(UILayout.Settings.horizontalPadding)

            Divider()
            OptionsSection(model: model)
                .padding(.horizontal, UILayout.Settings.horizontalPadding)
                .padding(.vertical, UILayout.Settings.sectionVerticalPadding)
            Divider()
            Footer(model: model)
                .padding(.horizontal, UILayout.Settings.horizontalPadding)
                .padding(.vertical, UILayout.Settings.sectionVerticalPadding)
        }
        .frame(minWidth: UILayout.Settings.minWidth, maxWidth: model.maxWidth)
        .fixedSize(horizontal: true, vertical: false)
        .coordinateSpace(.settings)
        .overlay(alignment: .topLeading) { DragOverlay(model: model) }
        .onExitCommand {
            if model.drag != nil { model.cancelDrag() }
            else { model.finish() }
        }
    }
}

private struct RowCard: View {
    let model: SettingsModel
    let row: Row
    let title: String
    let subtitle: String
    let symbol: String

    private var ids: [String] { model.ids(in: row) }
    private var isTarget: Bool { model.drag?.target == row && model.drag?.refused == false }
    private var isLoading: Bool { ids.isEmpty && model.isReloading }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(title).font(.headline)
                Text(isLoading ? "–" : "\(ids.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                Spacer()
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }

            FlowLayout {
                ForEach(ids, id: \.self) { id in
                    if let item = model.item(id) { Tile(model: model, item: item) }
                }
            }
            .frame(maxWidth: .infinity, minHeight: UILayout.Settings.tileHeight, alignment: .topLeading)
            .overlay {
                if isLoading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading the menu bar…")
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                } else if ids.isEmpty {
                    Text(row == .hidden ? "Drag items here to tuck them away" : "Drag items here to show them")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(10)
            .background {
                RoundedRectangle(cornerRadius: UILayout.Settings.cardCornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(isTarget ? 0.07 : 0.04))
            }
            .overlay {
                RoundedRectangle(cornerRadius: UILayout.Settings.cardCornerRadius, style: .continuous)
                    .strokeBorder(isTarget ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.08), lineWidth: 1)
            }
            .disabled(model.isReloading)
            .opacity(model.isPaused ? 0.5 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .settings) } action: { model.rowFrames[row] = $0 }
            .animation(.snappy(duration: 0.22), value: ids)
            .animation(.easeOut(duration: 0.12), value: isTarget)
        }
    }
}

private struct Tile: View {
    let model: SettingsModel
    let item: SettingsItem
    @State private var hovering = false
    @GestureState private var dragging = false
    @State private var tracking = false

    private var isDragged: Bool { model.drag?.item.id == item.id }
    private var staysInMenuBar: Bool { item.isPinned || item.lockReason != nil }

    var body: some View {
        TileLabel(item: item, highlighted: hovering && !isDragged)
            .opacity(isDragged ? 0.35 : item.isPinned ? 0.55 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .settings) } action: { model.tileFrames[item.id] = $0 }
            .onHover { inside in
                hovering = inside
                if inside { model.hovered = item.id } else if model.hovered == item.id { model.hovered = nil }
            }
            .onTapGesture { model.toggle(item.id) }
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .settings)
                    .updating($dragging) { _, active, _ in active = true }
                    .onChanged { value in
                        // Escape or a changed inventory cancels the rest of this press.
                        guard !tracking || isDragged else { return }
                        tracking = true
                        model.dragChanged(item.id, to: value.location)
                    }
                    .onEnded { value in
                        tracking = false
                        guard isDragged else { return }
                        // The pointer can cross a window or row boundary on mouse-up.
                        model.dragChanged(item.id, to: value.location)
                        model.dragEnded()
                    }
            )
            .onChange(of: dragging) { _, active in
                if !active {
                    tracking = false
                    if isDragged { model.cancelDrag() }
                }
            }
            .onDisappear { if isDragged { model.cancelDrag() } }
            .help(staysInMenuBar ? "\(item.name) — \(item.lockReason ?? "Stays in the menu bar")" : item.name)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.name)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(item.id)
            .accessibilityAction { model.toggle(item.id) }
            .accessibilityActions {
                if !staysInMenuBar { Button("Move to Other Row") { model.toggle(item.id) } }
                if !item.isPinned {
                    Button("Move Left") { model.nudge(item.id, by: -1) }
                    Button("Move Right") { model.nudge(item.id, by: 1) }
                }
            }
    }
}

private struct TileLabel: View {
    let item: SettingsItem
    var highlighted = false

    private var icon: NSImage {
        item.groupID == Bundle.main.bundleIdentifier ? Preferences.shared.iconStyle.image : item.icon
    }

    var body: some View {
        MenuIcon(image: icon, maxHeight: 16, maxWidth: 96)
            .padding(.horizontal, 10)
            .frame(minWidth: 38, minHeight: UILayout.Settings.tileHeight)
            .background {
                RoundedRectangle(cornerRadius: UILayout.Settings.tileCornerRadius, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(highlighted ? 1 : 0.85))
                    .shadow(color: .black.opacity(0.08), radius: 0.5, y: 0.5)
            }
            .overlay {
                RoundedRectangle(cornerRadius: UILayout.Settings.tileCornerRadius, style: .continuous)
                    .strokeBorder(highlighted ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.1), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: UILayout.Settings.tileCornerRadius))
    }
}

private struct DragOverlay: View {
    let model: SettingsModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let marker = model.insertionMarker {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: marker.width, height: marker.height)
                    .offset(x: marker.minX, y: marker.minY)
            }
            if let drag = model.drag, drag.outsidePoint == nil {
                TileLabel(item: drag.item, highlighted: true)
                    .fixedSize()
                    .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
                    .opacity(drag.refused ? 0.5 : 1)
                    .position(drag.location)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

private struct OptionsSection: View {
    @Bindable var model: SettingsModel
    @Bindable private var preferences = Preferences.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            OptionRow(title: "Check for updates automatically", detail: "Version \(appVersion) · updates come from GitHub releases") {
                Button("Check Now") { Updater.shared.checkForUpdates() }
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { Updater.shared.automaticallyChecks },
                    set: { Updater.shared.automaticallyChecks = $0 }))
            }
            OptionRow(title: "Launch at login", detail: model.loginStatus == .requiresApproval
                      ? "Waiting for approval in System Settings" : "Start Enclosure Bar when you log in") {
                if model.loginStatus == .requiresApproval {
                    Button("Approve…") { SMAppService.openSystemSettingsLoginItems() }
                }
                Toggle("Launch at login", isOn: Binding(
                    get: { model.loginStatus == .enabled },
                    set: { model.setLaunchAtLogin($0) }))
            }
            OptionRow(title: "Menu bar icon", detail: preferences.showsStatusIcon
                      ? "Click it to open Enclosure Bar, right-click for options"
                      : "Open with an empty spot in the menu bar or ⌥Space") {
                if preferences.showsStatusIcon {
                    Picker("Icon style", selection: $preferences.iconStyle) {
                        ForEach(StatusIconStyle.allCases) { style in
                            Image(nsImage: style.image)
                                .accessibilityLabel(style.name)
                                .help(style.name)
                                .tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                Toggle("Show menu bar icon", isOn: $preferences.showsStatusIcon)
                    .onChange(of: preferences.showsStatusIcon) { model.statusIconChanged(shown: preferences.showsStatusIcon) }
            }
            OptionRow(title: "Show who is recording",
                      detail: "Show an orange microphone by the clock while an app records, as hiding apps also hides macOS’s own. Click it to see which app") {
                Toggle("Show who is recording", isOn: $preferences.showsRecordingIndicator)
            }
            OptionRow(title: "Something not working?",
                      detail: "Copy a report about this Mac’s menu bar to send with a bug report") {
                Button("Copy Diagnostics") { Task { await model.copyDiagnostics() } }
                    .disabled(model.isCollectingDiagnostics)
            }
            OptionRow(title: "Pause Enclosure Bar", detail: preferences.isPaused
                      ? "Hidden items are back in the menu bar until you resume or relaunch"
                      : "Put every hidden item back in the menu bar, to rule Enclosure Bar out") {
                Toggle("Pause Enclosure Bar", isOn: $preferences.isPaused)
            }
            if !model.screenCaptureGranted {
                OptionRow(title: "Show real icons", detail: "Allow Screen Recording to save pictures of visible menu bar icons") {
                    Button("Allow…") { model.requestScreenCapture() }
                }
            }
        }
    }
}

private var appVersion: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
}

private struct OptionRow<Accessory: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // A fixed width lets long details wrap instead of widening the window,
            // and gives the window's size the wrapped height.
            .frame(width: UILayout.Settings.optionTextWidth, alignment: .leading)
            Spacer()
            HStack(spacing: UILayout.Settings.controlSpacing) { accessory }
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
    }
}

private struct Footer: View {
    let model: SettingsModel

    var body: some View {
        HStack(spacing: UILayout.Settings.controlSpacing) {
            if let error = model.error {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: 460, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else {
                if model.pending > 0 { ProgressView().controlSize(.small) }
                Color.clear
                    .frame(maxWidth: .infinity, minHeight: 20)
                    .overlay(alignment: .leading) {
                        Text(model.status)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
            }
            Spacer(minLength: 12)
            Button("Done") { model.finish() }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
        }
        .frame(minHeight: 32)
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func makeCache(subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize {
        let lines = arrange(width: proposal.width ?? .infinity, sizes: cache)
        let width = lines.map(\.width).max() ?? 0
        let height = lines.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, lines.count - 1))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) {
        var y = bounds.minY
        for line in arrange(width: bounds.width, sizes: cache) {
            var x = bounds.minX
            for index in line.indices {
                let size = cache[index]
                subviews[index].place(at: CGPoint(x: x, y: y + (line.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += line.height + spacing
        }
    }

    private struct Line {
        var indices = [Int]()
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, sizes: [CGSize]) -> [Line] {
        var lines = [Line()]
        for (index, size) in sizes.enumerated() {
            if !lines[lines.count - 1].indices.isEmpty && lines[lines.count - 1].width + spacing + size.width > width {
                lines.append(Line())
            }
            let last = lines.count - 1
            let gap = lines[last].indices.isEmpty ? 0 : spacing
            lines[last].width += gap + size.width
            lines[last].height = max(lines[last].height, size.height)
            lines[last].indices.append(index)
        }
        return lines.filter { !$0.indices.isEmpty }
    }
}
