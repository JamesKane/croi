import CKernel
import Fmt
import Synchronization

/// The user calls' allocations with the heap failing: each call that makes
/// objects is run with its first, then its second, then each later
/// allocation failing, until it makes none that fails. Every failure must be
/// NO_MEMORY, with nothing left behind. (The growth of a Swift array, which
/// traps, isn't failed: the runtime's allocations pass `HeapFaults` by.)
/// Panics on failure.
enum HeapFaultSelfTest {
    /// What a call under test made, to be undone. (Not a closure: one that
    /// escapes is allocated and counted.)
    private enum Made {
        case object(ObjectPointer)
        case process(ObjectPointer, vmar: ObjectPointer)
        case futex(FutexPointer)
        case wait(ExceptionWaitPointer)
        case context(SchedContextPointer)
        case counters
        case nothing  // already undone

        func undo() {
            switch self {
            case .object(let object): object.release()
            case .process(let process, let vmar):
                vmar.release()
                process.release()
            case .futex(let futex): futex.free()
            case .wait(let wait):  // the thread's reference and the object's
                wait.release()
                wait.release()
            case .context(let context): Scheduler.destroyContext(context)
            case .counters: Pmu.disableThread()
            case .nothing: break
            }
        }
    }

    private static let nothing: Thread.Entry = { _ in 0 }

    static func run(_ console: Uart) {
        var failures = 0
        failures += sweep(console, "port_create") { () throws(Status) in .object(try Ports.create()) }
        failures += sweep(console, "event_create") { () throws(Status) in .object(try EventObject.create()) }
        failures += sweep(console, "counter_create") { () throws(Status) in .object(try Counters.create()) }
        failures += sweep(console, "pager_create") { () throws(Status) in .object(try Pagers.create()) }
        failures += sweep(console, "process_create") { () throws(Status) in
            let made = try Processes.create(job: Processes.rootJob)
            return .process(made.process, vmar: made.vmar)
        }
        failures += sweep(console, "job_create") { () throws(Status) in
            .object(try Processes.createJob(parent: Processes.rootJob))
        }
        do throws(Status) {
            let made = try Processes.create(job: Processes.rootJob)
            failures += sweep(console, "thread_create") { () throws(Status) in
                .object(try Processes.createThread(process: made.process))
            }
            Made.process(made.process, vmar: made.vmar).undo()
        } catch {
            panic("heap faults: no process")
        }
        failures += sweep(console, "handle table") { () throws(Status) in
            let table = try HandleTable()
            let port = try Ports.create()
            let first: UInt32
            do throws(Status) {
                first = try table.add(port, rights: .duplicate)
            } catch {
                port.release()
                throw error
            }
            for _ in 0..<20 { _ = try table.duplicate(first, rights: .sameRights) }
            return .nothing
        }
        failures += sweep(console, "futex record") { () throws(Status) in
            guard let futex = FutexPointer.allocate(aspace: 1, address: 8) else { throw .noMemory }
            return .futex(futex)
        }
        failures += sweep(console, "exception wait") { () throws(Status) in
            guard let wait = ExceptionWaitPointer.allocate() else { throw .noMemory }
            return .wait(wait)
        }
        failures += sweep(console, "account_create") { () throws(Status) in
            .object(try Accounts.create(limit: KernelLayout.pageSize, warning: 0, critical: 0))
        }
        // Most of CPU 0's bound: a failure that kept its admission would have
        // the next try refused.
        failures += sweep(console, "deadline context") { () throws(Status) in
            do throws(AdmissionRefusal) {
                let params = DeadlineParams(capacity: 6_000_000, period: 10_000_000)
                return .context(try Scheduler.admit(params, affinity: 1, account: nil, reservation: 0))
            } catch {
                throw error == .noMemory ? .noMemory : .noResources
            }
        }
        failures += sweep(console, "thread_start") { () throws(Status) in
            do throws(VmError) {
                let handle = try Scheduler.spawn("heapf", extendedState: true, nothing, 0)
                _ = handle.join()
                return .nothing
            } catch {
                throw .noMemory
            }
        }
        if Pmu.kind != UInt32(CROI_PMU_KIND_NONE) {
            failures += sweep(console, "thread counters") { () throws(Status) in
                var events = InlineArray<4, UInt32>(repeating: 0)
                events[0] = UInt32(CROI_PMU_CYCLES)
                try Pmu.enableThread(events, count: 1)
                return .counters
            }
        }
        failures += addPairs(console)
        console.write("  heapf:  ")
        console.write(decimal: UInt64(failures))
        console.write(" failed allocations in user calls, each NO_MEMORY and nothing left\n")
    }

    /// `Syscalls.addPair` (channel_create, eventpair_create, fifo_create,
    /// process_create) with the handle table's slot allocation failing on
    /// the first add, then the second, then neither but the out pointer
    /// unwritable: every failure leaves no object and no handle behind
    /// (the first object, or the first handle, used to leak).
    private static func addPairs(_ console: Uart) -> Int {
        var failed = 0
        do throws(Status) {
            let table = try HandleTable()
            for after in 0...2 {
                let objects = Objects.live.load(ordering: .relaxed)
                let (first, second) = try Channels.create()
                HeapFaults.arm(after: after)
                var status: Status? = nil
                do throws(Status) {
                    try Syscalls.addPair(table, first, second, ChannelObject.defaultRights,
                                         ChannelObject.defaultRights, 0, 0)
                } catch { status = error }
                let fired = HeapFaults.disarm()
                if fired { failed += 1 }
                let expected: Status = fired ? .noMemory : .invalidArgs
                if status != expected { fail(console, "addPair", "answered the wrong status") }
                if table.count != 0 || Objects.live.load(ordering: .relaxed) != objects {
                    fail(console, "addPair", "left a handle or an object behind")
                }
            }
        } catch {
            fail(console, "addPair", "setup")
        }
        return failed
    }

    /// Runs `make` once per allocation it makes, failing that one. The
    /// number of failures.
    private static func sweep(_ console: Uart, _ name: StaticString, _ make: () throws(Status) -> Made) -> Int {
        // One run first, so that slabs and tables it grows are there.
        do throws(Status) { try make().undo() } catch { fail(console, name, "failed with the heap whole") }
        var after = 0
        while true {
            let objects = Objects.live.load(ordering: .relaxed)
            let aspaces = UserAspaces.live.load(ordering: .relaxed)
            let bytes = heap.bytesInUse
            HeapFaults.arm(after: after)
            var status: Status? = nil
            var made: Made? = nil
            do throws(Status) { made = try make() } catch { status = error }
            let fired = HeapFaults.disarm()
            if let made { made.undo() }
            guard fired else {
                if status != nil { fail(console, name, "failed with no allocation failing") }
                return after
            }
            if status != .noMemory { fail(console, name, "an allocation failed and the call didn't say NO_MEMORY") }
            if Objects.live.load(ordering: .relaxed) != objects || UserAspaces.live.load(ordering: .relaxed) != aspaces
                || heap.bytesInUse != bytes {
                fail(console, name, "left something behind")
            }
            after += 1
        }
    }

    private static func fail(_ console: Uart, _ name: StaticString, _ what: StaticString) -> Never {
        console.write("heap fault self-test: ")
        console.write(name)
        console.write(" ")
        console.write(what)
        console.write("\n")
        panic("heap fault self-test")
    }
}
