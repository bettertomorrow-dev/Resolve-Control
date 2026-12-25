import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Run from the checkout with: swift scripts/build-app-icon.swift
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let resources = root.appendingPathComponent("resources")
let artwork = resources.appendingPathComponent("ResolveControlIcon.png")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard let source = CGImageSourceCreateWithURL(artwork as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      image.width == 1024, image.height == 1024 else {
    fail("Expected a 1024 × 1024 ResolveControlIcon.png.")
}

func canvas(_ size: Int) -> CGContext {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fail("Could not allocate an icon canvas.")
    }
    context.clear(CGRect(x: 0, y: 0, width: size, height: size))
    context.interpolationQuality = .high
    return context
}

// Keep the supplied artwork centered and unwarped inside a rounded macOS tile.
let masked = canvas(1024)
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
masked.addPath(CGPath(roundedRect: tile, cornerWidth: 178, cornerHeight: 178, transform: nil))
masked.clip()
masked.draw(image, in: tile)
guard let master = masked.makeImage() else { fail("Could not mask the icon.") }

let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let iconset = temporary.appendingPathComponent("ResolveControl.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: temporary) }
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let image = canvas(pixels)
        image.draw(master, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        let suffix = scale == 2 ? "@2x" : ""
        let file = iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        guard let raster = image.makeImage(),
              let png = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            fail("Could not create \(file.lastPathComponent).")
        }
        CGImageDestinationAddImage(png, raster, nil)
        guard CGImageDestinationFinalize(png) else { fail("Could not write \(file.lastPathComponent).") }
    }
}

let output = resources.appendingPathComponent("ResolveControl.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fail("iconutil could not assemble the icon.") }
