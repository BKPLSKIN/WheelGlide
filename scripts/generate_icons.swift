#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation
import SwiftUI

// MARK: - CLI & Paths

let projectRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()

let resourcesDir = projectRoot.appendingPathComponent("Resources", isDirectory: true)
let statusBarDir = resourcesDir.appendingPathComponent("StatusBar", isDirectory: true)
let icnsOutputURL = resourcesDir.appendingPathComponent("AppIcon.icns")

var previewDirURL: URL?
var auditScratchURL: URL?

let args = Array(CommandLine.arguments.dropFirst())
var idx = 0
while idx < args.count {
    switch args[idx] {
    case "--preview-dir" where idx + 1 < args.count:
        previewDirURL = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
        idx += 2
    case "--audit-dir" where idx + 1 < args.count:
        auditScratchURL = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
        idx += 2
    default:
        idx += 1
    }
}

// MARK: - Color & Geometry Helpers

let sRGBSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: sRGBSpace, components: [r / 255.0, g / 255.0, b / 255.0, a])!
}

func makeGradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    let locations = stops.map { $0.0 }
    let colors = stops.map { $0.1 } as CFArray
    return CGGradient(colorsSpace: sRGBSpace, colors: colors, locations: locations)!
}

func continuousSquirclePath(in rect: CGRect, cornerRadius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        .path(in: rect)
        .cgPath
}

func createSRGBContext(pixelWidth: Int, pixelHeight: Int) -> CGContext {
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: pixelWidth,
        height: pixelHeight,
        bitsPerComponent: 8,
        bytesPerRow: pixelWidth * 4,
        space: sRGBSpace,
        bitmapInfo: bitmapInfo
    ) else {
        fatalError("Failed to allocate CGContext \(pixelWidth)x\(pixelHeight)")
    }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    ctx.clear(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
    return ctx
}

func writePNG(_ ctx: CGContext, pointSize: NSSize, to url: URL) throws {
    guard let cgImage = ctx.makeImage() else {
        throw NSError(domain: "IconGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "makeImage failed for \(url.path)"])
    }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    rep.size = pointSize
    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 2, userInfo: [NSLocalizedDescriptionKey: "PNG encoding failed for \(url.path)"])
    }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try pngData.write(to: url, options: .atomic)
}

/// Force every pixel in a template context to have pure #000000 RGB channels (premultiplied 0,0,0,alpha).
func enforcePureBlackTemplate(_ ctx: CGContext) {
    guard let rawPtr = ctx.data else { return }
    let ptr = rawPtr.assumingMemoryBound(to: UInt8.self)
    let totalPixels = ctx.width * ctx.height
    for i in 0..<totalPixels {
        let offset = i * 4
        let a = ptr[offset + 3]
        ptr[offset + 0] = 0
        ptr[offset + 1] = 0
        ptr[offset + 2] = 0
        ptr[offset + 3] = a
    }
}

// MARK: - 1. AppIcon Vector Artwork (1024x1024 Master Space)

func makeMouseSilhouettePath(inset: CGFloat = 0.0) -> CGPath {
    // Master bounds roughly x: 320...704 (width 384), y: 222...802 (height 580)
    let topY: CGFloat = 802.0 - inset
    let bottomY: CGFloat = 222.0 + inset
    let midY: CGFloat = 602.0
    let halfWidthTop: CGFloat = 192.0 - inset
    let cx: CGFloat = 512.0

    let leftX = cx - halfWidthTop
    let rightX = cx + halfWidthTop

    let path = CGMutablePath()
    path.move(to: CGPoint(x: cx, y: topY))
    // Top-right ergonomic shoulder
    path.addCurve(
        to: CGPoint(x: rightX, y: midY),
        control1: CGPoint(x: cx + halfWidthTop * 0.72, y: topY),
        control2: CGPoint(x: rightX, y: topY - (topY - midY) * 0.34)
    )
    // Lower-right palm taper
    path.addCurve(
        to: CGPoint(x: cx, y: bottomY),
        control1: CGPoint(x: rightX, y: midY - (midY - bottomY) * 0.48),
        control2: CGPoint(x: cx + halfWidthTop * 0.74, y: bottomY)
    )
    // Lower-left palm taper
    path.addCurve(
        to: CGPoint(x: leftX, y: midY),
        control1: CGPoint(x: cx - halfWidthTop * 0.74, y: bottomY),
        control2: CGPoint(x: leftX, y: midY - (midY - bottomY) * 0.48)
    )
    // Top-left ergonomic shoulder
    path.addCurve(
        to: CGPoint(x: cx, y: topY),
        control1: CGPoint(x: leftX, y: topY - (topY - midY) * 0.34),
        control2: CGPoint(x: cx - halfWidthTop * 0.72, y: topY)
    )
    path.closeSubpath()
    return path
}

func makeSmoothChevronPath(
    centerX: CGFloat,
    tipY: CGFloat,
    wingY: CGFloat,
    halfSpan: CGFloat,
    archFactor: CGFloat = 0.22
) -> CGPath {
    let path = CGMutablePath()
    let leftPt = CGPoint(x: centerX - halfSpan, y: wingY)
    let tipPt = CGPoint(x: centerX, y: tipY)
    let rightPt = CGPoint(x: centerX + halfSpan, y: wingY)
    let dy = tipY - wingY

    path.move(to: leftPt)
    path.addQuadCurve(
        to: tipPt,
        control: CGPoint(x: centerX - halfSpan * 0.42, y: wingY + dy * (0.58 + archFactor))
    )
    path.addQuadCurve(
        to: rightPt,
        control: CGPoint(x: centerX + halfSpan * 0.42, y: wingY + dy * (0.58 + archFactor))
    )
    return path
}

