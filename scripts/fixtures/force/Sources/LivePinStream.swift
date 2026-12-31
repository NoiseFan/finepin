import CoreImage

struct Frame {
    func render(context: CIContext, source: CIImage) -> CGImage? {
        guard let image = context.createCGImage(source, from: source.extent, format: .RGBA8,
                                                colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else {
            return nil
        }
        return image
    }
}
