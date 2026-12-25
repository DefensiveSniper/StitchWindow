#!/usr/bin/env swift
// 生成 Resources/AppIcon.png。用法：swift scripts/make-icon.swift
import AppKit

let size = 1024
guard let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
) else { fatalError("cannot create bitmap") }
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

// 底板
let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
NSGradient(starting: color(0x2A4FB4), ending: color(0x5B86F0))?.draw(in: plate, angle: 90)

// 侧栏与窗口
color(0xDCE6FF).setFill()
NSBezierPath(roundedRect: NSRect(x: 212, y: 262, width: 152, height: 500), xRadius: 56, yRadius: 56).fill()
NSColor.white.setFill()
NSBezierPath(roundedRect: NSRect(x: 428, y: 262, width: 384, height: 500), xRadius: 56, yRadius: 56).fill()

// 侧栏里的三个应用
for (index, hex) in [0x2F5DD3, 0x8FA9E6, 0x8FA9E6].enumerated() {
    color(hex).setFill()
    NSBezierPath(roundedRect: NSRect(x: 248, y: 646 - index * 108, width: 80, height: 80), xRadius: 24, yRadius: 24).fill()
}

// 把两边缝在一起的线
let stitches = NSBezierPath()
for y in stride(from: 332, through: 692, by: 90) {
    stitches.move(to: NSPoint(x: 348, y: y - 14))
    stitches.line(to: NSPoint(x: 444, y: y + 14))
}
stitches.lineWidth = 22
stitches.lineCapStyle = .round
color(0xFFB347).setStroke()
stitches.stroke()

guard let png = bitmap.representation(using: .png, properties: [:]) else { fatalError("cannot encode PNG") }
try png.write(to: URL(fileURLWithPath: "Resources/AppIcon.png"))