func drawAppIcon(in ctx: CGContext, pixelSize: Int) {
    let scale = CGFloat(pixelSize) / 1024.0
    let isSmall = pixelSize <= 48
    let isTiny = pixelSize <= 24

    ctx.saveGState()
    ctx.scaleBy(x: scale, y: scale)

    // --- A. macOS Standard Squircle Base (824x824 centered in 1024x1024) ---
    let baseRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let baseCornerRadius: CGFloat = 185.4 // 824 * 0.225 standard Apple squircle ratio
    let squirclePath = continuousSquirclePath(in: baseRect, cornerRadius: baseCornerRadius)

    // Ambient outer drop shadows (strictly contained within 100px padding)
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -14),
        blur: 28,
        color: rgba(3, 10, 24, 0.34)
    )
    ctx.addPath(squirclePath)
    ctx.setFillColor(rgba(10, 22, 46, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -4),
        blur: 9,
        color: rgba(2, 8, 20, 0.20)
    )
    ctx.addPath(squirclePath)
    ctx.setFillColor(rgba(10, 22, 46, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip inside squircle for base gradients, ambient streamlines, and glass inner rim
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    // 1. Deep Midnight Blue -> Electric Cyan-Blue linear gradient
    let bgGradient = makeGradient([
        (0.00, rgba(9, 20, 44)),
        (0.36, rgba(12, 39, 84)),
        (0.74, rgba(10, 88, 152)),
        (1.00, rgba(16, 150, 198))
    ])
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: 512, y: 924),
        end: CGPoint(x: 512, y: 100),
        options: []
    )

    // 2. Volumetric cyan-mint core glow behind mouse
    let coreGlow = makeGradient([
        (0.00, rgba(28, 245, 220, 0.30)),
        (0.45, rgba(14, 175, 238, 0.14)),
        (1.00, rgba(10, 40, 90, 0.00))
    ])
    ctx.drawRadialGradient(
        coreGlow,
        startCenter: CGPoint(x: 512, y: 470),
        startRadius: 20,
        endCenter: CGPoint(x: 512, y: 470),
        endRadius: 440,
        options: []
    )

    // 3. Top sky-light glass sheen
    let topSheen = makeGradient([
        (0.00, rgba(110, 190, 255, 0.20)),
        (0.60, rgba(60, 140, 235, 0.05)),
        (1.00, rgba(20, 60, 130, 0.00))
    ])
    ctx.drawRadialGradient(
        topSheen,
        startCenter: CGPoint(x: 512, y: 940),
        startRadius: 10,
        endCenter: CGPoint(x: 512, y: 900),
        endRadius: 480,
        options: []
    )

    // 4. Subtle lateral dynamic flow arcs on background (hidden on tiny 16px to keep ultra-clean)
    if !isTiny {
        for side in [-1.0 as CGFloat, 1.0 as CGFloat] {
            for (offset, alpha, width) in [(248.0 as CGFloat, 0.19 as CGFloat, 5.5 as CGFloat),
                                           (292.0 as CGFloat, 0.10 as CGFloat, 3.5 as CGFloat)] {
                let arcPath = CGMutablePath()
                arcPath.move(to: CGPoint(x: 512 + side * (offset - 26), y: 745))
                arcPath.addCurve(
                    to: CGPoint(x: 512 + side * (offset - 34), y: 275),
                    control1: CGPoint(x: 512 + side * (offset + 34), y: 610),
                    control2: CGPoint(x: 512 + side * (offset + 28), y: 410)
                )
                ctx.saveGState()
                ctx.addPath(arcPath)
                ctx.setLineWidth(width)
                ctx.setLineCap(.round)
                ctx.replacePathWithStrokedPath()
                ctx.clip()
                let streamGrad = makeGradient([
                    (0.00, rgba(80, 250, 230, 0.0)),
                    (0.28, rgba(80, 250, 230, alpha)),
                    (0.55, rgba(40, 215, 255, alpha * 1.15)),
                    (0.82, rgba(56, 189, 248, alpha * 0.7)),
                    (1.00, rgba(56, 189, 248, 0.0))
                ])
                ctx.drawLinearGradient(
                    streamGrad,
                    start: CGPoint(x: 512, y: 750),
                    end: CGPoint(x: 512, y: 270),
                    options: []
                )
                ctx.restoreGState()
            }
        }
    }

    // 5. Crisp Liquid-Glass Inner Rim Highlight (no harsh dark double-line)
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.setLineWidth(6.0) // Clipped to squircle -> smooth 3px inner glass bevel
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let rimGrad = makeGradient([
        (0.00, rgba(215, 240, 255, 0.46)),
        (0.16, rgba(165, 225, 255, 0.20)),
        (0.65, rgba(56, 195, 255, 0.12)),
        (1.00, rgba(120, 246, 255, 0.38))
    ])
    ctx.drawLinearGradient(
        rimGrad,
        start: CGPoint(x: 512, y: 924),
        end: CGPoint(x: 512, y: 100),
        options: []
    )
    ctx.restoreGState()

    // --- B. Pearl-White / Titanium-Silver Wireless Mouse Body ---
    let outerMousePath = makeMouseSilhouettePath(inset: 0)
    let innerMousePath = makeMouseSilhouettePath(inset: 5.5)

    // Deep floating elevation shadows under mouse
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -22),
        blur: 42,
        color: rgba(2, 9, 24, 0.56)
    )
    ctx.addPath(outerMousePath)
    ctx.setFillColor(rgba(220, 230, 242, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -7),
        blur: 14,
        color: rgba(3, 14, 34, 0.38)
    )
    ctx.addPath(outerMousePath)
    ctx.setFillColor(rgba(220, 230, 242, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Outer Titanium-Silver chamfered rim
    ctx.saveGState()
    ctx.addPath(outerMousePath)
    ctx.clip()
    let chamferGrad = makeGradient([
        (0.00, rgba(255, 255, 255, 1.0)),
        (0.45, rgba(226, 235, 246, 1.0)),
        (0.85, rgba(182, 199, 220, 1.0)),
        (1.00, rgba(154, 185, 216, 1.0))
    ])
    ctx.drawLinearGradient(
        chamferGrad,
        start: CGPoint(x: 512, y: 804),
        end: CGPoint(x: 512, y: 220),
        options: []
    )
    ctx.restoreGState()

    // Inner Sculpted Pearl-White Surface
    ctx.saveGState()
    ctx.addPath(innerMousePath)
    ctx.clip()

    let bodyGrad = makeGradient([
        (0.00, rgba(253, 254, 255, 1.0)),
        (0.38, rgba(244, 248, 253, 1.0)),
        (0.78, rgba(227, 236, 247, 1.0)),
        (1.00, rgba(206, 220, 237, 1.0))
    ])
    ctx.drawLinearGradient(
        bodyGrad,
        start: CGPoint(x: 512, y: 798),
        end: CGPoint(x: 512, y: 226),
        options: []
    )

    // Soft spherical studio highlight on upper mouse dome
    let domeHighlight = makeGradient([
        (0.00, rgba(255, 255, 255, 0.90)),
        (0.55, rgba(255, 255, 255, 0.25)),
        (1.00, rgba(255, 255, 255, 0.00))
    ])
    ctx.drawRadialGradient(
        domeHighlight,
        startCenter: CGPoint(x: 478, y: 700),
        startRadius: 10,
        endCenter: CGPoint(x: 495, y: 665),
        endRadius: 290,
        options: []
    )

    // Subtle cyan bounce reflection along bottom palm curve
    let palmBounce = makeGradient([
        (0.00, rgba(64, 232, 255, 0.22)),
        (1.00, rgba(64, 232, 255, 0.00))
    ])
    ctx.drawRadialGradient(
        palmBounce,
        startCenter: CGPoint(x: 512, y: 215),
        startRadius: 10,
        endCenter: CGPoint(x: 512, y: 245),
        endRadius: 190,
        options: []
    )

    // Precision Mouse Button Seams (subtle sculpted grooves on medium/large sizes)
    if !isSmall {
        // Horizontal ergonomic button split arc across mid-body
        let splitArc = CGMutablePath()
        splitArc.move(to: CGPoint(x: 318, y: 518))
        splitArc.addQuadCurve(to: CGPoint(x: 706, y: 518), control: CGPoint(x: 512, y: 492))

        ctx.saveGState()
        ctx.addPath(splitArc)
        ctx.setLineWidth(2.6)
        ctx.setStrokeColor(rgba(176, 192, 212, 0.55))
        ctx.strokePath()

        ctx.translateBy(x: 0, y: -2.0)
        ctx.addPath(splitArc)
        ctx.setLineWidth(1.8)
        ctx.setStrokeColor(rgba(255, 255, 255, 0.75))
        ctx.strokePath()
        ctx.restoreGState()

        // Vertical center seam at top front nose & right above wheel well (cleanly clear of chevrons)
        ctx.saveGState()
        let topNoseSeam = CGRect(x: 510.75, y: 748, width: 2.5, height: 52)
        ctx.clip(to: topNoseSeam)
        let topSeamGrad = makeGradient([
            (0.00, rgba(156, 175, 198, 0.68)),
            (1.00, rgba(156, 175, 198, 0.00))
        ])
        ctx.drawLinearGradient(
            topSeamGrad,
            start: CGPoint(x: 512, y: 800),
            end: CGPoint(x: 512, y: 748),
            options: []
        )
        ctx.restoreGState()
    }

    // --- C. Smooth Bidirectional Flow Trails & Chevrons (Above & Below Scroll Wheel) ---
    // Soft luminous vertical energy ribbon connecting top & bottom flow through the scroll wheel
    ctx.saveGState()
    let ribbonPath = continuousSquirclePath(
        in: CGRect(x: 468, y: 292, width: 88, height: 464),
        cornerRadius: 44
    )
    ctx.addPath(ribbonPath)
    ctx.clip()
    let ribbonGrad = makeGradient([
        (0.00, rgba(0, 210, 215, 0.00)),
        (0.22, rgba(0, 205, 225, 0.10)),
        (0.50, rgba(16, 242, 198, 0.25)),
        (0.78, rgba(0, 190, 235, 0.10)),
        (1.00, rgba(0, 160, 235, 0.00))
    ])
    ctx.drawLinearGradient(
        ribbonGrad,
        start: CGPoint(x: 512, y: 756),
        end: CGPoint(x: 512, y: 292),
        options: []
    )
    ctx.restoreGState()

    // Optical stroke weights so 16x16 & 32x32 stay punchy and unmistakable
    let primaryChevronWidth: CGFloat = isTiny ? 26.0 : (isSmall ? 19.5 : 15.5)
    let secondaryChevronWidth: CGFloat = isTiny ? 16.0 : (isSmall ? 13.0 : 11.0)

    // Helper to stroke a sleek aerodynamic gradient chevron
    func drawFlowChevron(
        tipY: CGFloat,
        wingY: CGFloat,
        halfSpan: CGFloat,
        lineWidth: CGFloat,
        topColor: CGColor,
        bottomColor: CGColor,
        glowAlpha: CGFloat
    ) {
        let chevPath = makeSmoothChevronPath(
            centerX: 512,
            tipY: tipY,
            wingY: wingY,
            halfSpan: halfSpan,
            archFactor: 0.16
        )
        ctx.saveGState()
        if glowAlpha > 0 {
            ctx.setShadow(
                offset: CGSize(width: 0, height: -2),
                blur: 10,
                color: rgba(0, 195, 225, glowAlpha)
            )
        }
        ctx.addPath(chevPath)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.replacePathWithStrokedPath()
        ctx.clip()

        let minY = min(tipY, wingY) - lineWidth
        let maxY = max(tipY, wingY) + lineWidth
        let grad = makeGradient([
            (0.00, topColor),
            (1.00, bottomColor)
        ])
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: 512, y: maxY),
            end: CGPoint(x: 512, y: minY),
            options: []
        )
        ctx.restoreGState()
    }

    // 1. Upper Upward Smooth Chevrons (sleek wide aerodynamic angle)
    drawFlowChevron(
        tipY: 736,
        wingY: 700,
        halfSpan: isTiny ? 58 : 54,
        lineWidth: primaryChevronWidth,
        topColor: rgba(0, 122, 238, 0.98),
        bottomColor: rgba(10, 218, 198, 0.98),
        glowAlpha: 0.32
    )
    if !isTiny {
        drawFlowChevron(
            tipY: 680,
            wingY: 653,
            halfSpan: 38,
            lineWidth: secondaryChevronWidth,
            topColor: rgba(6, 178, 228, 0.58),
            bottomColor: rgba(22, 235, 198, 0.68),
            glowAlpha: 0.15
        )
    }

    // 2. Lower Downward Smooth Chevrons
    if !isTiny {
        drawFlowChevron(
            tipY: 402,
            wingY: 429,
            halfSpan: 38,
            lineWidth: secondaryChevronWidth,
            topColor: rgba(22, 235, 198, 0.68),
            bottomColor: rgba(6, 178, 228, 0.58),
            glowAlpha: 0.15
        )
    }
    drawFlowChevron(
        tipY: 344,
        wingY: 380,
        halfSpan: isTiny ? 58 : 54,
        lineWidth: primaryChevronWidth,
        topColor: rgba(10, 218, 198, 0.98),
        bottomColor: rgba(0, 116, 236, 0.98),
        glowAlpha: 0.32
    )
    if !isSmall {
        drawFlowChevron(
            tipY: 296,
            wingY: 317,
            halfSpan: 26,
            lineWidth: 8.0,
            topColor: rgba(8, 172, 232, 0.34),
            bottomColor: rgba(0, 114, 228, 0.22),
            glowAlpha: 0.0
        )
    }

    // --- D. Hero Precision Scroll Wheel (Ice-Cyan / Fluorescent Mint Glow) ---
    let wheelCenterY: CGFloat = 542.0
    let bezelRect = CGRect(x: 460, y: wheelCenterY - 94, width: 104, height: 188)
    let slotRect = CGRect(x: 468, y: wheelCenterY - 86, width: 88, height: 172)
    let wheelWidth: CGFloat = isTiny ? 74 : 68
    let wheelHeight: CGFloat = isTiny ? 156 : 148
    let wheelRect = CGRect(
        x: 512 - wheelWidth / 2.0,
        y: wheelCenterY - wheelHeight / 2.0,
        width: wheelWidth,
        height: wheelHeight
    )

    // Soft mint-cyan ambient glow radiating from the wheel onto the mouse shell
    ctx.saveGState()
    let wheelHalo = makeGradient([
        (0.00, rgba(20, 245, 200, 0.48)),
        (0.55, rgba(0, 208, 250, 0.18)),
        (1.00, rgba(0, 180, 255, 0.00))
    ])
    ctx.drawRadialGradient(
        wheelHalo,
        startCenter: CGPoint(x: 512, y: wheelCenterY),
        startRadius: 20,
        endCenter: CGPoint(x: 512, y: wheelCenterY),
        endRadius: 132,
        options: []
    )
    ctx.restoreGState()

    // Metallic chamfer ring around wheel well
    if !isTiny {
        let bezelPath = continuousSquirclePath(in: bezelRect, cornerRadius: 52)
        ctx.saveGState()
        ctx.addPath(bezelPath)
        ctx.clip()
        let bezelGrad = makeGradient([
            (0.00, rgba(205, 218, 234, 0.95)),
            (0.50, rgba(235, 242, 250, 0.95)),
            (1.00, rgba(255, 255, 255, 0.98))
        ])
        ctx.drawLinearGradient(
            bezelGrad,
            start: CGPoint(x: 512, y: bezelRect.maxY),
            end: CGPoint(x: 512, y: bezelRect.minY),
            options: []
        )
        ctx.restoreGState()
    }

    // Dark recessed wheel housing well
    let slotPath = continuousSquirclePath(in: slotRect, cornerRadius: 44)
    ctx.saveGState()
    ctx.addPath(slotPath)
    ctx.clip()
    let slotGrad = makeGradient([
        (0.00, rgba(11, 24, 48, 1.0)),
        (0.50, rgba(17, 38, 72, 1.0)),
        (1.00, rgba(24, 52, 94, 1.0))
    ])
    ctx.drawLinearGradient(
        slotGrad,
        start: CGPoint(x: 512, y: slotRect.maxY),
        end: CGPoint(x: 512, y: slotRect.minY),
        options: []
    )
    ctx.restoreGState()

    // Glowing Scroll Wheel Pill with drop shadow inside well
    let wheelPath = continuousSquirclePath(in: wheelRect, cornerRadius: wheelWidth / 2.0)
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -4),
        blur: 14,
        color: rgba(12, 242, 204, 0.55)
    )
    ctx.addPath(wheelPath)
    ctx.setFillColor(rgba(16, 235, 200, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Wheel surface rich fluorescent mint -> ice cyan -> sapphire gradient
    ctx.saveGState()
    ctx.addPath(wheelPath)
    ctx.clip()

    let wheelGrad = makeGradient([
        (0.00, rgba(118, 255, 224, 1.0)),
        (0.28, rgba(28, 245, 198, 1.0)),
        (0.66, rgba(6, 202, 246, 1.0)),
        (1.00, rgba(2, 126, 234, 1.0))
    ])
    ctx.drawLinearGradient(
        wheelGrad,
        start: CGPoint(x: 512, y: wheelRect.maxY),
        end: CGPoint(x: 512, y: wheelRect.minY),
        options: []
    )

    // Cylindrical horizontal contour shading on the wheel
    let cylGrad = makeGradient([
        (0.00, rgba(0, 42, 92, 0.24)),
        (0.24, rgba(255, 255, 255, 0.16)),
        (0.50, rgba(255, 255, 255, 0.30)),
        (0.76, rgba(255, 255, 255, 0.12)),
        (1.00, rgba(0, 42, 92, 0.24))
    ])
    ctx.drawLinearGradient(
        cylGrad,
        start: CGPoint(x: wheelRect.minX, y: wheelCenterY),
        end: CGPoint(x: wheelRect.maxX, y: wheelCenterY),
        options: []
    )

    // Precision tactile ridges on wheel (for >= 64px sizes)
    if !isSmall {
        let ridgeYs: [CGFloat] = [-38, -19, 0, 19, 38].map { wheelCenterY + $0 }
        for ry in ridgeYs {
            let darkGroove = continuousSquirclePath(
                in: CGRect(x: 492, y: ry - 2.4, width: 40, height: 3.2),
                cornerRadius: 1.6
            )
            ctx.addPath(darkGroove)
            ctx.setFillColor(rgba(0, 72, 128, 0.34))
            ctx.fillPath()

            let lightRidge = continuousSquirclePath(
                in: CGRect(x: 492, y: ry + 0.8, width: 40, height: 2.4),
                cornerRadius: 1.2
            )
            ctx.addPath(lightRidge)
            ctx.setFillColor(rgba(235, 255, 252, 0.58))
            ctx.fillPath()
        }
    }

    // Specular glass highlight crown on upper wheel
    let crownHighlight = continuousSquirclePath(
        in: CGRect(x: 493, y: wheelRect.maxY - 38, width: 38, height: 24),
        cornerRadius: 12
    )
    ctx.saveGState()
    ctx.addPath(crownHighlight)
    ctx.clip()
    let crownGrad = makeGradient([
        (0.00, rgba(255, 255, 255, 0.72)),
        (1.00, rgba(255, 255, 255, 0.04))
    ])
    ctx.drawLinearGradient(
        crownGrad,
        start: CGPoint(x: 512, y: wheelRect.maxY - 12),
        end: CGPoint(x: 512, y: wheelRect.maxY - 38),
        options: []
    )
    ctx.restoreGState()

    // Crisp bright rim inside wheel edge
    ctx.addPath(wheelPath)
    ctx.setLineWidth(3.0)
    ctx.setStrokeColor(rgba(220, 255, 248, 0.55))
    ctx.strokePath()

    ctx.restoreGState() // end wheel clip
    ctx.restoreGState() // end innerMousePath clip
    ctx.restoreGState() // end squirclePath clip
    ctx.restoreGState() // end scale
}

// MARK: - 2. Menu Bar Template Icons (18x18 pt, pure #000000 + Alpha)

enum MenuBarIconState: String, CaseIterable {
    case active = "menubar_active"
    case paused = "menubar_paused"
    case warning = "menubar_warning"
}

func makeMenuBarMouseOutlinePath(centerX: CGFloat, bottomY: CGFloat, topY: CGFloat, halfWidth: CGFloat) -> CGPath {
    // Sleek continuous-capsule mouse silhouette aligned to half-pixel centers (4.5..13.5 at cx=9.0)
    // for razor-sharp vertical walls at both @1x (18px) and @2x (36px).
    let rect = CGRect(
        x: centerX - halfWidth,
        y: bottomY,
        width: halfWidth * 2.0,
        height: topY - bottomY
    )
    return continuousSquirclePath(in: rect, cornerRadius: halfWidth * 0.96)
}

func drawMiniChevron(in ctx: CGContext, centerX: CGFloat, tipY: CGFloat, wingY: CGFloat, halfSpan: CGFloat, lineWidth: CGFloat) {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: centerX - halfSpan, y: wingY))
    p.addLine(to: CGPoint(x: centerX, y: tipY))
    p.addLine(to: CGPoint(x: centerX + halfSpan, y: wingY))
    ctx.addPath(p)
    ctx.setLineWidth(lineWidth)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
}

