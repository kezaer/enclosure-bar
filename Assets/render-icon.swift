// Draws the app icon master, Assets/AppIcon.png (1024 px, macOS icon grid:
// an 824 pt squircle centered on a 1024 canvas).
//
//   swiftc Assets/render-icon.swift -o /tmp/render-icon && /tmp/render-icon Assets/AppIcon.png
import AppKit
import SwiftUI

let canvas: CGFloat = 1024
let tile: CGFloat = 824
let radius = tile * 0.225

struct AppIcon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.18, green: 0.20, blue: 0.26), Color(red: 0.09, green: 0.10, blue: 0.13)],
                                     startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.02)], startPoint: .top, endPoint: .bottom),
                              lineWidth: 4)
            // The capsule that holds the menu bar items, with three of them inside.
            Capsule().fill(.white.opacity(0.16))
                .overlay(Capsule().strokeBorder(.white.opacity(0.55), lineWidth: 6))
                .frame(width: 560, height: 210)
                .overlay {
                    HStack(spacing: 40) {
                        ForEach(0..<3, id: \.self) { _ in Circle().fill(.white).frame(width: 54, height: 54) }
                    }
                }
        }
        .frame(width: tile, height: tile)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .shadow(color: .black.opacity(0.28), radius: 18, y: 12)
        .frame(width: canvas, height: canvas)
    }
}

MainActor.assumeIsolated {
    let renderer = ImageRenderer(content: AppIcon())
    renderer.scale = 1
    let png = NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
    try! png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
}
