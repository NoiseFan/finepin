import Foundation

@main
enum RegionFixtureCleanupSmoke {
    private enum Failure: Error { case body, remove, cleanup }

    static func main() {
        var failures = 0
        for bits in 0..<128 {
            let exited = bits & 1 != 0
            let closed = bits & 2 != 0
            let removed = bits & 4 != 0
            let released = bits & 8 != 0
            let guarded = bits & 32 != 0
            let strict = bits & 64 != 0
            let primary: Failure? = bits & 16 != 0 ? .body : nil
            var calls: [String] = []
            var messages: [String] = []
            var observed: Error?
            do {
                try RegionFixtureCleanup.finish(
                    candidateExited: exited, windowClosed: closed, protectedDirectory: guarded, failure: primary, strict: strict,
                    removeDirectory: {
                        calls.append("remove")
                        if !removed { throw Failure.remove }
                    },
                    releaseHandle: {
                        calls.append("close")
                        return released
                    },
                    report: { messages.append($0) }, cleanupError: Failure.cleanup
                )
            } catch { observed = error }
            let clean = exited && closed && removed && released
            let expected: Failure? = strict && !clean ? .cleanup : primary ?? (clean ? nil : .cleanup)
            let first = strict && !clean && primary != nil ? ["ORIGINAL_FAILURE body"] : []
            if calls != (exited ? ["remove", "close"] : ["close"])
                || messages.filter({ $0.hasPrefix("ORIGINAL_FAILURE") }) != first
                || messages.filter({ $0.hasPrefix("CLEANUP_PASS") }) != (clean && guarded ? ["CLEANUP_PASS region-private-directory"] : [])
                || messages.filter({ $0.hasPrefix("CLEANUP_FAILED") }).isEmpty != clean
                || messages.contains("CLEANUP_FAILED candidate=still-running directory=retained") != !exited
                || (observed as? Failure) != expected || (observed == nil) != (expected == nil) {
                print("FAIL bits=\(bits) calls=\(calls) messages=\(messages) error=\(String(describing: observed))")
                failures += 1
            }
        }
        print("RegionFixtureCleanup cases=128 failures=\(failures)")
        if failures != 0 { exit(1) }
    }
}