func drawMenuBarIcon(state: MenuBarIconState, in ctx: CGContext, scale: Int) {
    let black = rgba(0, 0, 0, 1.0)
    ctx.saveGState()
    ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))

    // Use a transparency layer so knockout (.clear) operations carve cleanly out of the icon only
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)

    // Pixel-grid aligned sleek capsule mouse geometry in 18x18 pt space:
    // Active/Paused: cx = 9.0, halfWidth = 4.5 -> walls at x = 4.5 & 13.5 (exact pixel centers at @1x, 9.0 & 27.0 at @2x!)
    // Warning: cx = 8.25, halfWidth = 4.35 -> balanced slightly left for bottom-right rounded '!' badge.
    let cx: CGFloat = (state == .warning) ? 8.25 : 9.0
    let halfWidth: CGFloat = (state == .warning) ? 4.35 : 4.5
    let bottomY: CGFloat = 1.60
    let topY: CGFloat = 16.40
    let outlineWidth: CGFloat = 1.65

    ctx.setStrokeColor(black)
    ctx.setFillColor(black)

    // 1. Sleek Rounded-Capsule Mouse Outer Shell
    let mouseOutline = makeMenuBarMouseOutlinePath(
        centerX: cx,
        bottomY: bottomY,
        topY: topY,
        halfWidth: halfWidth
    )
    ctx.addPath(mouseOutline)
    ctx.setLineWidth(outlineWidth)
    ctx.strokePath()

    // 2. State-specific Precision Scroll Wheel & Crisp Knockout Features
    switch state {
    case .active:
        // Upper-center sleek elongated precision scroll wheel (2.25x4.0pt) + bidirectional smooth chevrons,
        // leaving open lower palm space so the silhouette unmistakably reads as a precision mouse!
        let wheelRect = CGRect(x: cx - 1.125, y: 8.15, width: 2.25, height: 4.0)
        let wheelPath = continuousSquirclePath(in: wheelRect, cornerRadius: 1.125)
        ctx.addPath(wheelPath)
        ctx.fillPath()

        // Upper smooth chevron (⌃) above wheel
        drawMiniChevron(
            in: ctx,
            centerX: cx,
            tipY: 14.25,
            wingY: 13.20,
            halfSpan: 1.50,
            lineWidth: 1.22
        )
        // Lower smooth chevron (⌄) below wheel
        drawMiniChevron(
            in: ctx,
            centerX: cx,
            tipY: 5.30,
            wingY: 6.35,
            halfSpan: 1.50,
            lineWidth: 1.22
        )

    case .paused:
        // Same sleek mouse shell + prominent upper scroll wheel, cleanly bisected across mid-body
        // so the upper scroll wheel remains clearly recognizable above the knockout slash!
        let wheelRect = CGRect(x: cx - 1.15, y: 9.55, width: 2.3, height: 4.05)
        let wheelPath = continuousSquirclePath(in: wheelRect, cornerRadius: 1.15)
        ctx.addPath(wheelPath)
        ctx.fillPath()

        let slashStart = CGPoint(x: 2.35, y: 15.05)
        let slashEnd = CGPoint(x: 15.55, y: 1.85)

        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.move(to: slashStart)
        ctx.addLine(to: slashEnd)
        ctx.setLineWidth(4.2) // ~1.25pt ultra-clean transparent knockout gap on each side
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setBlendMode(.normal)
        ctx.setStrokeColor(black)
        ctx.move(to: slashStart)
        ctx.addLine(to: slashEnd)
        ctx.setLineWidth(1.7)
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()

    case .warning:
        // Upper-center sleek solid scroll wheel; bottom-right carved out for crisp rounded '!' badge
        let wheelRect = CGRect(x: cx - 1.15, y: 9.45, width: 2.3, height: 4.05)
        let wheelPath = continuousSquirclePath(in: wheelRect, cornerRadius: 1.15)
        ctx.addPath(wheelPath)
        ctx.fillPath()

        // Proportional rounded exclamation badge at bottom-right with crisp knockout halo
        let badgeRect = CGRect(x: 9.8, y: 1.0, width: 7.2, height: 7.2)
        let knockoutRect = badgeRect.insetBy(dx: -1.3, dy: -1.3)

        ctx.saveGState()
        ctx.setBlendMode(.clear)
        let knockoutPath = continuousSquirclePath(in: knockoutRect, cornerRadius: 3.1)
        ctx.addPath(knockoutPath)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setBlendMode(.normal)
        ctx.setFillColor(black)
        let badgePath = continuousSquirclePath(in: badgeRect, cornerRadius: 2.25)
        ctx.addPath(badgePath)
        ctx.fillPath()
        ctx.restoreGState()

        // Pixel-grid tuned knockout exclamation mark inside badge (distinct separation even at 18px @1x!)
        let badgeMidX = badgeRect.midX
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        let stemRect = CGRect(x: badgeMidX - 0.72, y: 4.35, width: 1.44, height: 2.75)
        let stemPath = continuousSquirclePath(in: stemRect, cornerRadius: 0.72)
        ctx.addPath(stemPath)
        ctx.fillPath()

        let dotRect = CGRect(x: badgeMidX - 0.76, y: 2.0, width: 1.52, height: 1.52)
        ctx.fillEllipse(in: dotRect)
        ctx.restoreGState()
    }

    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

