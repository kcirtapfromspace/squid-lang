// Compare decoded sRGB pixels, ignoring PNG timestamps and encoding differences.
import AppKit

func pixels(_ path: String) -> (Int, Int, [UInt8]) {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let img = NSBitmapImageRep(data: data)?.cgImage else {
        fatalError("Cannot read \(path)")
    }
    let width = img.width, height = img.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(img, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return (width, height, bytes)
}

var failed = false
let modes = ["light", "dark", "library-light", "library-dark"]
for mode in modes {
    let path = CommandLine.arguments[1] + "/" + mode + ".png"
    guard FileManager.default.fileExists(atPath: path) else {
        print("Missing reference image at \(path)")
        failed = true
        continue
    }
    let (w, h, a) = pixels(CommandLine.arguments[1] + "/" + mode + ".png")
    let (x, y, b) = pixels(CommandLine.arguments[2] + "/" + mode + ".png")
    if x != w || y != h {
        print("\(mode) dimensions differ, \(w)×\(h) and \(x)×\(y)")
        failed = true
        continue
    }
    var different = 0
    for i in stride(from: 0, to: a.count, by: 4) {
        if a[i] != b[i] || a[i+1] != b[i+1] || a[i+2] != b[i+2] || a[i+3] != b[i+3] {
            different += 1
        }
    }
    print("\(mode) \(different) changed pixels out of \(w*h)")
    if different != 0 { failed = true }
}
exit(failed ? 1 : 0)
