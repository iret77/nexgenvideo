import CoreImage
import CoreVideo

/// Converts decoded frames to Rec. 709. AVFoundation hands frames of other SDR color spaces, such as standard
/// definition video, to a custom compositor unconverted.
enum SourceColorConformer {
    private static let rec709Attachments: [CFString: CFString] = [
        kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
        kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
        kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
    ]
    private static let rec709Space = CVImageBufferCreateColorSpaceFromAttachments(rec709Attachments as CFDictionary)?
        .takeRetainedValue()
    private static let context: CIContext = {
        let options: [CIContextOption: Any] = [.cacheIntermediates: false]
        if let device = VideoRenderContext.device { return CIContext(mtlDevice: device, options: options) }
        return CIContext(options: options)
    }()

    static func rec709(_ buffer: CVPixelBuffer) -> CVPixelBuffer {
        guard let sourceSpace = foreignColorSpace(of: buffer), let rec709Space else { return buffer }
        let attributes: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true,
                                           kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()]
        var converted: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer),
                                  kCVPixelFormatType_32BGRA, attributes as CFDictionary, &converted) == kCVReturnSuccess,
              let converted else { return buffer }
        let image = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: sourceSpace])
        context.render(image, to: converted, bounds: image.extent, colorSpace: rec709Space)
        return converted
    }

    private static func foreignColorSpace(of buffer: CVPixelBuffer) -> CGColorSpace? {
        guard let attachments = CVBufferCopyAttachments(buffer, .shouldPropagate) as? [CFString: Any],
              let primaries = attachments[kCVImageBufferColorPrimariesKey] as? String,
              let transfer = attachments[kCVImageBufferTransferFunctionKey] as? String,
              primaries != kCVImageBufferColorPrimaries_ITU_R_709_2 as String
                || transfer != kCVImageBufferTransferFunction_ITU_R_709_2 as String
        else { return nil }
        return CVImageBufferCreateColorSpaceFromAttachments(attachments as CFDictionary)?.takeRetainedValue()
    }
}