// MARK: - 3. Preview Sheet Generators (for Visual Inspection & Handoff)

func generateMenuBarPreviewSheet(to outputURL: URL) throws {
    let width = 1280
    let height = 760
    let ctx = createSRGBContext(pixelWidth: width, pixelHeight: height)

    // Neutral studio background
    let bgGrad = makeGradient([
        (0.0, rgba(242, 245, 250)),
        (1.0, rgba(228, 234, 242))
    ])
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: 0, y: CGFloat(height)),
        end: CGPoint(x: 0, y: 0),
        options: []
    )

    func drawText(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor, alignCenter: Bool = false) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color
        ]
        let nsStr = text as NSString
        let strSize = nsStr.size(withAttributes: attrs)
        let drawX = alignCenter ? (x - strSize.width / 2.0) : x
        nsStr.draw(at: NSPoint(x: drawX, y: y), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    drawText(
        "WheelGlide 菜单栏专属模板图标三态预览（纯黑 #000000 + Alpha Template）",
        x: 48,
        y: 702,
        size: 22,
        weight: .bold,
        color: NSColor(calibratedRed: 0.08, green: 0.13, blue: 0.22, alpha: 1.0)
    )
    drawText(
        "自动反色适配深色 / 浅色菜单栏 · @1x (18×18 px) 与 @2x (36×36 px) 实测及 8× 像素放大检视",
        x: 48,
        y: 672,
        size: 14,
        weight: .medium,
        color: NSColor(calibratedRed: 0.32, green: 0.38, blue: 0.48, alpha: 1.0)
    )

    // Pre-render the 3 states as @2x bitmaps so we can tint & composite identically to AppKit isTemplate
    func renderTintedTemplate(state: MenuBarIconState, pixelSize: Int, tint: CGColor, alpha: CGFloat = 1.0) -> CGImage {
        let iconCtx = createSRGBContext(pixelWidth: pixelSize, pixelHeight: pixelSize)
        let s = pixelSize / 18
        drawMenuBarIcon(state: state, in: iconCtx, scale: s)
        enforcePureBlackTemplate(iconCtx)
        let maskImg = iconCtx.makeImage()!

        let tintedCtx = createSRGBContext(pixelWidth: pixelSize, pixelHeight: pixelSize)
        let rect = CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize)
        tintedCtx.clip(to: rect, mask: maskImg)
        tintedCtx.setAlpha(alpha)
        tintedCtx.setFillColor(tint)
        tintedCtx.fill(rect)
        return tintedCtx.makeImage()!
    }

    // Two horizontal rows: Top = Dark Mode Menu Bar, Bottom = Light Mode Menu Bar
    let themes: [(title: String, y: CGFloat, barBgTop: CGColor, barBgBot: CGColor, cardBg: CGColor, fgTint: CGColor, subText: NSColor, titleText: NSColor)] = [
        (
            title: "深色模式菜单栏模拟 (macOS Dark Menu Bar)",
            y: 365,
            barBgTop: rgba(34, 40, 52, 0.96),
            barBgBot: rgba(22, 26, 36, 0.98),
            cardBg: rgba(18, 22, 31, 1.0),
            fgTint: rgba(255, 255, 255, 0.96),
            subText: NSColor(calibratedWhite: 0.72, alpha: 1.0),
            titleText: NSColor(calibratedWhite: 0.95, alpha: 1.0)
        ),
        (
            title: "浅色模式菜单栏模拟 (macOS Light Menu Bar)",
            y: 45,
            barBgTop: rgba(246, 248, 252, 0.98),
            barBgBot: rgba(232, 237, 245, 0.98),
            cardBg: rgba(255, 255, 255, 1.0),
            fgTint: rgba(12, 16, 24, 0.92),
            subText: NSColor(calibratedWhite: 0.35, alpha: 1.0),
            titleText: NSColor(calibratedWhite: 0.10, alpha: 1.0)
        )
    ]

    let stateLabels: [(state: MenuBarIconState, title: String, subtitle: String, simAlpha: CGFloat)] = [
        (.active, "menubar_active", "运行中（双向丝滑修正）", 1.0),
        (.paused, "menubar_paused", "已暂停（镂空斜杠 + 0.65 透明度参考）", 1.0),
        (.warning, "menubar_warning", "待授权（右下镂空圆角感叹号）", 1.0)
    ]

    for theme in themes {
        let panelRect = CGRect(x: 48, y: theme.y, width: 1184, height: 280)
        let panelPath = continuousSquirclePath(in: panelRect, cornerRadius: 20)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: rgba(0, 10, 30, 0.10))
        ctx.addPath(panelPath)
        ctx.setFillColor(theme.cardBg)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(panelPath)
        ctx.clip()

        // Top simulated macOS 28pt Retina Menu Bar strip (56px high at 2x)
        let barRect = CGRect(x: panelRect.minX, y: panelRect.maxY - 54, width: panelRect.width, height: 54)
        let barGrad = makeGradient([(0.0, theme.barBgTop), (1.0, theme.barBgBot)])
        ctx.drawLinearGradient(
            barGrad,
            start: CGPoint(x: barRect.midX, y: barRect.maxY),
            end: CGPoint(x: barRect.midX, y: barRect.minY),
            options: []
        )

        drawText(theme.title, x: panelRect.minX + 24, y: barRect.minY + 17, size: 14, weight: .semibold, color: theme.titleText)

        // Simulated actual @2x status bar strip on the right side of the bar
        var statusX = panelRect.maxX - 360
        for item in stateLabels {
            let alpha: CGFloat = (item.state == .paused) ? 0.65 : 1.0
            let img2x = renderTintedTemplate(state: item.state, pixelSize: 36, tint: theme.fgTint, alpha: alpha)
            ctx.draw(img2x, in: CGRect(x: statusX, y: barRect.minY + 9, width: 36, height: 36))
            statusX += 54
        }
        drawText("周五 14:30", x: statusX + 8, y: barRect.minY + 17, size: 15, weight: .medium, color: theme.titleText)

        // Three large magnified inspection cards inside the panel
        let colWidth: CGFloat = 368
        for (i, item) in stateLabels.enumerated() {
            let cx = panelRect.minX + 36 + CGFloat(i) * (colWidth + 14) + colWidth / 2.0
            let boxRect = CGRect(x: cx - colWidth / 2.0, y: panelRect.minY + 20, width: colWidth, height: 186)
            let boxPath = continuousSquirclePath(in: boxRect, cornerRadius: 14)
            ctx.addPath(boxPath)
            ctx.setStrokeColor(rgba(128, 140, 160, 0.22))
            ctx.setLineWidth(1.2)
            ctx.strokePath()

            // High-res 8x vector zoom (144x144 px) + crisp @2x (36x36) + @1x (18x18) side-by-side
            let zoomImg = renderTintedTemplate(state: item.state, pixelSize: 144, tint: theme.fgTint)
            ctx.draw(zoomImg, in: CGRect(x: boxRect.minX + 28, y: boxRect.minY + 34, width: 126, height: 126))

            // @2x (36x36) & @1x (18x18) actual pixel previews
            let img2x = renderTintedTemplate(state: item.state, pixelSize: 36, tint: theme.fgTint)
            let img1x = renderTintedTemplate(state: item.state, pixelSize: 18, tint: theme.fgTint)
            ctx.draw(img2x, in: CGRect(x: boxRect.minX + 176, y: boxRect.minY + 112, width: 36, height: 36))
            ctx.draw(img1x, in: CGRect(x: boxRect.minX + 234, y: boxRect.minY + 121, width: 18, height: 18))

            drawText("@2x(36px)", x: boxRect.minX + 168, y: boxRect.minY + 92, size: 11, weight: .regular, color: theme.subText)
            drawText("@1x(18px)", x: boxRect.minX + 226, y: boxRect.minY + 92, size: 11, weight: .regular, color: theme.subText)
            drawText(item.title, x: boxRect.minX + 168, y: boxRect.minY + 56, size: 14, weight: .bold, color: theme.titleText)
            drawText(item.subtitle, x: boxRect.minX + 168, y: boxRect.minY + 34, size: 11.5, weight: .regular, color: theme.subText)
        }

        ctx.restoreGState()
    }

    try writePNG(ctx, pointSize: NSSize(width: width, height: height), to: outputURL)
}

