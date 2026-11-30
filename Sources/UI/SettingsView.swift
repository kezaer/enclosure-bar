import ServiceManagement
import SwiftUI

private let space = "settings"

struct SettingsView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                RowCard(model: model, row: .shown,
                        title: "Menu Bar", subtitle: "Always visible", symbol: "menubar.rectangle")
                RowCard(model: model, row: .hidden,
                        title: "Enclosure Bar", subtitle: "Click an empty spot in the menu bar or press ⌥Space",
                        symbol: "capsule.on.rectangle")
            }
            .padding(20)

            Divider()
            OptionsSection(model: model)
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            Divider()
            Footer(model: model)
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        // Grow to fit the longer row on one line, wrapping only on narrow screens.
        .frame(minWidth: 640, maxWidth: model.maxWidth)
        .fixedSize(horizontal: true, vertical: false)
        .coordinateSpace(.named(space))
        .overlay(alignment: .topLeading) { DragOverlay(model: model) }
    }
}

// MARK: - Rows

private struct RowCard: View {
    let model: SettingsModel
    let row: Row
    let title: String
    let subtitle: String
    let symbol: String

    private var ids: [String] { model.ids(in: row) }
    private var isTarget: Bool { model.drag?.target == row && model.drag?.refused == false }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(title).font(.headline)
                Text("\(ids.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                Spacer()
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }

            FlowLayout(spacing: 6) {
                ForEach(ids, id: \.self) { id in
                    if let item = model.item(id) { Tile(model: model, item: item) }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
            .overlay {
                if ids.isEmpty {
                    Text(row == .hidden ? "Drag items here to tuck them away" : "Drag items here to show them")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(10)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(isTarget ? 0.07 : 0.04))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isTarget ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.08), lineWidth: 1)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { model.rowFrames[row] = $0 }
            .animation(.snappy(duration: 0.22), value: ids)
            .animation(.easeOut(duration: 0.12), value: isTarget)
        }
    }
}

private struct Tile: View {
    let model: SettingsModel
    let item: SettingsItem
    @State private var hovering = false

    private var isDragged: Bool { model.drag?.item.id == item.id }
    private var isLocked: Bool { item.isPinned || item.note != nil }

    var body: some View {
        TileLabel(item: item, highlighted: hovering && !isDragged)
            .opacity(isDragged ? 0.35 : item.isPinned ? 0.55 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { model.tileFrames[item.id] = $0 }
            .onHover { inside in
                hovering = inside
                if inside { model.hovered = item.id } else if model.hovered == item.id { model.hovered = nil }
            }
            .onTapGesture { model.toggle(item.id) }
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named(space))
                    .onChanged { model.dragChanged(item.id, to: $0.location) }
                    .onEnded { _ in model.dragEnded() }
            )
            .help(isLocked ? "\(item.name) — \(item.note ?? "Stays in the menu bar")" : item.name)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.name)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(item.id)
            .accessibilityAction { model.toggle(item.id) }
            .accessibilityActions {
                // Items that can't be hidden (Enclosure Bar's own icon) can still
                // be reordered; only Control Center and the clock are fixed.
                if !isLocked { Button("Move to Other Row") { model.toggle(item.id) } }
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

    /// The app's own icon follows the style picked below, live.
    private var icon: NSImage {
        item.group == Bundle.main.bundleIdentifier ? Preferences.shared.iconStyle.image : item.icon
    }

    var body: some View {
        MenuIcon(image: icon, maxHeight: 16, maxWidth: 96)
            .padding(.horizontal, 10)
            .frame(minWidth: 38, minHeight: 32)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(highlighted ? 1 : 0.85))
                    .shadow(color: .black.opacity(0.08), radius: 0.5, y: 0.5)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(highlighted ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.1), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// The floating tile and insertion marker while dragging.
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
            if let drag = model.drag {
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

// MARK: - Options

private struct OptionsSection: View {
    @Bindable var model: SettingsModel
    @Bindable private var preferences = Preferences.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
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
                    .labelsHidden()
                    .fixedSize()
                }
                Toggle("Show menu bar icon", isOn: $preferences.showsStatusIcon)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    // Its tile in the Menu Bar row comes and goes with it.
                    .onChange(of: preferences.showsStatusIcon) { model.requestReload() }
            }
            OptionRow(title: "Show who is recording",
                      detail: "Hidden apps return to the menu bar while a microphone or camera is in use, so macOS can show which app is recording") {
                Toggle("Show who is recording", isOn: $preferences.revealsDuringCapture)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
            OptionRow(title: "Check for updates automatically", detail: "Version \(appVersion) · updates come from GitHub releases") {
                Button("Check Now") { Updater.shared.checkForUpdates() }
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { Updater.shared.automaticallyChecks },
                    set: { Updater.shared.automaticallyChecks = $0 }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
            OptionRow(title: "Launch at login", detail: model.loginStatus == .requiresApproval
                      ? "Waiting for approval in System Settings" : "Start Enclosure Bar when you log in") {
                if model.loginStatus == .requiresApproval {
                    Button("Approve…") { SMAppService.openSystemSettingsLoginItems() }
                }
                Toggle("Launch at login", isOn: Binding(
                    get: { model.loginStatus == .enabled },
                    set: { model.setLaunchAtLogin($0) }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
            OptionRow(title: "Something not working?",
                      detail: "Copy a report about this Mac’s menu bar to send with a bug report") {
                Button("Copy Diagnostics") { Task { await model.copyDiagnostics() } }
                    .disabled(model.isCollectingDiagnostics)
            }
            // Screen Recording lets the app capture the real menu bar icons.
            // Only worth a row while it is missing.
            if !model.screenCaptureGranted {
                OptionRow(title: "Show real icons", detail: "Allow Screen Recording so Enclosure Bar can show the actual menu bar icons") {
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
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 8) { accessory }
        }
    }
}

private struct Footer: View {
    let model: SettingsModel

    var body: some View {
        HStack(spacing: 8) {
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
                // An overlay, so changing hover text never resizes the window.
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

// MARK: - Layout

/// Lays out subviews left to right, wrapping onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = lines.map(\.width).max() ?? 0
        let height = lines.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, lines.count - 1))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in line.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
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

    private func arrange(width: CGFloat, subviews: Subviews) -> [Line] {
        var lines = [Line()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !lines[lines.count - 1].indices.isEmpty && lines[lines.count - 1].width + spacing + size.width > width {
                lines.append(Line())
            }
            var line = lines[lines.count - 1]
            line.width += (line.indices.isEmpty ? 0 : spacing) + size.width
            line.height = max(line.height, size.height)
            line.indices.append(index)
            lines[lines.count - 1] = line
        }
        return lines.filter { !$0.indices.isEmpty }
    }
}
