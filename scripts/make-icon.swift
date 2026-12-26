import AppKit
import CoreGraphics
import Foundation
import ImageIO

let arguments = CommandLine.arguments
if arguments.count != 2 {
    fputs("Usage: make-icon.swift <output-icns-path>\n", stderr)
    exit(1)
}
let output = URL(fileURLWithPath: arguments[1])
let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("assets/brand/icon.png")
guard let provider = CGImageSourceCreateWithURL(source as CFURL, nil),
      let master = CGImageSourceCreateImageAtIndex(provider, 0, nil) else {
    fputs("Missing approved brand icon: \(source.path)\n", stderr)
    exit(1)
}
try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)

func render(_ size: Int) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                              bytesPerRow: size * 4, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fatalError("Failed to create icon context")
    }
    ctx.interpolationQuality = .high
    ctx.draw(master, in: CGRect(x: 0, y: 0, width: size, height: size))
    guard let image = ctx.makeImage() else { fatalError("Failed to render icon") }
    return image
}

func encode(_ image: CGImage, uti: String) -> Data {
    let bytes = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(bytes, uti as CFString, 1, nil) else {
        fatalError("Failed to create image encoder for \(uti)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("Failed to encode \(uti)") }
    return bytes as Data
}

let entries: [(String, Int)] = [("ic10", 1024), ("ic14", 512), ("ic13", 256), ("ic07", 128), ("ic12", 64), ("ic11", 32), ("ic04", 16)]
var chunks = Data()
for (tag, size) in entries {
    let uti = size >= 128 ? "public.jpeg-2000" : "public.png"
    let payload = encode(render(size), uti: uti)
    var length = UInt32(payload.count + 8).bigEndian
    chunks.append(Data(tag.utf8))
    chunks.append(Data(bytes: &length, count: 4))
    chunks.append(payload)
}
var icon = Data("icns".utf8)
var total = UInt32(chunks.count + 8).bigEndian
icon.append(Data(bytes: &total, count: 4))
icon.append(chunks)
try icon.write(to: output)
