import AppKit
import CoreGraphics
import Foundation

// Renders the macSpeaker app icon at 1024×1024.
// Usage: swift GenerateIcon.swift <out.png> [a|b|c]
//   a — equalizer faders (levels + EQ)
//   b — faders with sound waves behind them
//   c — speaker whose sound waves ARE equalizer bars

let canvas = 1024.0
let pad = 100.0
let side = canvas - pad * 2
let corner = side * 0.2237

let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let variant = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "a"

guard let ctx = CGContext(
    data: nil, width: Int(canvas), height: Int(canvas),
    bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else { fatalError("no context") }

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

let body = CGRect(x: pad, y: pad, width: side, height: side)
let squircle = CGPath(roundedRect: body, cornerWidth: corner, cornerHeight: corner, transform: nil)
let cy = canvas / 2

// ---- Background ----------------------------------------------------------
ctx.saveGState()
ctx.addPath(squircle)
ctx.clip()
let bg = CGGradient(colorsSpace: sRGB, colors: [color(0x3B82F6), color(0x7C3AED)] as CFArray,
                    locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: pad, y: canvas - pad),
                       end: CGPoint(x: canvas - pad, y: pad), options: [])
let gloss = CGGradient(colorsSpace: sRGB,
                       colors: [color(0xFFFFFF, 0.22), color(0xFFFFFF, 0)] as CFArray,
                       locations: [0, 1])!
ctx.drawLinearGradient(gloss, start: CGPoint(x: pad, y: canvas - pad),
                       end: CGPoint(x: pad, y: canvas - pad - side * 0.55), options: [])

// ---- Variant B: sound waves behind the faders ---------------------------
if variant == "b" {
    ctx.setStrokeColor(color(0xFFFFFF, 0.16))
    ctx.setLineCap(.round)
    for (i, r) in [200.0, 290.0, 380.0].enumerated() {
        ctx.setLineWidth(26 - CGFloat(i) * 3)
        ctx.addArc(center: CGPoint(x: canvas / 2, y: cy), radius: r,
                   startAngle: -0.85, endAngle: 0.85, clockwise: false)
        ctx.strokePath()
        ctx.addArc(center: CGPoint(x: canvas / 2, y: cy), radius: r,
                   startAngle: .pi - 0.85, endAngle: .pi + 0.85, clockwise: false)
        ctx.strokePath()
    }
}
ctx.restoreGState()

func drawFaders(heights: [CGFloat], barW: CGFloat, gap: CGFloat, trackH: CGFloat) {
    let groupW = CGFloat(heights.count) * barW + CGFloat(heights.count - 1) * gap
    let startX = pad + (side - groupW) / 2
    let trackY = pad + (side - trackH) / 2
    let knobR = barW * 0.61

    for (i, h) in heights.enumerated() {
        let x = startX + CGFloat(i) * (barW + gap)
        ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: trackY, width: barW, height: trackH),
                           cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
        ctx.setFillColor(color(0xFFFFFF, 0.24))
        ctx.fillPath()

        let fillH = trackH * h
        ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: trackY, width: barW, height: fillH),
                           cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
        ctx.setFillColor(color(0xFFFFFF, 0.95))
        ctx.fillPath()

        let kx = x + barW / 2, ky = trackY + fillH
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: color(0x1E1B4B, 0.35))
        ctx.setFillColor(color(0xFFFFFF, 1))
        ctx.fillEllipse(in: CGRect(x: kx - knobR, y: ky - knobR, width: knobR * 2, height: knobR * 2))
        ctx.restoreGState()
        let ir = knobR * 0.34
        ctx.setFillColor(color(0x6D5AE6, 0.9))
        ctx.fillEllipse(in: CGRect(x: kx - ir, y: ky - ir, width: ir * 2, height: ir * 2))
    }
}

