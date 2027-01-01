import CoreGraphics

struct PanelOcclusionPixelReport: CustomStringConvertible, Equatable {
    let width: Int
    let height: Int
    let opaquePixels: Int
    let nonOpaquePixels: Int
    let nonBlackPixels: Int
    let yellowPixels: Int
    let greenPixels: Int
    let yellowDashColumns: Int
    let yellowAlternatingColumns: Int
    let centerYellowAlternatingColumns: Int

    var description: String {
        "size=\(width)x\(height) opaque=\(opaquePixels) nonOpaque=\(nonOpaquePixels) nonBlack=\(nonBlackPixels) yellow=\(yellowPixels) green=\(greenPixels) dashColumns=\(yellowDashColumns) alternating=\(yellowAlternatingColumns) centerAlternating=\(centerYellowAlternatingColumns)"
    }
}

enum PanelOcclusionPixelEvidence {
    static func validOpaqueFrame(_ report: PanelOcclusionPixelReport) -> Bool {
        report.opaquePixels == report.width * report.height && report.nonOpaquePixels == 0
    }

    static func acceptsNoOutline(_ report: PanelOcclusionPixelReport) -> Bool {
        validOpaqueFrame(report) && report.nonBlackPixels * 10 >= report.width * report.height
            && report.yellowPixels == 0 && report.greenPixels == 0
    }

    static func acceptsYellowOutline(_ report: PanelOcclusionPixelReport) -> Bool {
        validOpaqueFrame(report) && report.yellowPixels >= 4
            && report.centerYellowAlternatingColumns == 2
    }

    static func inspect(_ image: CGImage) -> PanelOcclusionPixelReport? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                        | CGBitmapInfo.byteOrder32Big.rawValue) else {
            return nil
        }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var opaque = 0
        var nonOpaque = 0
        var nonBlack = 0
        var yellow = 0
        var green = 0
        var yellowRows = Array(repeating: 0, count: width)
        var yellowPattern = Array(repeating: [Bool](repeating: false, count: height), count: width)
        for index in 0..<(width * height) {
            let pixel = pixels + index * 4
            let red = Int(pixel[0])
            let greenValue = Int(pixel[1])
            let blue = Int(pixel[2])
            let alpha = Int(pixel[3])
            guard alpha > 0 else { continue }
            if alpha == 255 { opaque += 1 } else { nonOpaque += 1 }
            if red > 4 || greenValue > 4 || blue > 4 { nonBlack += 1 }
            if alpha == 255, red >= 190, greenValue >= 145, blue <= 95 {
                yellow += 1
                yellowRows[index % width] += 1
                yellowPattern[index % width][index / width] = true
            }
            if alpha == 255, greenValue > 120, greenValue > red + 50, greenValue > blue + 30 { green += 1 }
        }
        let dashColumns = yellowRows.filter { $0 >= 4 }.count
        let alternating = yellowPattern.filter { rows in
            let transitions = zip(rows, rows.dropFirst()).filter { $0 != $1 }.count
            return rows.contains(true) && rows.contains(false) && transitions >= 2
        }.count
        let centerColumns = [max(0, width / 2 - 1), min(width - 1, width / 2)]
        let centerAlternating = Set(centerColumns).filter { column in
            let rows = yellowPattern[column]
            let matchesPhase = (0..<10).contains { phase in
                rows.enumerated().allSatisfy { index, value in value == ((index + phase) % 10 < 6) }
            }
            return yellowRows[column] >= 4 && matchesPhase
        }.count
        return PanelOcclusionPixelReport(width: width, height: height, opaquePixels: opaque,
                                         nonOpaquePixels: nonOpaque, nonBlackPixels: nonBlack,
                                         yellowPixels: yellow, greenPixels: green,
                                         yellowDashColumns: dashColumns,
                                         yellowAlternatingColumns: alternating,
                                         centerYellowAlternatingColumns: centerAlternating)
    }
}
