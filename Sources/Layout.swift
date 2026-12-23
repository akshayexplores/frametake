import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Metal
import ImageIO

enum Backdrop: String, CaseIterable, Identifiable, Codable {
    case harbourDawn = "Harbour Dawn", harbourDay = "Harbour Day"
    case harbourDusk = "Harbour Dusk", harbourNight = "Harbour Night"
    case coastDay = "Coastal Day", coastNight = "Coastal Night"
    case dusk = "Dusk", lagoon = "Lagoon", chalk = "Chalk", ink = "Ink"
    case clay = "Clay", moss = "Moss", custom = "Custom"

    static let scenery: [Self] = [.harbourDawn, .harbourDay, .harbourDusk, .harbourNight, .coastDay, .coastNight]
    static var availableScenery: [Self] { scenery.filter { $0.assetURL != nil } }
    static var defaultPreset: Self { Self.harbourDusk.assetURL == nil ? .dusk : .harbourDusk }
    static let colors: [Self] = [.dusk, .lagoon, .chalk, .ink, .clay, .moss]
    var id: Self { self }

    var assetName: String? {
        switch self {
        case .harbourDawn: "harbour-morning"
        case .harbourDay: "harbour-day"
        case .harbourDusk: "harbour-evening"
        case .harbourNight: "harbour-night"
        case .coastDay: "coast-day"
        case .coastNight: "coast-night"
        default: nil
        }
    }

    var assetURL: URL? {
        guard let assetName else { return nil }
        return Bundle.main.url(forResource: assetName, withExtension: "webp", subdirectory: "Backdrops")
    }

    var colors: (CIColor, CIColor) {
        switch self {
        case .dusk, .harbourDusk: (CIColor(red: 0.14, green: 0.12, blue: 0.24), CIColor(red: 0.52, green: 0.34, blue: 0.54))
        case .lagoon, .coastDay: (CIColor(red: 0.06, green: 0.19, blue: 0.24), CIColor(red: 0.26, green: 0.54, blue: 0.50))
        case .chalk, .harbourDay: (CIColor(red: 0.75, green: 0.76, blue: 0.82), CIColor(red: 0.98, green: 0.92, blue: 0.83))
        case .ink, .harbourNight, .coastNight: (CIColor(red: 0.065, green: 0.075, blue: 0.095), CIColor(red: 0.065, green: 0.075, blue: 0.095))
        case .clay, .harbourDawn: (CIColor(red: 0.40, green: 0.20, blue: 0.22), CIColor(red: 0.83, green: 0.56, blue: 0.47))
        case .moss: (CIColor(red: 0.11, green: 0.20, blue: 0.17), CIColor(red: 0.49, green: 0.58, blue: 0.37))
        case .custom: (CIColor(red: 0.21, green: 0.22, blue: 0.39), CIColor(red: 0.21, green: 0.22, blue: 0.39))
        }
    }
}

enum CameraShape: String, CaseIterable, Identifiable, Codable {
    case circle = "Circle", square = "Rounded square"
    var id: Self { self }
}

enum CameraCorner: String, CaseIterable, Identifiable, Codable {
    case bottomLeft = "Bottom left", bottomRight = "Bottom right"
    case topLeft = "Top left", topRight = "Top right"
    var id: Self { self }
    var left: Bool { self == .bottomLeft || self == .topLeft }
    var top: Bool { self == .topLeft || self == .topRight }
}

enum Resolution: Int, CaseIterable, Identifiable, Codable {
    case hd = 720, fullHD = 1080, ultraHD = 2160
    var id: Self { self }
    var label: String { self == .ultraHD ? "4K" : "\(rawValue)p" }
    var size: CGSize { CGSize(width: rawValue * 16 / 9, height: rawValue) }
}

struct Layout {
    var backdrop = Backdrop.dusk
    var image: CIImage?
    var customColor: CIColor?
    var padding = 0.07
    var cameraShape = CameraShape.circle
    var cameraCorner = CameraCorner.bottomRight
    var cameraSize = 0.24
    var mirror = true
}

