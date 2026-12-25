import AppKit
import StitchWindowCore

enum Metrics {
    /// 底板在应用窗口右、上、下三侧露出的宽度，也是侧栏胶囊的留边。
    static let margin: CGFloat = 8
    /// 侧栏区域的总宽度，含两侧留边。
    static let railWidth: CGFloat = 88
    static let layout = StitchLayout(railWidth: railWidth, margin: margin)
    static let hostRadius: CGFloat = 20
    static let minClient = NSSize(width: 400, height: 360)
    static let standaloneContentSize = NSSize(width: 520, height: 520)
}

extension Theme {
    var title: String {
        [.system: "跟随系统", .light: "浅色", .dark: "深色"][self] ?? rawValue
    }

    /// 跟随系统时为 `nil`。
    var appearance: NSAppearance? {
        let names: [Theme: NSAppearance.Name] = [.light: .aqua, .dark: .darkAqua]
        return names[self].flatMap(NSAppearance.init(named:))
    }
}

/// 界面配色。蓝色与橙色取自应用图标，其余是同一色相的深浅。
struct Palette {
    let isDark: Bool
    static let badge = NSColor.hex(0xDA291C) // PANTONE 485 C

    /// 底板。
    let backdrop: NSColor
    /// 侧栏与内容卡片。
    let surface: NSColor
    let subtle: NSColor
    let hover: NSColor
    /// 浮在应用窗口上方的面板。
    let popup: NSColor
    let popupHover: NSColor
    let separator: NSColor

    let text: NSColor
    let secondaryText: NSColor
    let danger: NSColor

    let accent: NSColor
    /// 强调色上的文字。
    let onAccent: NSColor
    /// 缝线。
    let seam: NSColor

    /// 关闭的开关与未选中的占位块。
    let off: NSColor
    let key: NSColor
    let keyEdge: NSColor

    static let light = Palette(
        isDark: false,
        backdrop: .hex(0xDFE8FB), surface: .white, subtle: .hex(0xECF1FB), hover: .hex(0xE2EAFD), popup: .white, popupHover: .hex(0xE2EAFD), separator: .hex(0xDEE5F2),
        text: .hex(0x1A2748), secondaryText: .hex(0x5C6B8A), danger: .hex(0xCC2E49),
        accent: .hex(0x2F5DD3), onAccent: .white, seam: .hex(0xF0A23C),
        off: .hex(0xC9D3E5), key: .hex(0xEFF3FB), keyEdge: .hex(0xCFD8E9)
    )
    static let dark = Palette(
        isDark: true,
        backdrop: .hex(0x111215), surface: .hex(0x2A2B2E), subtle: .hex(0x303135), hover: .hex(0x3A3B40), popup: .hex(0x33353B), popupHover: .hex(0x44474F), separator: .hex(0x3B3C41),
        text: .hex(0xF1F2F5), secondaryText: .hex(0xB7BAC2), danger: .hex(0xFF98A9),
        accent: .hex(0xA6BDFF), onAccent: .hex(0x15171D), seam: .hex(0xFFB347),
        off: .hex(0x505157), key: .hex(0x3A3B40), keyEdge: .hex(0x55565D)
    )

    @MainActor
    static func current(_ theme: Theme) -> Palette {
        let appearance = theme.appearance ?? NSApp.effectiveAppearance
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
    }
}

extension NSColor {
    /// `0xRRGGBB`。
    static func hex(_ rgb: Int) -> NSColor {
        let parts = [16, 8, 0].map { CGFloat(rgb >> $0 & 0xFF) / 255 }
        return NSColor(srgbRed: parts[0], green: parts[1], blue: parts[2], alpha: 1)
    }
}

/// 产品标识：侧栏、窗口，以及把两者连起来的缝线。
enum ProductMark {
    static let aspectRatio: CGFloat = 4.0 / 3

    /// `rect` 的宽高比应为 `aspectRatio`。
    static func draw(in rect: NSRect, shapes: NSColor, stitches: NSColor) {
        func box(_ x: CGFloat, _ width: CGFloat) -> NSRect {
            NSRect(x: rect.minX + rect.width * x, y: rect.minY, width: rect.width * width, height: rect.height)
        }
        shapes.setFill()
        for (part, corner) in [(box(0, 0.25), 0.095), (box(0.375, 0.625), 0.125)] {
            let radius = rect.width * corner
            NSBezierPath(roundedRect: part, xRadius: radius, yRadius: radius).fill()
        }

        let thread = NSBezierPath()
        thread.lineWidth = rect.width * 0.056
        thread.lineCapStyle = .round
        for row in 0..<3 {
            let y = rect.minY + rect.height * (0.21 + 0.29 * CGFloat(row))
            let slant = rect.height * 0.0625
            thread.move(to: NSPoint(x: rect.minX + rect.width * 0.19, y: y + slant))
            thread.line(to: NSPoint(x: rect.minX + rect.width * 0.44, y: y - slant))
        }
        stitches.setStroke()
        thread.stroke()
    }
}

extension NSImage {
    static func symbol(_ name: String, size: CGFloat, color: NSColor) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    }

    func drawCentered(in rect: NSRect) {
        draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height),
             from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