switch variant {
case "a", "b":
    drawFaders(heights: [0.40, 0.68, 0.88, 0.56, 0.30], barW: 72, gap: 40, trackH: 460)

case "c":
    // Speaker on the left; its "sound waves" are equalizer bars.
    let sx = pad + 120                     // speaker back-left
    let bodyW = 96.0, bodyH = 170.0
    let coneW = 150.0, coneH = 380.0
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 24, color: color(0x1E1B4B, 0.30))
    let sp = CGMutablePath()
    sp.move(to: CGPoint(x: sx, y: cy - bodyH / 2))
    sp.addLine(to: CGPoint(x: sx + bodyW, y: cy - bodyH / 2))
    sp.addLine(to: CGPoint(x: sx + bodyW + coneW, y: cy - coneH / 2))
    sp.addLine(to: CGPoint(x: sx + bodyW + coneW, y: cy + coneH / 2))
    sp.addLine(to: CGPoint(x: sx + bodyW, y: cy + bodyH / 2))
    sp.addLine(to: CGPoint(x: sx, y: cy + bodyH / 2))
    sp.closeSubpath()
    // Fill plus a round-joined stroke to soften the corners.
    ctx.addPath(sp)
    ctx.setFillColor(color(0xFFFFFF, 0.97))
    ctx.setStrokeColor(color(0xFFFFFF, 0.97))
    ctx.setLineWidth(34)
    ctx.setLineJoin(.round)
    ctx.drawPath(using: .fillStroke)
    ctx.restoreGState()

    // Equalizer bars standing in for the waves.
    let barsX = sx + bodyW + coneW + 92
    let barW = 62.0, gap = 44.0
    let hs: [CGFloat] = [0.42, 0.78, 0.56]
    let maxH = 430.0
    for (i, h) in hs.enumerated() {
        let x = barsX + CGFloat(i) * (barW + gap)
        let hh = maxH * h
        ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: cy - hh / 2, width: barW, height: hh),
                           cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
        ctx.setFillColor(color(0xFFFFFF, 0.95 - CGFloat(i) * 0.12))
        ctx.fillPath()
    }

case "d":
    // Speaker on the left; its "sound waves" are equalizer faders with knobs.
    let sx = pad + 120
    let bodyW = 96.0, bodyH = 170.0
    let coneW = 150.0, coneH = 380.0
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 24, color: color(0x1E1B4B, 0.30))
    let sp = CGMutablePath()
    sp.move(to: CGPoint(x: sx, y: cy - bodyH / 2))
    sp.addLine(to: CGPoint(x: sx + bodyW, y: cy - bodyH / 2))
    sp.addLine(to: CGPoint(x: sx + bodyW + coneW, y: cy - coneH / 2))
    sp.addLine(to: CGPoint(x: sx + bodyW + coneW, y: cy + coneH / 2))
    sp.addLine(to: CGPoint(x: sx + bodyW, y: cy + bodyH / 2))
    sp.addLine(to: CGPoint(x: sx, y: cy + bodyH / 2))
    sp.closeSubpath()
    ctx.addPath(sp)
    ctx.setFillColor(color(0xFFFFFF, 0.97))
    ctx.setStrokeColor(color(0xFFFFFF, 0.97))
    ctx.setLineWidth(34)
    ctx.setLineJoin(.round)
    ctx.drawPath(using: .fillStroke)
    ctx.restoreGState()

    // Three faders standing in for the waves.
    let barW = 62.0, gap = 38.0
    let trackH = 430.0
    let trackY = cy - trackH / 2
    let knobR = barW * 0.62
    let startX = 558.0          // breathing room after the speaker cone
    let hs: [CGFloat] = [0.38, 0.74, 0.54]

    for (i, h) in hs.enumerated() {
        let x = startX + CGFloat(i) * (barW + gap)
        ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: trackY, width: barW, height: trackH),
                           cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
        ctx.setFillColor(color(0xFFFFFF, 0.26))
        ctx.fillPath()

        let fillH = trackH * h
        ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: trackY, width: barW, height: fillH),
                           cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
        ctx.setFillColor(color(0xFFFFFF, 0.95))
        ctx.fillPath()

        let kx = x + barW / 2, ky = trackY + fillH
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: color(0x1E1B4B, 0.35))
        ctx.setFillColor(color(0xFFFFFF, 1))
        ctx.fillEllipse(in: CGRect(x: kx - knobR, y: ky - knobR, width: knobR * 2, height: knobR * 2))
        ctx.restoreGState()
        let ir = knobR * 0.36
        ctx.setFillColor(color(0x6D5AE6, 0.92))
        ctx.fillEllipse(in: CGRect(x: kx - ir, y: ky - ir, width: ir * 2, height: ir * 2))
    }

default:
    drawFaders(heights: [0.40, 0.68, 0.88, 0.56, 0.30], barW: 72, gap: 40, trackH: 460)
}

guard let image = ctx.makeImage() else { fatalError("no image") }
guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: outPath) as CFURL,
                                                 "public.png" as CFString, 1, nil) else {
    fatalError("no destination")
}
CGImageDestinationAddImage(dest, image, nil)
CGImageDestinationFinalize(dest)
print("✅ \(outPath) (variante \(variant))")
