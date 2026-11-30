// Draws the disk image window background: the app on the left, and on the right
// the enclosure (the glass capsule from the app icon) holding the Applications
// folder, with the icon's three dots leading into it. make-dmg.sh places the
// icons at the centers used here.
//
//   swiftc Assets/render-dmg-background.swift -o /tmp/render-dmg && /tmp/render-dmg Assets
import AppKit
import SwiftUI

let size = CGSize(width: 640, height: 400)
let app = CGPoint(x: 150, y: 196)          // keep in sync with make-dmg.sh
let applications = CGPoint(x: 460, y: 196)
let ink = Color(red: 0.11, green: 0.12, blue: 0.16)

// Light, because Finder draws icon labels in black over a background picture.
struct Background: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.97, green: 0.97, blue: 0.98), Color(red: 0.90, green: 0.91, blue: 0.94)],
                           startPoint: .top, endPoint: .bottom)

            // The enclosure: the glass capsule from the app icon. Finder draws
            // the Applications folder and its label inside it.
            Capsule()
                .fill(LinearGradient(colors: [.white.opacity(0.95), .white.opacity(0.55)], startPoint: .top, endPoint: .bottom))
                .overlay(Capsule().strokeBorder(ink.opacity(0.14), lineWidth: 1.5))
                .shadow(color: ink.opacity(0.16), radius: 18, y: 10)
                .frame(width: 300, height: 200)
                .position(x: applications.x, y: applications.y + 12)

            // The icon's three dots, leading into the enclosure.
            HStack(spacing: 14) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(ink.opacity(0.22 + 0.26 * Double(i))).frame(width: 11, height: 11)
                }
            }
            .position(x: 263, y: app.y)

            Text("Drag Enclosure Bar into the enclosure")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(ink.opacity(0.62))
                .position(x: size.width / 2, y: 46)
        }
        .frame(width: size.width, height: size.height)
    }
}

MainActor.assumeIsolated {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1])
    for (scale, name) in [(1.0, "dmg-background.png"), (2.0, "dmg-background@2x.png")] {
        let renderer = ImageRenderer(content: Background())
        renderer.scale = scale
        let png = NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
        try! png.write(to: folder.appendingPathComponent(name))
    }
}
