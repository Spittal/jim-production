// Draws the app icon: a simple microphone whose head is Jim's (the cut-out from Jim Box, face.png).
//   scripts/icon/make.sh
// writes JimProduction/AppIcon.icon. The layers are plain; macOS adds the Liquid Glass.
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

let n = 1024.0
let args = CommandLine.arguments
let here = URL(fileURLWithPath: args[1])
let top = "2FD3C0", bottom = "0B6E7F"

// The microphone, in points with y down.
let middle = 512.0
let faceTop = 98.0, faceHeight = 564.0, edge = 10.0
let cradleY = 448.0, cradleRadius = 278.0, line = 46.0
let baseY = 884.0, baseHalf = 132.0

func rgb(_ hex: String) -> [Double] {
    let v = Int(hex, radix: 16)!
    return [v >> 16, v >> 8 & 255, v & 255].map { Double($0) / 255 }
}
func color(_ hex: String, _ alpha: Double = 1) -> CGColor {
    let c = rgb(hex)
    return CGColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: alpha)
}
func canvas(_ draw: (CGContext) -> Void) -> CGImage {
    let c = CGContext(data: nil, width: Int(n), height: Int(n), bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    draw(c)
    return c.makeImage()!
}
func save(_ image: CGImage, _ url: URL) {
    try! NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: url)
}

let stand = canvas { c in
    c.translateBy(x: 0, y: n)
    c.scaleBy(x: 1, y: -1)
    c.setStrokeColor(color("FFFFFF"))
    c.setLineWidth(line)
    c.setLineCap(.round)
    c.move(to: CGPoint(x: middle - cradleRadius, y: cradleY - 40))
    c.addLine(to: CGPoint(x: middle - cradleRadius, y: cradleY))
    c.addArc(center: CGPoint(x: middle, y: cradleY), radius: cradleRadius, startAngle: .pi, endAngle: 0, clockwise: true)
    c.addLine(to: CGPoint(x: middle + cradleRadius, y: cradleY - 40))
    c.move(to: CGPoint(x: middle, y: cradleY + cradleRadius))
    c.addLine(to: CGPoint(x: middle, y: baseY))
    c.move(to: CGPoint(x: middle - baseHalf, y: baseY))
    c.addLine(to: CGPoint(x: middle + baseHalf, y: baseY))
    c.strokePath()
}

let face = NSBitmapImageRep(data: try! Data(contentsOf: here.appending(path: "face.png")))!.cgImage!
let placed = canvas { c in
    let w = faceHeight * Double(face.width) / Double(face.height)
    c.draw(face, in: CGRect(x: middle - w / 2, y: n - faceTop - faceHeight, width: w, height: faceHeight))
}
// The sticker edge of the Jim Box icon, here a plate of glass behind the face.
let grow = CIFilter.morphologyMaximum()
grow.inputImage = CIImage(cgImage: placed)
grow.radius = Float(edge)
let spread = CIContext().createCGImage(grow.outputImage!, from: CGRect(x: 0, y: 0, width: n, height: n))!
let plate = canvas { c in
    let all = CGRect(x: 0, y: 0, width: n, height: n)
    c.clip(to: all, mask: alphaMask(spread))
    c.setFillColor(color("FFFFFF"))
    c.fill(all)
}
/// The image's alpha as a grey mask, for clipping.
func alphaMask(_ image: CGImage) -> CGImage {
    let c = CGContext(data: nil, width: Int(n), height: Int(n), bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    let all = CGRect(x: 0, y: 0, width: n, height: n)
    let filter = CIFilter.colorMatrix()
    filter.inputImage = CIImage(cgImage: image)
    let a = CIVector(x: 0, y: 0, z: 0, w: 1)
    (filter.rVector, filter.gVector, filter.bVector) = (a, a, a)
    filter.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
    filter.biasVector = CIVector(x: 0, y: 0, z: 0, w: 1)
    let plain = CIContext(options: [.workingColorSpace: NSNull()])
    c.draw(plain.createCGImage(filter.outputImage!, from: all, format: .RGBA8, colorSpace: nil)!, in: all)
    return c.makeImage()!
}

func fill(_ hex: String) -> String { "srgb:" + (rgb(hex) + [1]).map { String(format: "%.5f", $0) }.joined(separator: ",") }
func layer(_ name: String, glass: Bool) -> [String: Any] {
    ["name": name, "image-name": name + ".png", "glass": glass]
}
/// Liquid Glass: the system draws the highlights, blur and shadow, for each appearance.
func group(_ name: String, translucency: Double?, _ layers: [[String: Any]]) -> [String: Any] {
    ["name": name, "layers": layers, "specular": true, "shadow": ["kind": "neutral", "opacity": 0.5],
     "translucency": ["enabled": translucency != nil, "value": translucency ?? 0.5]]
}
let icon = URL(fileURLWithPath: args[2]), assets = icon.appending(path: "Assets")
try! FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
save(placed, assets.appending(path: "face.png"))
save(plate, assets.appending(path: "plate.png"))
save(stand, assets.appending(path: "stand.png"))
let doc: [String: Any] = [
    "fill": ["linear-gradient": [fill(top), fill(bottom)],
             "orientation": ["start": ["x": 0.5, "y": 0], "stop": ["x": 0.5, "y": 1]]] as [String: Any],
    "groups": [  // front to back
        group("Head", translucency: nil, [layer("face", glass: false), layer("plate", glass: true)]),
        group("Stand", translucency: 0.4, [layer("stand", glass: true)]),
    ],
    "supported-platforms": ["squares": ["macOS"]],
]
try! JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys]).write(to: icon.appending(path: "icon.json"))
