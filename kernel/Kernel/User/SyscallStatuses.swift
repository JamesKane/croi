import Fmt
import Synchronization

/// Which statuses each system call has returned since boot, kept on boots
/// that run the self-tests and printed after them (`sysst:` lines). ctest's
/// `syscall-statuses` compares the report with tests/syscall-statuses/<arch>.txt
/// (cmake/CheckSyscallStatuses.cmake): a status not listed there is a change
/// of the ABI as a program outside croi's tests sees it. docs/design/user.md
/// says what the record can't see.
enum SyscallStatuses {
    /// By call number. Bit 0: success; bit n: status -n; bit 63: any other
    /// negative result.
    private static let seen = InlineArray<256, Atomic<UInt64>> { _ in Atomic(0) }
    nonisolated(unsafe) private static var recording = false

    /// On when the boot runs the self-tests (lean boots pay nothing).
    static func configure() { recording = SelfTests.enabled }

    static func record(_ number: UInt64, _ result: Int64) {
        // 6 is the test hooks' and 5 the self-test's report: their results
        // are values.
        guard recording, number < 256, number != 5, number != 6 else { return }
        var bit = 0
        if result < 0 {
            bit = result > -63 && Status(rawValue: Int32(result)) != nil ? Int(-result) : 63
        }
        seen[Int(number)].bitwiseOr(1 << UInt64(bit), ordering: .relaxed)
    }

    static func report(_ console: Uart) {
        guard recording else { return }
        var calls: UInt64 = 0
        for number in 0..<256 {
            let mask = seen[number].load(ordering: .relaxed)
            guard mask != 0 else { continue }
            calls += 1
            console.write("  sysst:  ")
            console.write(decimal: UInt64(number))
            for bit in 0..<64 where mask & (1 << UInt64(bit)) != 0 {
                console.write(bit == 0 ? " " : " -")
                console.write(decimal: UInt64(bit))
            }
            console.write("\n")
        }
        console.write("  sysst:  end ")
        console.write(decimal: calls)
        console.write("\n")
    }
}
