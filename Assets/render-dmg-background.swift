//   render-dmg <output folder> <app x> <app y> <Applications x> <Applications y>
// make-dmg.sh runs it with the icon positions it gives Finder.
import AppKit
import SwiftUI

let size = CGSize(width: 640, height: 400)
let arguments = CommandLine.arguments.dropFirst(2).compactMap(Double.init)
precondition(arguments.count == 4, "usage: render-dmg <output folder> <app x> <app y> <Applications x> <Applications y>")
let app = CGPoint(x: arguments[0], y: arguments[1])
let applications = CGPoint(x: arguments[2], y: arguments[3])
let ink = Color(red: 0.11, green: 0.12, blue: 0.16)

// Light, because Finder draws icon labels in black over a background picture.
struct Background: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.97, green: 0.97, blue: 0.98), Color(red: 0.90, green: 0.91, blue: 0.94)],
                           startPoint: .top, endPoint: .bottom)

            Capsule()
                .fill(LinearGradient(colors: [.white.opacity(0.95), .white.opacity(0.55)], startPoint: .top, endPoint: .bottom))
                .overlay(Capsule().strokeBorder(ink.opacity(0.14), lineWidth: 1.5))
                .shadow(color: ink.opacity(0.16), radius: 18, y: 10)
                .frame(width: 300, height: 200)
                .position(x: applications.x, y: applications.y + 12)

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