func generateMultiScaleAuditSheet(to outputURL: URL) throws {
    let width = 1440
    let height = 900
    let ctx = createSRGBContext(pixelWidth: width, pixelHeight: height)

    // Subtle checkerboard / split dark-light background to inspect squircle margins & shadow clipping
    ctx.setFillColor(rgba(235, 240, 246))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.setFillColor(rgba(24, 30, 42))
    ctx.fill(CGRect(x: 840, y: 0, width: 600, height: height))

    // Draw 768x768 scaled 1024 icon inside an explicit 1024-proportioned bounding box to verify 100px padding
    let boxSize: CGFloat = 768
    let boxOrigin = CGPoint(x: 36, y: 66)
    let masterCtx = createSRGBContext(pixelWidth: 1024, pixelHeight: 1024)
    drawAppIcon(in: masterCtx, pixelSize: 1024)
    ctx.draw(masterCtx.makeImage()!, in: CGRect(origin: boxOrigin, size: CGSize(width: boxSize, height: boxSize)))

    // Outer 1024 canvas boundary (red dashed) & 824 squircle HIG guide (blue dashed)
    ctx.saveGState()
    ctx.setStrokeColor(rgba(220, 50, 60, 0.7))
    ctx.setLineWidth(2)
    ctx.setLineDash(phase: 0, lengths: [8, 6])
    ctx.stroke(CGRect(origin: boxOrigin, size: CGSize(width: boxSize, height: boxSize)))

    let pad = 100.0 / 1024.0 * boxSize
    let innerSize = 824.0 / 1024.0 * boxSize
    ctx.setStrokeColor(rgba(20, 140, 255, 0.7))
    ctx.stroke(CGRect(x: boxOrigin.x + pad, y: boxOrigin.y + pad, width: innerSize, height: innerSize))
    ctx.restoreGState()

    // Draw smaller actual-pixel icons on the dark right panel (256, 128, 64, 32, 16 + 4x nearest-neighbor zoom of 32 & 16)
    let placements: [(sz: Int, x: CGFloat, y: CGFloat)] = [
        (256, 890, 590),
        (128, 1180, 654),
        (64, 890, 460),
        (32, 890, 300),
        (16, 890, 120)
    ]
    for item in placements {
        let sCtx = createSRGBContext(pixelWidth: item.sz, pixelHeight: item.sz)
        drawAppIcon(in: sCtx, pixelSize: item.sz)
        let sImg = sCtx.makeImage()!
        ctx.draw(sImg, in: CGRect(x: item.x, y: item.y, width: CGFloat(item.sz), height: CGFloat(item.sz)))
        if item.sz <= 32 {
            ctx.saveGState()
            ctx.interpolationQuality = .none
            ctx.draw(sImg, in: CGRect(x: item.x + 90, y: item.y - 20, width: CGFloat(item.sz * 5), height: CGFloat(item.sz * 5)))
            ctx.restoreGState()
        }
    }

    try writePNG(ctx, pointSize: NSSize(width: width, height: height), to: outputURL)
}

