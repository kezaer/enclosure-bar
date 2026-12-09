import AppKit

/// A display copy only. Edits use a fresh inventory and live switch handles.
struct SettingsRowCache: Codable {
    struct Tile: Codable {
        let id: String
        let group: String
        let name: String
        let lockReason: String?
        let image: Data?
        let template: Bool
    }

    let tiles: [Tile]
    let hiddenGroups: [String]

    init(_ contents: SettingsContents) {
        tiles = contents.items.map {
            Tile(id: $0.id, group: $0.groupID, name: $0.name, lockReason: $0.lockReason,
                 image: Self.thumbnail($0.icon), template: $0.icon.isTemplate)
        }
        hiddenGroups = contents.hiddenGroups
    }

    private static func thumbnail(_ icon: NSImage) -> Data? {
        let size = icon.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(2, 240 / size.width, 36 / size.height)
        let width = max(1, Int((scale * size.width).rounded()))
        let height = max(1, Int((scale * size.height).rounded()))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        icon.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        rep.size = size
        return rep.representation(using: .png, properties: [:])
    }

    /// Hidden apps that have since closed aren't listed, as in the live rows.
    @MainActor func contents(running: Set<String> = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))) -> SettingsContents {
        let hidden = Set(hiddenGroups)
        let listed = tiles.filter { tile in
            !hidden.contains(tile.group) || tile.group.hasPrefix("com.apple.")
                || running.contains(String(tile.group.prefix { $0 != "/" }))
        }
        let items = listed.map { tile in
            let icon = tile.image.flatMap(NSImage.init(data:)) ?? NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: tile.name)!
            icon.isTemplate = tile.template
            return SettingsItem(id: tile.id, groupID: tile.group, name: tile.name, icon: icon, lockReason: tile.lockReason)
        }
        return SettingsContents(items: items, groups: [:], hiddenGroups: hiddenGroups, index: .unread)
    }

    private static let url = URL.cachesDirectory.appending(path: "io.github.kezaer.enclosure-bar/rows-v1.plist")

    static func read() -> Self? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListDecoder().decode(Self.self, from: data)
    }

    func write() throws {
        try FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListEncoder().encode(self).write(to: Self.url, options: .atomic)
    }
}
