import AppKit
import SwiftUI

enum Palette {
    private static func tone(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }

    static let canvas = tone(0xFCFCFB, 0x191919)
    static let sidebar = tone(0xF6F5F1, 0x1F1F1F)
    static let surface = tone(0xFFFFFF, 0x252524)
    static let inset = tone(0xF5F4F0, 0x2F2F2E)
    static let selected = tone(0xEAE8E3, 0x393938)
    static let ink = tone(0x1D1C1A, 0xF9F9F7)
    static let body = tone(0x444340, 0xD3D1CB)
    static let muted = tone(0x706F69, 0xAAA8A1)
    static let line = ink.opacity(0.12)
    static let accent = tone(0xC6613F, 0xD97757)
    static let brand = tone(0xD97757, 0xE28A68)
    static let success = tone(0x42723B, 0x99C883)
    static let danger = tone(0xAD392F, 0xF28D7E)
    static let hover = ink.opacity(0.055)
}

struct ActionStyle: ButtonStyle {
    enum Kind { case quiet, bordered, primary, send }
    let kind: Kind
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    init(_ kind: Kind = .quiet) { self.kind = kind }

    private var foreground: Color {
        switch kind {
        case .send: .white
        case .primary: Palette.canvas
        case .quiet, .bordered: Palette.body
        }
    }

    private var background: Color {
        switch kind {
        case .send: Palette.accent
        case .primary: Palette.ink
        case .quiet: hovered && enabled ? Palette.hover : .clear
        case .bordered: hovered && enabled ? Palette.inset : Palette.surface
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, kind == .send ? 0 : kind == .quiet ? 8 : 13)
            .frame(minWidth: kind == .send ? 34 : 30, minHeight: kind == .send ? 34 : 32)
            .background(background, in: .rect(cornerRadius: 9))
            .overlay {
                if kind == .bordered {
                    RoundedRectangle(cornerRadius: 9).stroke(Palette.ink.opacity(0.17), lineWidth: 0.8)
                }
            }
            .contentShape(.rect(cornerRadius: 9))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.46)
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.14), value: hovered)
    }
}

struct PageTitle: View {
    var text: String
    var count: Int?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(text).font(.system(size: 26, weight: .semibold)).tracking(-0.5)
            if let count, count > 0 {
                Text("\(count)").font(.custom("VDSans-Medium", size: 18)).foregroundStyle(Palette.muted)
            }
        }
        .foregroundStyle(Palette.ink)
        .accessibilityAddTraits(.isHeader)
    }
}

struct DownloadMark: View {
    var size: CGFloat

    var body: some View {
        bundledImage("DownloadMark", extension: "png", symbol: "arrow.down.to.line")
            .renderingMode(.template).resizable().scaledToFit()
            .foregroundStyle(Palette.brand)
            .frame(width: size * 2.06, height: size * 2.06)
            .frame(width: size * 0.85, height: size)
            .accessibilityHidden(true)
    }
}

struct CloudMark: View {
    let provider: String

    var body: some View {
        bundledImage("Cloud-" + provider, extension: "svg", symbol: "cloud")
            .renderingMode(.template).resizable().scaledToFit()
            .foregroundStyle(Palette.body)
            .frame(width: 24, height: 24)
            .frame(width: 44, height: 44)
            .background(Palette.inset, in: .rect(cornerRadius: 12))
            .accessibilityHidden(true)
    }
}

private func bundledImage(_ name: String, extension suffix: String, symbol: String) -> Image {
    guard let url = Bundle.main.url(forResource: name, withExtension: suffix),
          let image = NSImage(contentsOf: url) else { return Image(systemName: symbol) }
    return Image(nsImage: image)
}

struct WindowDragArea: NSViewRepresentable {
    final class Handle: NSView {
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.performZoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}
}

extension View {
    func paper(radius: CGFloat = 15) -> some View {
        background(Palette.surface, in: .rect(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).stroke(Palette.line, lineWidth: 0.8) }
    }

    func pageWidth() -> some View {
        frame(maxWidth: 805, alignment: .leading)
            .padding(.horizontal, 40)
            .frame(maxWidth: .infinity)
    }
}
