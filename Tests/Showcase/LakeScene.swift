import CoreGraphics
import Foundation

/// A self-contained illustration. All contours and details are generated
/// from constants and a repeatable sequence. No external image input.
final class LakeScene {
    private let c: CGContext
    private var state: UInt64 = 1009
    private let night: Bool
    private let w: CGFloat = 1280
    private let h: CGFloat = 800

    init(night: Bool, scale: Int = 2) {
        self.night = night
        c = CGContext(data: nil, width: 1280 * scale, height: 800 * scale, bitsPerComponent: 8,
                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.translateBy(x: 0, y: 800 * CGFloat(scale))
        c.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
    }

    private func tint(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: alpha)
    }

    private func detail(_ value: CGFloat = 1) -> CGFloat {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat(state >> 32) / 4294967296 * value
    }

    private func gradient(_ colors: [Int], from: CGFloat, to: CGFloat) {
        let palette = colors.map { tint($0) }
        let ramp = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                              colors: palette as CFArray, locations: nil)!
        c.saveGState()
        c.clip(to: CGRect(x: 0, y: from, width: w, height: to - from))
        c.drawLinearGradient(ramp, start: CGPoint(x: 0, y: from), end: CGPoint(x: 0, y: to), options: [])
        c.restoreGState()
    }

    private func glow(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ rgb: Int, _ alpha: CGFloat) {
        let colors = [tint(rgb, alpha), tint(rgb, alpha * 0.38), tint(rgb, 0)]
        let ramp = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                              colors: colors as CFArray, locations: nil)!
        let p = CGPoint(x: x, y: y)
        c.drawRadialGradient(ramp, startCenter: p, startRadius: 0, endCenter: p, endRadius: radius, options: [])
    }

    private func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ rgb: Int, _ alpha: CGFloat = 1) {
        c.setFillColor(tint(rgb, alpha))
        c.fillEllipse(in: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2))
    }

    private func shape(_ points: [(CGFloat, CGFloat)], _ rgb: Int, _ alpha: CGFloat = 1) {
        c.beginPath()
        for (i, pt) in points.enumerated() {
            if i == 0 { c.move(to: CGPoint(x: pt.0, y: pt.1)) }
            else { c.addLine(to: CGPoint(x: pt.0, y: pt.1)) }
        }
        c.closePath()
        c.setFillColor(tint(rgb, alpha))
        c.fillPath()
    }

    private func ridge(_ keys: [(CGFloat, CGFloat)], _ roughness: CGFloat) -> [(CGFloat, CGFloat)] {
        var points = [keys[0]]
        func interpolate(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat), _ amp: CGFloat) {
            if b.0 - a.0 < 2 { points.append(b); return }
            let middle = ((a.0 + b.0) / 2, (a.1 + b.1) / 2 + (detail() - 0.5) * amp)
            interpolate(a, middle, amp * 0.62)
            interpolate(middle, b, amp * 0.62)
        }
        for i in 1..<keys.count { interpolate(keys[i - 1], keys[i], roughness) }
        return points
    }

    private func fir(_ x: CGFloat, _ y: CGFloat, _ height: CGFloat, _ rgb: Int, _ alpha: CGFloat = 1) {
        let lean = (detail() - 0.5) * 0.08
        var left = [(x + lean * height, y - height)]
        var right: [(CGFloat, CGFloat)] = []
        for i in 1...21 {
            let t = CGFloat(i) / 23
            let width = height * (0.014 + 0.165 * t)
            let yy = y - height * (1 - t)
            let xx = x + lean * height * (1 - t)
            let jitter = 0.019 * height
            left += [(xx - width * 0.38, yy - jitter), (xx - width * (0.72 + detail(0.42)), yy + detail(jitter))]
            right += [(xx + width * 0.38, yy - jitter), (xx + width * (0.72 + detail(0.42)), yy + detail(jitter))]
        }
        shape(left + [(x - height * 0.019, y), (x + height * 0.019, y)] + right.reversed(), rgb, alpha)
    }

    private func mountains(_ keys: [(CGFloat, CGFloat)], _ rgb: Int, _ facet: Int, _ rough: CGFloat, _ trees: CGFloat) {
        let line = ridge(keys, rough)
        shape(line + [(w, 475), (0, 475)], rgb)
        for i in 1..<(keys.count - 1) where keys[i].1 < keys[i - 1].1 && keys[i].1 < keys[i + 1].1 {
            let peak = keys[i]
            let direction: CGFloat = peak.0 < 704 ? 1 : -1
            let shoulder = keys[i + (direction > 0 ? 1 : -1)]
            let descent = shoulder.1 - peak.1
            var face = [peak, shoulder, (peak.0 + direction * 8, peak.1 + descent * 1.5)]
            for j in (1...8).reversed() {
                let t = CGFloat(j) / 9
                face.append((peak.0 + direction * t * (detail(48) - 18), peak.1 + descent * t))
            }
            c.saveGState()
            c.beginPath()
            c.move(to: CGPoint(x: 0, y: 475))
            for point in line { c.addLine(to: CGPoint(x: point.0, y: point.1)) }
            c.addLine(to: CGPoint(x: w, y: 475))
            c.clip()
            shape(face, facet, 0.76)
            c.restoreGState()
        }
        if trees > 0 {
            for point in line where detail() > 0.28 { fir(point.0, point.1 + 3, trees * (0.3 + detail(0.9)), rgb) }
        }
    }

    func draw() -> CGImage {
        let sx: CGFloat = night ? 742 : 682
        let sy: CGFloat = night ? 226 : 293
        gradient(night ? [0x081630,0x173060,0x52518D,0xAD6C9D,0xFFAE91] :
                         [0x29356E,0x7968A6,0xE68699,0xFFB487,0xFFE4A7], from: 0, to: 480)
        glow(sx, sy, 305, night ? 0x93AADB : 0xFFCC68, 0.55)
        glow(sx, sy, 154, night ? 0xF0EFF2 : 0xFFFFB2, 0.55)
        for _ in 0..<(night ? 520 : 110) {
            let x = detail(w), y = detail(night ? 293 : 180)
            let r = 0.2 + detail(0.94)
            oval(x, y, r, r, 0xFFFDE4, detail(0.85))
        }
        if night {
            c.saveGState()
            c.addEllipse(in: CGRect(x: sx - 30, y: sy - 30, width: 60, height: 60))
            c.addEllipse(in: CGRect(x: sx - 18, y: sy - 37, width: 56, height: 56))
            c.clip(using: .evenOdd)
            oval(sx, sy, 30, 30, 0xFFF8DC)
            c.restoreGState()
        } else {
            oval(sx, sy, 49, 49, 0xFFF8D3)
        }
        for (x, y, length) in [(230.0,188.0,295.0),(507,257,178),(1033,221,244),(560,312,198),(824,319,134),(938,135,122)] {
            for _ in 0..<40 {
                let t = detail() * 2 - 1
                let height = (1 - abs(t)) * 16
                oval(x + t * length / 2, y - detail(height), 12 + detail(length / 4),
                     0.3 + detail(2.1), night ? 0xCC8CB5 : 0xFFD6AB, 0.13 + detail(0.2))
            }
        }
        for (x,y,r) in [(506.0,201.0,11.0),(540,211,7),(554,196,5),(468,199,6),(515,223,5)] {
            shape([(x-r,y-4),(x-3,y-3),(x,y),(x+3,y-3),(x+r,y-4),(x+4,y-2),(x,y+2),(x-4,y-2)], 0x2C2B52, 0.85)
        }
        mountains([(0,275),(224,303),(383,226),(474,297),(509,280),(590,354),(665,385),
                   (725,342),(764,361),(859,281),(908,305),(977,233),(1130,336),(1280,227)],
                  night ? 0x665981 : 0xAF7090, night ? 0xA77A98 : 0xFFC4A2, 26, 0)
        mountains([(0,309),(150,287),(310,354),(449,309),(554,375),(616,366),(708,413),
                   (780,381),(851,392),(1000,298),(1280,340)],
                  night ? 0x363D68 : 0x775887, night ? 0x645888 : 0xAE7191, 21, 0)
        mountains([(0,299),(235,344),(308,333),(470,396),(603,416),(720,445),(811,424),
                   (968,365),(1123,346),(1280,290)],
                  night ? 0x202E52 : 0x414776, night ? 0x343D63 : 0x62527F, 16, 10)
        mountains([(0,358),(173,358),(326,404),(438,417),(577,454),(755,465),(985,419),(1280,382)],
                  night ? 0x142B49 : 0x243C60,0x243C60,13,22)
        gradient(night ? [0xAC7196,0x555384,0x2C3C6B,0x101F3C] :
                         [0xFFD399,0xCF8299,0x77669B,0x203E69], from: 465, to: h)
        // Draw a vertically compressed reflection of the painted mountains.
        if let reflection = c.makeImage() {
            c.saveGState()
            c.clip(to: CGRect(x: 0, y: 465, width: w, height: h - 465))
            c.setAlpha(0.51)
            c.draw(reflection, in: CGRect(x: 0, y: 465 - (h - 465) * 0.78, width: w, height: h * 0.78))
            c.restoreGState()
        }
        for _ in 0..<3500 {
            let y = detail(h - 465)
            let x = detail(w)
            oval(x, 465 + y, 1 + detail(20), 0.18 + detail(0.77), detail() > 0.5 ? 0xFFD6B3 : 0x1F284A, detail(0.27))
        }
        for _ in 0..<620 {
            let t = detail()
            let x = sx + (detail() + detail() - 1) * (50 + t * 110)
            oval(x, 465 + 280 * t, 1 + detail(16), 0.35 + detail(0.9), night ? 0xCED1F4 : 0xFFF2B4, 0.76 - t * 0.6)
        }
        let shore = night ? 0x0A1B31 : 0x142F46
        for (left, right, y, height) in [(0.0,483.0,499.0,88.0),(833,1280,531,92)] {
            let edge: CGFloat = left == 0 ? right : left
            for _ in 0..<155 {
                let x = left + detail(right - left)
                let tree = (height * abs(x-edge) / (right-left) + 12) * (0.5 + detail())
                fir(x,y,tree,shore)
                c.saveGState()
                c.translateBy(x: 0, y: y)
                c.scaleBy(x: 1, y: -0.42)
                fir(x,0,tree,shore,0.29)
                c.restoreGState()
            }
            oval((left+right)/2,y, (right-left)/2 + 18, 6, shore)
        }
        // The cabin and its reflection stay clear of the pin's controls.
        shape([(896,487),(936,458),(971,490),(971,530),(896,530)],0x391F35)
        shape([(885,492),(930,451),(944,451),(984,492),(971,488),(936,461),(897,491)],0x11192B)
        shape([(932,453),(976,453),(1013,492),(975,492)],0x713E4D)
        shape([(975,492),(1008,492),(1008,531),(975,531)],0x291F35)
        for x:CGFloat in [910,932,981,994] {
            glow(x+5,507,29,0xFFAA37,0.69)
            c.setFillColor(tint(0xFFCC72))
            c.fill(CGRect(x:x,y:498,width:10,height:16))
            c.setFillColor(tint(0x713748))
            c.fill(CGRect(x:x+4,y:498,width:1,height:16))
            for _ in 0..<25 { oval(x+detail(14),541+detail(48), 2+detail(5),0.5,0xFFCA62,detail(0.66)) }
        }
        for (x,y,t) in [(30.0,719.0,465.0),(101,694,349),(165,683,265),(216,666,167),
                        (241,708,191),(286,688,149),(355,736,133),(1100,710,330),(1164,714,430),
                        (1242,701,390),(1046,696,155),(1001,733,128)] {
            fir(x,y,t,night ? 0x071322 : 0x0C2235)
        }
        shape(ridge([(0,550),(219,625),(389,664),(642,738),(803,701),(960,661),(1280,529)], 21)
              + [(w,h),(0,h)], night ? 0x071322 : 0x0C2235)
        return c.makeImage()!
    }
}
