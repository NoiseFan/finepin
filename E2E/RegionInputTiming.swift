import Foundation

enum RegionInputTiming {
    // A read of the last event's age happens somewhere between two clock
    // samples. If that interval straddles the dispatch boundary, intersect
    // observations of the same event. Never clip a sample to fit dispatch.
    static func matches(_ dispatch: ClosedRange<TimeInterval>,
                        read: () -> (begin: TimeInterval, age: TimeInterval, end: TimeInterval),
                        unchanged: () -> Bool) -> Bool {
        var lower = -TimeInterval.infinity
        var upper = TimeInterval.infinity
        for attempt in 0..<3 {
            let (begin, age, end) = read()
            guard age.isFinite, age >= 0, begin.isFinite, end.isFinite, begin <= end else { return false }
            lower = max(lower, begin - age)
            upper = min(upper, end - age)
            guard lower <= upper, lower <= dispatch.upperBound, upper >= dispatch.lowerBound else { return false }
            if dispatch.contains(lower), dispatch.contains(upper) {
                return attempt == 0 || unchanged()
            }
            guard unchanged() else { return false }
        }
        return false
    }
}
