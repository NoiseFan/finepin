import Foundation

@main
enum RegionInputTimingSmoke {
    static func main() {
        typealias Sample = (TimeInterval, TimeInterval, TimeInterval)
        var failures = 0
        var cases = 0
        func check(_ label: String, _ samples: [Sample], expected: Bool, reads: Int, changedAt: Int? = nil) {
            var index = 0
            var checks = 0
            let matched = RegionInputTiming.matches(10...20, read: {
                defer { index += 1 }
                return index < samples.count ? samples[index] : (0, .nan, 0)
            }, unchanged: {
                checks += 1
                return checks != changedAt
            })
            cases += 1
            if matched != expected || index != reads {
                failures += 1
                print("FAIL \(label) expected=\(expected)/\(reads) actual=\(matched)/\(index)")
            }
        }

        // Each triple is uptime before the read, age returned, uptime after.
        // The first and second intervals straddle opposite dispatch edges.
        let lower: Sample = (39, 30, 43) // 9...13
        let upper: Sample = (52, 40, 61) // 12...21
        let inside: Sample = (72, 60, 73)
        check("first-read", [inside], expected: true, reads: 1)
        check("exact-edges", [(40, 30, 50)], expected: true, reads: 1)
        check("intersect", [lower, upper], expected: true, reads: 2)
        check("third-read", [lower, (49, 40, 54), inside], expected: true, reads: 3)
        check("before", [(38, 30, 39), inside], expected: false, reads: 1)
        check("after", [(51, 30, 52), inside], expected: false, reads: 1)
        check("outside-on-reread", [lower, (47, 40, 49), inside], expected: false, reads: 2)
        check("disjoint", [lower, (55, 40, 56)], expected: false, reads: 2)
        check("still-uncertain", [lower, (49, 40, 54), (69, 60, 73), inside], expected: false, reads: 3)
        check("changed-before-reread", [lower, upper], expected: false, reads: 1, changedAt: 1)
        check("changed-after-reread", [lower, upper], expected: false, reads: 2, changedAt: 2)
        check("invalid-age", [(.zero, .nan, 30)], expected: false, reads: 1)
        check("invalid-second-age", [lower, (52, .infinity, 53)], expected: false, reads: 2)
        check("negative-age", [(10, -1, 11)], expected: false, reads: 1)
        check("reversed-clock", [(44, 30, 42)], expected: false, reads: 1)
        print("RegionInputTiming cases=\(cases) failures=\(failures)")
        if failures != 0 { exit(1) }
    }
}
