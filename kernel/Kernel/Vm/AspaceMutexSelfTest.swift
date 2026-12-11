import CKernel
import Fmt
import Synchronization

/// Boot self-test for the address-space lock being a Mutex (Zircon's VMAR
/// lock is one): interrupts stay on under it, its holder stays on its CPU
/// though it sleeps and another CPU is idle, a second taker blocks (and a
/// try fails), and a fault taken with interrupts masked doesn't wait.
/// Panics on failure.
enum AspaceMutexSelfTest {
    nonisolated(unsafe) private static var aspace: UInt64 = 0
    private static let held = Atomic<Int>(0)
    private static let stop = Atomic<Bool>(false)
    private static let interruptsOn = Atomic<Bool>(false)

    static func run(_ console: Uart) {
        guard Smp.count > 1 else {
            console.write("  aspace mutex: skipped (one CPU)\n")
            return
        }
        do throws(VmError) {
            let a = try UserAspace()
            aspace = a.record.address
            held.store(0, ordering: .relaxed)
            stop.store(false, ordering: .relaxed)
            let holder = try Scheduler.spawn("amx-holder", holderEntry, 0)
            while held.load(ordering: .acquiring) == 0 { arch_spin_pause() }
            // Its CPU is busy from now on: unpinned, it would wake on the
            // idle one.
            let busy = try Scheduler.spawn("amx-busy", cpu: Int(held.load(ordering: .relaxed)) - 1, busyEntry, 0)
            guard !a.record.pointee.lock.tryLock() else { panic("aspace mutex: taken twice") }
            guard holder.join() == 0 else { panic("aspace mutex: the holder moved, or ran with interrupts masked") }
            stop.store(true, ordering: .relaxed)
            _ = busy.join()
            guard a.record.pointee.lock.tryLock() else { panic("aspace mutex: not free after unlock") }
            a.record.pointee.lock.unlock()
            // The fault handler with interrupts masked (mayBlock false)
            // doesn't wait for a held lock: it fails.
            a.record.pointee.lock.lock()
            Scheduler.setAspace(a.record)
            let resolved = UserAspaces.handleFault(at: UserLayout.base + 0x1000, write: false, execute: false,
                                                   mayBlock: false)
            Scheduler.setAspace(nil)
            a.record.pointee.lock.unlock()
            guard !resolved else { panic("aspace mutex: a masked fault resolved under the lock") }
        } catch {
            panic("aspace mutex: setup failed")
        }
        console.write("  aspace mutex: interrupts on under it, its holder pinned to its CPU, a try fails while held\n")
    }

    private static let holderEntry: Thread.Entry = { _ in
        let record = UserAspacePointer(address: aspace)
        record.pointee.lock.lock()
        let cpu = Int(Cpu.current)
        interruptsOn.store(arch_interrupts_enabled(), ordering: .relaxed)
        held.store(cpu + 1, ordering: .releasing)
        var moved = 0
        for _ in 0..<20 {
            Scheduler.sleep(until: Clock.now() + 500_000)
            if Int(Cpu.current) != cpu { moved = 1 }
        }
        record.pointee.lock.unlock()
        return moved | (interruptsOn.load(ordering: .relaxed) ? 0 : 2)
    }

    private static let busyEntry: Thread.Entry = { _ in
        while !stop.load(ordering: .relaxed) { arch_spin_pause() }
        return 0
    }
}
