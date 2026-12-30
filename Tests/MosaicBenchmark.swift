import CoreGraphics
import Darwin
import Foundation

/// Run separately from the correctness suite. Times are for offscreen drawing
/// including the base image and selection controls, not AppKit presentation.
@main
struct MosaicBenchmark {
    static func main() {
        let image = MosaicReference.pattern(3840, 2160)
        print("4K offscreen benchmark: \(ProcessInfo.processInfo.operatingSystemVersionString)")
        for sizes in [[16, 16, 16, 16, 16], [4, 8, 16, 24, 32]] {
            weak var cache: MosaicSource?
            autoreleasepool {
                var generated: [Int] = []
                let source = MosaicSource(image: image) { image, size in
                    generated.append(size)
                    return MosaicSource.sample(image, block: size)
                }
                cache = source
                var document = EditorDocument(crop: image, mosaic: source)
                document.markup.tool = .mosaic
                print("sizes=\(sizes)")
                memory("base")
                for (i, size) in sizes.enumerated() {
                    let rect = CGRect(x: 40 + i * 55, y: 32 + i * 60, width: 3500, height: 1800)
                    autoreleasepool {
                        precondition(source.grid(for: size) != nil)
                        document.markup.commit(ShapeMark(mosaic: rect, block: size), replacing: nil)
                    }
                    memory("commit-\(i + 1) cache=\(source.byteCount)")
                }
                precondition(generated.count == Set(sizes).count)
                for _ in sizes { document.undo() }
                memory("undo-all")
                for _ in sizes { document.redo() }
                memory("redo-all")
                document.markup.style.width = 17
                var drag = ShapeGesture(at: CGPoint(x: 15, y: 15), scale: 0.5, markup: &document.markup,
                                        canCreate: true, imageSize: document.size)!
                precondition(drag.target == .create)
                for factor in [1, 2] {
                    let preview = CGContext(data: nil, width: image.width / factor, height: image.height / factor,
                                            bitsPerComponent: 8, bytesPerRow: 0, space: MosaicReference.space,
                                            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                                                | CGImageAlphaInfo.premultipliedFirst.rawValue)!
                    let scale = 1 / CGFloat(factor)
                    preview.scaleBy(x: scale, y: scale)
                    measure("preview-\(preview.width)x\(preview.height)", count: 100) { i in
                        drag.update(to: CGPoint(x: 3400 + i * 4, y: 1940 + i), shift: false, markup: document.markup)
                        precondition(document.draw(in: preview, gesture: drag, selectionScale: scale))
                        preview.flush()
                    }
                }
                precondition(generated == Array(sizes.prefix(Set(sizes).count)) + [17])
                print("generated=\(generated) cache=\(source.byteCount) preview=\(source.previewBytes)")
                measure("export-3840x2160", count: 30) { _ in
                    precondition(document.renderedImage() != nil)
                }
                precondition(generated.count == Set(sizes).count + 1)
            }
            precondition(cache == nil)
            memory("released=true")
        }
    }

    static func measure(_ stage: String, count: Int, run: (Int) -> Void) {
        let times: [Double] = (0..<count).map { index in
            let start = DispatchTime.now().uptimeNanoseconds
            autoreleasepool { run(index) }
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }
        let stable = times.dropFirst().sorted()
        print(String(format: "%@ n=%d first=%.3f ms stable P50=%.3f ms P95=%.3f ms",
                     stage, count, times[0], stable[stable.count / 2], stable[stable.count * 95 / 100]))
        memory(stage)
    }

    static func memory(_ stage: String) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { value in
            value.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(result == KERN_SUCCESS)
        print(String(format: "%@ footprint=%.2f MiB peak=%.2f MiB", stage,
                     Double(info.phys_footprint) / 1_048_576,
                     Double(info.ledger_phys_footprint_peak) / 1_048_576))
    }
}
