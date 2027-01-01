// The candidate can still write after a failed termination. Keep its directory
// for inspection, but always release the runner's handle and preserve the first error.
enum RegionFixtureCleanup {
    static func finish(candidateExited: Bool, windowClosed: Bool, protectedDirectory: Bool, failure: Error?, strict: Bool,
                       removeDirectory: () throws -> Void, releaseHandle: () -> Bool,
                       report: (String) -> Void, cleanupError: Error) throws {
        var cleaned = candidateExited && windowClosed
        if candidateExited {
            do {
                try removeDirectory()
            } catch {
                cleaned = false
                report("CLEANUP_FAILED directory=unverified-or-not-removed")
            }
        } else {
            report("CLEANUP_FAILED candidate=still-running directory=retained")
        }
        if !releaseHandle() {
            cleaned = false
            report("CLEANUP_FAILED directory=handle-not-closed")
        }
        if !windowClosed { report("CLEANUP_FAILED window=still-visible") }
        if cleaned && protectedDirectory { report("CLEANUP_PASS region-private-directory") }
        // A strict stage must stop as blocked on cleanup failure, even if its
        // business assertion failed first. Keep that original diagnostic.
        if strict && !cleaned {
            if let failure { report("ORIGINAL_FAILURE \(failure)") }
            throw cleanupError
        }
        if let failure { throw failure }
        if !cleaned { throw cleanupError }
    }
}
