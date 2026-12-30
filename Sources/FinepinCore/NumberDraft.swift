/// The integer form of NumberInput used by screenshot settings. Keep the
/// entire draft until confirmation, truncating fractions before validation.
struct NumberDraft {
    enum Issue: Equatable { case required, overflow, range }
    let range: ClosedRange<Int>
    private(set) var value: Int
    private(set) var text: String
    private(set) var issue: Issue?
    private var dirty = false

    init(value: Int, range: ClosedRange<Int>) {
        self.range = range
        self.value = value
        text = String(value)
    }

    static func normalize(_ text: String) -> String? {
        var point = false
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 48...57: result.unicodeScalars.append(scalar)
            case 0xFF10...0xFF19: result.append(String(scalar.value - 0xFF10))
            case 46 where !point:
                point = true
                result.append(".")
            default: return nil
            }
        }
        return result
    }

    @discardableResult
    mutating func edit(_ replacement: String) -> Bool {
        guard let next = Self.normalize(replacement), next != text else { return false }
        text = next
        issue = nil
        dirty = true
        return true
    }

    private var integer: Int? {
        if text.isEmpty || text == "." { return nil }
        return text.first == "." ? 0 : Int(text.prefix { $0 != "." })
    }

    mutating func confirm(final: Bool = true) -> Int? {
        guard dirty, final || !text.isEmpty else { return nil }
        guard let number = integer else {
            issue = text.isEmpty || text == "." ? .required : .overflow
            return nil
        }
        guard range.contains(number) else { issue = .range; return nil }
        let changed = number != value
        value = number
        cancel()
        return changed ? number : nil
    }

    mutating func step(by amount: Int) -> Int? {
        let (next, overflow) = (integer ?? value).addingReportingOverflow(amount)
        let bounded = min(range.upperBound, max(range.lowerBound, overflow ? Int.max : next))
        edit(String(bounded))
        return confirm()
    }

    mutating func cancel() {
        issue = nil
        dirty = false
        text = String(value)
    }

    mutating func reload(_ newValue: Int) {
        if value != newValue { self = NumberDraft(value: newValue, range: range) }
    }
}

/// Start the interval at the edit event. An old wait can already be over when
/// the new edit cancels it, so recheck ownership on the same actor as commit.
@MainActor
final class NumberCommitTimer {
    typealias Instant = ContinuousClock.Instant
    private let now: () -> Instant
    private let wait: (Instant) async throws -> Void
    private var pending: Task<Void, Never>?
    private var version: UInt64 = 0

    init(now: @escaping () -> Instant = { .now },
         wait: @escaping (Instant) async throws -> Void = { try await Task.sleep(until: $0, clock: .continuous) }) {
        self.now = now
        self.wait = wait
    }

    func cancel() {
        version &+= 1
        pending?.cancel()
        pending = nil
    }

    @discardableResult
    func schedule(_ commit: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        cancel()
        let deadline = now().advanced(by: .milliseconds(400))
        let task = Task { [weak self, version, now, wait] in
            if now() < deadline {
                do { try await wait(deadline) } catch { return }
            }
            guard !Task.isCancelled, let self, self.version == version else { return }
            self.pending = nil
            commit()
        }
        pending = task
        return task
    }
}