final class Compositor {
    let context: CIContext
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    init() {
        let options: [CIContextOption: Any] = [.cacheIntermediates: false]
        if let gpu = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: gpu, options: options)
        } else {
            context = CIContext(options: options)
        }
    }

    func frame(screen: CIImage, camera: CIImage?, size: CGSize, layout: Layout) -> CIImage {
        let canvas = CGRect(origin: .zero, size: size)
        let inset = canvas.height * layout.padding
        let available = canvas.insetBy(dx: inset, dy: inset)
        let fitted = place(screen, in: available, fill: false)
        let screenRect = fitted.extent
        var result = background(in: canvas, layout: layout)

        if inset > 0 {
            let radius = min(canvas.height * 0.025, screenRect.height / 4, screenRect.width / 4)
            let shadowRect = screenRect.offsetBy(dx: 0, dy: -canvas.height * 0.012)
            let shadow = rounded(shadowRect, radius: radius, color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.45))
                .applyingGaussianBlur(sigma: canvas.height * 0.015)
            result = clip(fitted, to: screenRect, radius: radius).composited(over: shadow.composited(over: result))
        } else {
            result = fitted.composited(over: result)
        }

        if var camera {
            if layout.mirror {
                camera = camera.transformed(by: CGAffineTransform(scaleX: -1, y: 1))
            }
            let edge = canvas.height * layout.cameraSize
            let margin = canvas.height * 0.035
            let cameraRect = CGRect(
                x: layout.cameraCorner.left ? margin : canvas.width - margin - edge,
                y: layout.cameraCorner.top ? canvas.height - margin - edge : margin,
                width: edge, height: edge
            )
            let border = max(2, canvas.height * 0.004)
            let radius = layout.cameraShape == .circle ? edge / 2 : edge * 0.15
            let rim = rounded(cameraRect.insetBy(dx: -border, dy: -border), radius: radius + border,
                              color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.9))
            let fill = place(camera, in: cameraRect, fill: true)
            result = clip(fill, to: cameraRect, radius: radius).composited(over: rim.composited(over: result))
        }
        return result.cropped(to: canvas)
    }

    func thumbnail(_ frame: CIImage, width: CGFloat = 960) -> CGImage? {
        let ratio = min(1, width / frame.extent.width)
        let scaled = frame.transformed(by: CGAffineTransform(scaleX: ratio, y: ratio))
        return context.createCGImage(scaled, from: scaled.extent.integral)
    }

    func background(in rect: CGRect, layout: Layout) -> CIImage {
        if let image = layout.image {
            return place(image, in: rect, fill: true)
        }
        if let color = layout.customColor {
            return CIImage(color: color).cropped(to: rect)
        }
        let (start, end) = layout.backdrop.colors
        let gradient = CIFilter.linearGradient()
        gradient.point0 = CGPoint(x: 0, y: rect.height)
        gradient.point1 = CGPoint(x: rect.width, y: 0)
        gradient.color0 = start
        gradient.color1 = end
        return gradient.outputImage!.cropped(to: rect)
    }

    private func rounded(_ rect: CGRect, radius: CGFloat, color: CIColor) -> CIImage {
        let filter = CIFilter.roundedRectangleGenerator()
        filter.extent = rect
        filter.radius = Float(radius)
        filter.color = color
        return filter.outputImage!
    }

    private func clip(_ image: CIImage, to rect: CGRect, radius: CGFloat) -> CIImage {
        let filter = CIFilter.blendWithAlphaMask()
        filter.inputImage = image.cropped(to: rect)
        filter.backgroundImage = CIImage(color: .clear).cropped(to: rect)
        filter.maskImage = rounded(rect, radius: radius, color: .white)
        return filter.outputImage!.cropped(to: rect)
    }

    private func place(_ image: CIImage, in rect: CGRect, fill: Bool) -> CIImage {
        let original = image.extent
        let horizontal = rect.width / original.width
        let vertical = rect.height / original.height
        let scale = fill ? max(horizontal, vertical) : min(horizontal, vertical)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let centered = scaled.transformed(by: CGAffineTransform(
            translationX: rect.midX - scaled.extent.midX, y: rect.midY - scaled.extent.midY
        ))
        return fill ? centered.cropped(to: rect) : centered
    }
}

func loadBackdrop(from url: URL, maxPixelSize: Int = 3840) -> CIImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceCreateThumbnailWithTransform: true,
              kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
          ] as CFDictionary) else { return nil }
    return CIImage(cgImage: image)
}