// MARK: - 4. Main Build Pipeline

func main() throws {
    let fm = FileManager.default
    try fm.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: statusBarDir, withIntermediateDirectories: true)

    // 1. Generate AppIcon.iconset & compile AppIcon.icns via /usr/bin/iconutil
    let tempIconsetURL = fm.temporaryDirectory
        .appendingPathComponent("WheelGlide_\(ProcessInfo.processInfo.globallyUniqueString).iconset", isDirectory: true)
    try fm.createDirectory(at: tempIconsetURL, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tempIconsetURL) }

    let iconSpecs: [(name: String, pointSize: Int, scale: Int)] = [
        ("icon_16x16.png", 16, 1),
        ("icon_16x16@2x.png", 16, 2),
        ("icon_32x32.png", 32, 1),
        ("icon_32x32@2x.png", 32, 2),
        ("icon_128x128.png", 128, 1),
        ("icon_128x128@2x.png", 128, 2),
        ("icon_256x256.png", 256, 1),
        ("icon_256x256@2x.png", 256, 2),
        ("icon_512x512.png", 512, 1),
        ("icon_512x512@2x.png", 512, 2)
    ]

    var master1024Ctx: CGContext?

    for spec in iconSpecs {
        let px = spec.pointSize * spec.scale
        let ctx = createSRGBContext(pixelWidth: px, pixelHeight: px)
        drawAppIcon(in: ctx, pixelSize: px)
        try writePNG(ctx, pointSize: NSSize(width: spec.pointSize, height: spec.pointSize), to: tempIconsetURL.appendingPathComponent(spec.name))
        if px == 1024 {
            master1024Ctx = ctx
        }
    }

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    proc.arguments = ["-c", "icns", tempIconsetURL.path, "-o", icnsOutputURL.path]
    let errPipe = Pipe()
    proc.standardError = errPipe
    try proc.run()
    proc.waitUntilExit()
    if proc.terminationStatus != 0 {
        let errMsg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        throw NSError(domain: "IconGen", code: Int(proc.terminationStatus), userInfo: [
            NSLocalizedDescriptionKey: "iconutil failed: \(errMsg)"
        ])
    }

    // 2. Generate 6 Menu Bar Template PNGs (@1x = 18x18 px, @2x = 36x36 px)
    for state in MenuBarIconState.allCases {
        for scale in [1, 2] {
            let px = 18 * scale
            let suffix = (scale == 2) ? "@2x" : ""
            let outURL = statusBarDir.appendingPathComponent("\(state.rawValue)\(suffix).png")
            let ctx = createSRGBContext(pixelWidth: px, pixelHeight: px)
            drawMenuBarIcon(state: state, in: ctx, scale: scale)
            enforcePureBlackTemplate(ctx)
            try writePNG(ctx, pointSize: NSSize(width: 18, height: 18), to: outURL)
        }
    }

    // 3. Optional Preview & Audit Outputs
    if let previewDir = previewDirURL {
        try fm.createDirectory(at: previewDir, withIntermediateDirectories: true)
        if let master = master1024Ctx {
            try writePNG(master, pointSize: NSSize(width: 1024, height: 1024), to: previewDir.appendingPathComponent("app_icon_preview.png"))
        }
        try generateMenuBarPreviewSheet(to: previewDir.appendingPathComponent("menubar_preview.png"))
    }

    if let auditDir = auditScratchURL {
        try fm.createDirectory(at: auditDir, withIntermediateDirectories: true)
        try generateMultiScaleAuditSheet(to: auditDir.appendingPathComponent("icon_multiscale_audit.png"))
    }

    print("Successfully generated AppIcon.icns and 6 StatusBar template icons.")
}

try main()
