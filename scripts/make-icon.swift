import AppKit
import CoreGraphics
import Foundation
import ImageIO

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: make-icon.swift <output-icns-path>\n", stderr)
    exit(1)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(
    at: outputURL.deletingLastPathComponent(),
    withIntermediateDirectories: true
)

func srgb(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
        green: CGFloat((hex >> 8) & 0xFF) / 255.0,
        blue: CGFloat(hex & 0xFF) / 255.0,
        alpha: alpha
    )
}

func diamondPath(centerX: CGFloat, centerY: CGFloat, halfW: CGFloat, halfH: CGFloat, corner: CGFloat) -> CGPath {
    let top = CGPoint(x: centerX, y: centerY + halfH)
    let right = CGPoint(x: centerX + halfW, y: centerY)
    let bottom = CGPoint(x: centerX, y: centerY - halfH)
    let left = CGPoint(x: centerX - halfW, y: centerY)
    let path = CGMutablePath()
    path.move(to: CGPoint(x: (top.x + left.x) * 0.5, y: (top.y + left.y) * 0.5))
    path.addArc(tangent1End: top, tangent2End: right, radius: corner)
    path.addArc(tangent1End: right, tangent2End: bottom, radius: corner)
    path.addArc(tangent1End: bottom, tangent2End: left, radius: corner)
    path.addArc(tangent1End: left, tangent2End: top, radius: corner)
    path.closeSubpath()
    return path
}

func renderIcon(size: Int) -> CGImage {
    let s = CGFloat(size)
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("Failed to create CGContext")
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let inset = s * 0.08
    let cardRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cardRadius = s * 0.225
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cardRadius, cornerHeight: cardRadius, transform: nil)

    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    if let bgGrad = CGGradient(
        colorsSpace: space,
        colors: [srgb(0x162635), srgb(0x0C131B)] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: s * 0.2, y: s * 0.92),
            end: CGPoint(x: s * 0.82, y: s * 0.08),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }

    if let aura = CGGradient(
        colorsSpace: space,
        colors: [srgb(0x14B8A6, alpha: 0.34), srgb(0x0EA5E9, alpha: 0.12), srgb(0x000000, alpha: 0.0)] as CFArray,
        locations: [0.0, 0.52, 1.0]
    ) {
        ctx.drawRadialGradient(
            aura,
            startCenter: CGPoint(x: s * 0.5, y: s * 0.58),
            startRadius: 0,
            endCenter: CGPoint(x: s * 0.5, y: s * 0.54),
            endRadius: s * 0.44,
            options: []
        )
    }

    let layers: [(cy: CGFloat, c1: UInt32, c2: UInt32, rimAlpha: CGFloat)] = [
        (0.36, 0x0F4C5C, 0x136F63, 0.22),
        (0.49, 0x0D9488, 0x2DD4BF, 0.36),
        (0.62, 0x5EEAD4, 0x99F6E4, 0.65)
    ]

    for layer in layers {
        let plate = diamondPath(
            centerX: s * 0.5,
            centerY: s * layer.cy,
            halfW: s * 0.255,
            halfH: s * 0.128,
            corner: s * 0.036
        )
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.022), blur: s * 0.045, color: srgb(0x03070B, alpha: 0.52))
        ctx.addPath(plate)
        ctx.setFillColor(srgb(layer.c1))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(plate)
        ctx.clip()
        if let plateGrad = CGGradient(
            colorsSpace: space,
            colors: [srgb(layer.c2), srgb(layer.c1)] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                plateGrad,
                start: CGPoint(x: s * 0.32, y: s * (layer.cy + 0.12)),
                end: CGPoint(x: s * 0.68, y: s * (layer.cy - 0.12)),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        ctx.addPath(plate)
        ctx.setStrokeColor(srgb(0xFFFFFF, alpha: layer.rimAlpha))
        ctx.setLineWidth(max(1.0, s * 0.011))
        ctx.strokePath()
    }

    let dotR = s * 0.024
    let dotRect = CGRect(x: s * 0.5 - dotR, y: s * 0.62 - dotR, width: dotR * 2, height: dotR * 2)
    ctx.setFillColor(srgb(0x0B151E, alpha: 0.85))
    ctx.fillEllipse(in: dotRect)

    ctx.restoreGState()

    let rimRect = cardRect.insetBy(dx: max(0.5, s * 0.006), dy: max(0.5, s * 0.006))
    let rimPath = CGPath(roundedRect: rimRect, cornerWidth: cardRadius, cornerHeight: cardRadius, transform: nil)
    ctx.addPath(rimPath)
    ctx.setStrokeColor(srgb(0xFFFFFF, alpha: 0.16))
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()

    guard let image = ctx.makeImage() else {
        fatalError("Failed to make CGImage")
    }
    return image
}

func encodeIcon(_ image: CGImage, type: String, quality: Double? = nil) -> Data {
    let buffer = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(buffer, type as CFString, 1, nil) else {
        fatalError("Failed to create image destination for \(type)")
    }
    let props: [CFString: Any] = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] } ?? [:]
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        fatalError("Failed to encode \(type)")
    }
    return buffer as Data
}

// Deduplicated icns slots: JPEG 2000 shrinks >=128px artwork sharply while keeping alpha;
// PNG stays smaller and pixel-crisp for tiny <=64px slots.
let entries: [(tag: String, pixels: Int, type: String, quality: Double?)] = [
    ("ic10", 1024, "public.jpeg-2000", 0.78),
    ("ic14", 512, "public.jpeg-2000", 0.78),
    ("ic13", 256, "public.jpeg-2000", 0.78),
    ("ic07", 128, "public.jpeg-2000", 0.78),
    ("ic12", 64, "public.png", nil),
    ("ic11", 32, "public.png", nil),
    ("ic04", 16, "public.png", nil)
]

var chunks = Data()
for entry in entries {
    let payload = encodeIcon(renderIcon(size: entry.pixels), type: entry.type, quality: entry.quality)
    var length = UInt32(payload.count + 8).bigEndian
    chunks.append(Data(entry.tag.utf8))
    chunks.append(Data(bytes: &length, count: 4))
    chunks.append(payload)
}

var icns = Data("icns".utf8)
var totalLength = UInt32(chunks.count + 8).bigEndian
icns.append(Data(bytes: &totalLength, count: 4))
icns.append(chunks)
try icns.write(to: outputURL)
