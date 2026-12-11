import CKernel
import Fmt
import Synchronization

/// Boot self-test for applying a deadline profile to a thread that has one:
/// admission doesn't count the context being replaced (B054), and a mask
/// alone that leaves out the CPU its deadline was admitted on is refused
/// with the thread keeping its mask (B081). Panics on failure.
enum ProfileReapplySelfTest {
    private static let stop = Atomic<Bool>(false)

    static func run(_ console: Uart) {
        stop.store(false, ordering: .relaxed)
        do throws(VmError) {
            let handle = try Scheduler.spawn("reapply", cpu: 0, sleeper, 0)
            let thread = handle.thread
            let pinned: UInt64 = 1  // CPU 0 only
            // 60% of CPU 0: 6 ms of every 10.
            let params = DeadlineParams(capacity: 6_000_000, deadline: 10_000_000, period: 10_000_000)
            let first = try admitOne(params, pinned, replacing: nil)
            Scheduler.applyProfile(thread, weight: nil, context: first, affinity: pinned)
            // A second 60% on that CPU doesn't fit beside the first...
            var refused = false
            do throws(AdmissionRefusal) {
                _ = try SchedContext(deadline: params, affinity: pinned)
            } catch { refused = true }
            guard refused else { panic("profile reapply: 120% of a CPU admitted") }
            // ...but does as its replacement.
            let second = try admitOne(params, pinned, replacing: thread)
            Scheduler.applyProfile(thread, weight: nil, context: second, affinity: pinned)
            if Smp.count > 1 {
                guard !Scheduler.applyProfile(thread, weight: nil, context: nil, affinity: 1 << 1) else {
                    panic("profile reapply: a mask without its admitted CPU was applied")
                }
                guard Scheduler.applyProfile(thread, weight: nil, context: nil, affinity: 0b11) else {
                    panic("profile reapply: a mask with its admitted CPU was refused")
                }
            }
            // Back to fair: its context goes, and the 60% with it.
            Scheduler.applyProfile(thread, weight: Profile.weight(priority: Thread.defaultPriority), context: nil,
                                   affinity: nil)
            stop.store(true, ordering: .relaxed)
            _ = handle.join()
        } catch {
            panic("profile reapply: setup failed")
        }
        console.write("  profile reapply: replaced context not counted, a mask without its CPU refused\n")
    }

    private static let sleeper: Thread.Entry = { _ in
        while !stop.load(ordering: .relaxed) { Scheduler.sleep(until: Clock.now() + 1_000_000) }
        return 0
    }

    private static func admitOne(_ params: DeadlineParams, _ mask: UInt64,
                                 replacing: ThreadPointer?) throws(VmError) -> SchedContext {
        do throws(AdmissionRefusal) {
            return try SchedContext(deadline: params, affinity: mask, replacing: replacing)
        } catch {
            panic("profile reapply: admission refused")
        }
    }
}
