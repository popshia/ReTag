#!/usr/bin/env swift
// Draws the Retag app icon (a turntable seen from above) into Retag/Assets.xcassets/AppIcon.appiconset.
// Usage: swift scripts/make-icon.swift
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1]
                               : "Retag/Assets.xcassets/AppIcon.appiconset")

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func linear(_ ctx: CGContext, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func radial(_ ctx: CGContext, _ colors: [CGColor], center: CGPoint, radius: CGFloat) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
}

/// Draws on a 1024 canvas with a top-left origin, following Apple's macOS icon grid (824 pt body, 100 pt margin).
func draw(_ ctx: CGContext) {
    ctx.translateBy(x: 0, y: 1024); ctx.scaleBy(x: 1, y: -1)
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

    // plinth with drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: color(0x000000, 0.45))
    ctx.addPath(squircle); ctx.setFillColor(color(0x1A191D)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(squircle); ctx.clip()
    linear(ctx, [color(0x3A3640), color(0x1E1C22), color(0x141317)], from: CGPoint(x: 200, y: 100), to: CGPoint(x: 820, y: 924))
    // warm coral glow from the label, like the app's ambient background
    radial(ctx, [color(0xF26B54, 0.20), color(0xF26B54, 0)], center: CGPoint(x: 512, y: 520), radius: 520)
    ctx.restoreGState()
    // bevel highlight
    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 184, cornerHeight: 184, transform: nil))
    ctx.setStrokeColor(color(0xFFFFFF, 0.14)); ctx.setLineWidth(3); ctx.strokePath()

    // record centered in the body; the tonearm uses the top-right corner
    let c = CGPoint(x: 512, y: 520)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 30, color: color(0x000000, 0.55))
    ctx.addEllipse(in: CGRect(x: c.x - 300, y: c.y - 300, width: 600, height: 600))
    ctx.setFillColor(color(0x2C2B30)); ctx.fillPath()
    ctx.restoreGState()
    ctx.addEllipse(in: CGRect(x: c.x - 298, y: c.y - 298, width: 596, height: 596))
    ctx.setStrokeColor(color(0x55535C)); ctx.setLineWidth(4); ctx.strokePath()

    // record
    let r: CGFloat = 281
    ctx.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    ctx.setFillColor(color(0x0E0E10)); ctx.fillPath()
    var g = r - 14
    var i = 0
    while g > 106 {  // grooves
        ctx.addEllipse(in: CGRect(x: c.x - g, y: c.y - g, width: g * 2, height: g * 2))
        ctx.setStrokeColor(color(0xFFFFFF, i % 4 == 0 ? 0.10 : 0.045)); ctx.setLineWidth(i % 4 == 0 ? 2 : 1.2); ctx.strokePath()
        g -= 9; i += 1
    }
    // light catching the grooves: two soft wedges
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)); ctx.clip()
    for (start, alpha) in [(CGFloat.pi * 1.15, 0.16), (CGFloat.pi * 0.15, 0.10)] {
        let wedge = CGMutablePath()
        wedge.move(to: c)
        wedge.addArc(center: c, radius: r, startAngle: start, endAngle: start + 0.55, clockwise: false)
        wedge.closeSubpath()
        ctx.addPath(wedge); ctx.clip()
        radial(ctx, [color(0xFFFFFF, alpha), color(0xFFFFFF, alpha * 0.3)], center: c, radius: r)
        ctx.resetClip()
        ctx.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)); ctx.clip()
    }
    ctx.restoreGState()

    // label
    let lr: CGFloat = 102
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: c.x - lr, y: c.y - lr, width: lr * 2, height: lr * 2)); ctx.clip()
    linear(ctx, [color(0xFF8A6B), color(0xF26B54), color(0xD9475F)], from: CGPoint(x: c.x, y: c.y - lr), to: CGPoint(x: c.x, y: c.y + lr))
    ctx.restoreGState()
    ctx.addEllipse(in: CGRect(x: c.x - 66, y: c.y - 66, width: 132, height: 132))
    ctx.setStrokeColor(color(0xFFFFFF, 0.35)); ctx.setLineWidth(3); ctx.strokePath()
    ctx.addEllipse(in: CGRect(x: c.x - 14, y: c.y - 14, width: 28, height: 28))
    ctx.setFillColor(color(0xE8E6EC)); ctx.fillPath()

    // tonearm: pivot at top right, arm resting in the outer grooves
    let pivot = CGPoint(x: 802, y: 222)
    let elbow = CGPoint(x: 784, y: 572)
    let head = CGPoint(x: 712, y: 662)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 10, height: 16), blur: 16, color: color(0x000000, 0.55))
    let arm = CGMutablePath(); arm.move(to: pivot); arm.addLine(to: elbow); arm.addLine(to: head)
    ctx.addPath(arm); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.setStrokeColor(color(0xBDBBC3)); ctx.setLineWidth(26); ctx.strokePath()
    ctx.restoreGState()
    ctx.addPath(arm); ctx.setStrokeColor(color(0xE9E7EE)); ctx.setLineWidth(9); ctx.setLineCap(.round); ctx.strokePath()
    // headshell
    ctx.saveGState()
    ctx.translateBy(x: head.x, y: head.y); ctx.rotate(by: atan2(head.y - elbow.y, head.x - elbow.x) - .pi / 2)
    ctx.setShadow(offset: CGSize(width: 6, height: 10), blur: 10, color: color(0x000000, 0.5))
    ctx.addPath(CGPath(roundedRect: CGRect(x: -30, y: -6, width: 60, height: 74), cornerWidth: 10, cornerHeight: 10, transform: nil))
    ctx.setFillColor(color(0x34323A)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.translateBy(x: head.x, y: head.y); ctx.rotate(by: atan2(head.y - elbow.y, head.x - elbow.x) - .pi / 2)
    ctx.addPath(CGPath(roundedRect: CGRect(x: -30, y: 54, width: 60, height: 14), cornerWidth: 5, cornerHeight: 5, transform: nil))
    ctx.setFillColor(color(0xF26B54)); ctx.fillPath()
    ctx.restoreGState()
    // pivot base
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 8), blur: 14, color: color(0x000000, 0.5))
    ctx.addEllipse(in: CGRect(x: pivot.x - 58, y: pivot.y - 58, width: 116, height: 116))
    ctx.setFillColor(color(0x46444C)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: pivot.x - 56, y: pivot.y - 56, width: 112, height: 112)); ctx.clip()
    linear(ctx, [color(0x6E6B76), color(0x3A3840)], from: CGPoint(x: pivot.x, y: pivot.y - 56), to: CGPoint(x: pivot.x, y: pivot.y + 56))
    ctx.restoreGState()
    ctx.addEllipse(in: CGRect(x: pivot.x - 22, y: pivot.y - 22, width: 44, height: 44))
    ctx.setFillColor(color(0xCFCDD5)); ctx.fillPath()

    // power light, in the free bottom-left corner on the same padding lines as the platter
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 14, color: color(0x3DDC84, 0.9))
    ctx.addEllipse(in: CGRect(x: 204, y: 826, width: 24, height: 24))
    ctx.setFillColor(color(0x3DDC84)); ctx.fillPath()
    ctx.restoreGState()
}

func png(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    draw(ctx)
    return rep.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
var images: [String] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        try png(pt * scale).write(to: out.appendingPathComponent(name))
        images.append(#"{ "idiom": "mac", "size": "\#(pt)x\#(pt)", "scale": "\#(scale)x", "filename": "\#(name)" }"#)
    }
}
try #"{ "images": [\#n    \#(images.joined(separator: ",\n    "))\#n  ], "info": { "version": 1, "author": "xcode" } }"#
    .write(to: out.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
try #"{ "info": { "version": 1, "author": "xcode" } }"#
    .write(to: out.deletingLastPathComponent().appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("Wrote \(images.count) icon sizes to \(out.path)")
