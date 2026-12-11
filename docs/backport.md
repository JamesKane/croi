# Backports from VectraOS

VectraOS imported croi at dc4cf67 (its e9d7691d) and kept fixing it. This
is what croi still needs, read from VectraOS's main line up to 2026-12-11 (`8ca7b924` for the section below).

How to read it:

- Findings come from reading code. Nothing here was built or reproduced.
  "confirmed-in-code" means the bug was seen in croi's source; each is
  still to be reproduced or tested when it is fixed.
- "ABI" marks a fix that changes a syscall status or behaviour: the seam
  rule makes that a separate decision.
- "clean" means VectraOS's patch (or the relevant hunk) applies; "needs
  adapting" means it was written against code croi lacks.
- Rows from different passes can overlap; merge them when picked up.
- A backport commit says so with a `Backport-of: <hash>` trailer.

## Since the inventory (read again 2026-12-11, after the repin)

Zircon reference repinned to `986afef0` (CLAUDE.md); every behaviour
matched so far still holds there (zircon-divergences.md lists them).
VectraOS moved on after the inventory was read (to `8ca7b924`):

- **D221 — Done in croi (2026-12-11, following Zircon):** the address space's lock is a Mutex that pins its holder (without VectraOS's fast path), and the mapping cap is gone. VectraOS's description follows.
- **D221, `114b8401` (merged `e80a3b95`): an address space's lock is the
  kernel Mutex**, with a fast path (one word, exchange only; the
  scheduler lock only when contended) and a pin so the holder stays on its
  CPU (TLB flushes are by the current CPU). Long maps, unmaps, protects,
  teardown and harvest are then long syscalls, not a CPU held with
  interrupts masked. Zircon's is a blocking mutex too, so this moves croi
  toward it, and it is the root-cause answer to B026/B027 (work a program
  sizes under a SpinLock). It is a design change, not a patch: the Mutex
  rewrite (`lib/mutexlife`, with a model check of every order of three
  threads), `mayRun`/`place` pinning, a fault taken masked answering
  SHOULD_WAIT, a debug check that no Mutex is taken under a SpinLock. Cost
  VectraOS accepted: process spawn 3% slower. **A decision for the owner
  before it is started; B026, B027 and B028 are the smaller alternatives.**
- Its review classes (docs/review.md) are the checklist for croi's own
  subsystems, which no backport covers: recursion over what a program
  builds, a pointer read under a lock and used after it, an error path
  past a side effect, work a program sizes under a SpinLock, a safety net
  that isn't there. Done here for the rows above; not yet for sockets,
  FIFOs, streams, events and the clock objects.
- VectraOS's own "left open, by choice" list (roadmap.md, 2026-12-10 and
  2026-12-11): UniqueArray growth traps on an empty heap (as croi's does
  now, see memory.md); single-step set at THREAD_STARTING isn't armed;
  `setCachePolicy` can lose a mapping's bytes to an old dirty line.

## Done

b14cec12, f8508155, bf6b7fe4, 8438a585 (self-tests), 5c669ab2 (arm64
traps), 39bd5191 (sampler stack walk).

Use-after-frees (2026-12-11): the rows from 92628637 (`pmt_unpin`,
reproduced: check 753 panicked), 1d7fc76a (`raise`'s exception channels),
23fb61fe (`vmoGone`'s pager) and e0226dbf (ZERO_CHILDREN's object). The
last three are races, fixed by reading and not reproduced here (VectraOS
has kernel self-tests that stage them, not ported). Every other
`tryRetain` in the kernel was checked and runs under a lock.

## Lessons: what to ask of every component

From VectraOS's component review (its docs/review.md):

- Is every walk over a user-built tree or chain a loop, or its depth capped?
- Is each reference taken before the lock that found it drops?
- After each `try`, what has already been done that nothing undoes?
- Is each walk with interrupts masked bounded, over what exists rather than
  over a range?
- Does the failure a claim relies on ("this traps") happen on every arch?
- Arithmetic on values from user space or a device: checked or wrapping,
  never trapping.
- What if this changes while the thing is running, queued or waiting?

## Ported: the safety nets (2026-12-11)

VectraOS's record of each syscall's statuses and its frozen ABI facts are in
croi (`syscall-statuses`, `abi-facts`; docs/design/user.md), and its
`PrecedenceChecks` (which of two errors wins, how far a batch goes) as
usertest mode 19, for ports, tasks, channels and handle_close_many.

## Not covered by any backport

VectraOS cut or redesigned sockets, FIFOs, streams, events and signals,
the channel `_etc` calls and clocks, so its review never looked at croi's.
Review them against the questions above.

The design notes were not diffed against VectraOS's for fixes the commit
scan missed.

## Counts

| Severity | Fixes | Confirmed in code |
|---|---|---|
| 1: user-reachable panic, memory unsafety, security | 19 | 15 |
| 2: hang, deadlock, leak, lost data | 25 | 25 |
| 3: wrong result or hardware-only | 51 | 43 |
| 4: flaky self-test or tooling | 11 | 7 |
| 5: performance (needs a bench; no KVM on this Mac) | 19 | 15 |

## Severity 1: user-reachable panic, memory unsafety, security

| Id | From | Arch | Bug | croi | Confidence | ABI | Patch |
|---|---|---|---|---|---|---|---|
| B001 | 04965650 | all | **Done.** PROCESS_MAPS emit() recurses once per VMAR nesting level, so a process that nests about 20 VMARs overflows the 16 KiB kernel stack and panics | kernel/Kernel/User/InfoTopics.swift:417 | confirmed-in-code | no | needs adapting |
| B002 | 0938bc2f | arm64/rv64 | **Done.** Creating more than 255 live address spaces runs out of ASIDs and panics the kernel | kernel/Kernel/Vm/UserAspace.swift:909 | confirmed-in-code | yes | needs adapting |
| B003 | 0938bc2f | all | **Mostly done** (UniqueArray growth, pager page states: memory.md). Kernel heap exhaustion panics instead of failing NO_MEMORY on user-reachable creation paths: handle table, wait queues (channel call, futex, port, thread objects), memory account, scheduling context, thread record and xstate Also: Handle table slot growth is a UniqueArray append that traps on heap exhaustion instead of returning NO_MEMORY | kernel/Kernel/Object/HandleTable.swift:37 (Sched/Thread.swift:282, Sched/Scheduler.swift:991, :1976, Sched/ExtendedState.swift:221, Vm/MemoryAccount.swift:157) | confirmed-in-code | yes | needs adapting |
| B004 | 1d7fc76a | all | **Done.** Job depth is unbounded, so kill(job:) and parent release in destroyJob recurse off the kernel stack on a deep job chain. Settle with it: Exceptions.Handlers holds 48 and silently drops the rest | kernel/Kernel/Object/Process.swift:798 (also :277, :321) | confirmed-in-code | yes | needs adapting |
| B005 | 1d7fc76a | all | **Done.** Exceptions.raise reads a task's exception channel under its lock but retains it after unlocking, so a concurrent channel replacement frees it first (use after free) | kernel/Kernel/Object/Exception.swift:92 | confirmed-in-code | no | needs adapting |
| B006 | 1d7fc76a | all | **Done.** process_write_memory through a read-only mapping of a non-anonymous VMO (contiguous) writes the shared VMO itself instead of being refused | kernel/Kernel/Object/Debug.swift:186 | confirmed-in-code | yes | needs adapting |
| B007 | 23fb61fe | all | **Done.** Pagers.vmoGone reads source.pager and tryRetains it after dropping the source lock, so a pager destroyed in between is used after free | kernel/Kernel/Object/Pager.swift:631 | confirmed-in-code | no | needs adapting |
| B008 | 459a27fb | all | **Done.** A user unmap/protect that cannot allocate a table to split a large page fails part way, leaving entries no mapping knows (a decommit can lend or free the page while still mapped) or writable entries under read-only rights Also: Vmo.unmapEverywhere panics when the page-table unmap fails for want of a split table | kernel/Kernel/Vm/ArchAspace.swift:133 (:226 split; kernel/Kernel/Vm/UserAspace.swift removeMappings ~:615) | confirmed-in-code | no | needs adapting |
| B009 | 5c190ed7 | all | **Done.** Pages committed into an uncached/write-combining/device-policy VMO (any process can set the policy, no resource needed) or a contiguous VMO made uncached are zeroed or copied through the cached physmap and never cleaned, so on non-coherent arm64/rv64 hardware the uncached mapping can read the previous owner's DRAM and stale lines can later overwrite device writes. | kernel/Kernel/Vm/Vmo.swift:312 (commit) and :589 (init contiguous) | confirmed-in-code | no | needs adapting |
| B010 | 92628637 | all | **Done.** pmt_unpin drops the PMT's BTI reference before closing its handle, whose close (Dma.handleClosed) locks that BTI, so a driver that closed its BTI first panics or corrupts the kernel through a use-after-free. | kernel/Kernel/Object/Dma.swift:378 (release), kernel/Kernel/User/DmaSyscalls.swift:37-38, kernel/Kernel/Object/Wait.swift:229 | confirmed-in-code | no | clean |
| B011 | bc14eb93 | all | **Done.** Releasing an object destroys what it holds recursively, so a chain of channel endpoints each queued in the previous one (about 60 links) overflows the kernel stack | kernel/Kernel/Object/KernelObject.swift:57 (Channel.swift:288 message.free) | confirmed-in-code | no | needs adapting |
| B012 | def49a81 | all | **Done.** A queued thread pinned to a CPU that is then reserved for others has no allowed CPU and place() panics the kernel | kernel/Kernel/Sched/Scheduler.swift:1682 | confirmed-in-code | no | needs adapting |
| B013 | e0226dbf | all | **Done.** VMO child chains have no depth limit and free, commit, withContent and pagerGap recurse per level, so a long chain of snapshots/slices overflows the kernel stack | kernel/Kernel/Vm/Vmo.swift:386 (also :260; Object/Pager.swift:227) | confirmed-in-code | yes | needs adapting |
| B014 | e0226dbf | all | **Done.** Account charge computes charged + bytes unchecked, so a huge vmo_create_contiguous (or similar user size) traps the kernel | kernel/Kernel/Vm/MemoryAccount.swift:89 (kernel/Kernel/Vm/Vmo.swift:581) | confirmed-in-code | no | needs adapting |
| B015 | e0226dbf | all | **Done.** childAdded/childGone read the VMO's object pointer under the VMO lock but tryRetain it after unlocking, so a freed (and possibly reused) object gets retained and signalled | kernel/Kernel/Vm/Vmo.swift:225 (also :237, :250) | confirmed-in-code | no | needs adapting |
| B016 | 1d7fc76a | all | **Done.** Debugger write privatizes the mapping again on every write (rights stay read-only), building an unbounded VMO child chain that overflows the stack when freed | kernel/Kernel/Object/Debug.swift:186 | likely | no | needs adapting |
| B017 | 1d7fc76a | all | **Done.** nextThreadIndex += 1 traps (kernel panic) when a process has created 2^32 thread objects | kernel/Kernel/Object/Process.swift:463 | likely | no | needs adapting |
| B018 | 6664b397 | all | **Done.** UInt32 region id nextRegion += 1 traps after 2^32 vmar_allocates in one address space (and ids are never meant to be reused) | kernel/Kernel/Vm/UserAspace.swift:272 | likely | no | needs adapting |
| B019 | e0226dbf | all | **Done.** parentOffset + offset is unchecked when reading through a child, so a child created at a huge offset and grown or touched there traps the kernel | kernel/Kernel/Vm/Vmo.swift:274 (also :304, :403, :607) | likely | yes | needs adapting |

## Severity 2: hang, deadlock, leak, lost data

| Id | From | Arch | Bug | croi | Confidence | ABI | Patch |
|---|---|---|---|---|---|---|---|
| B020 | 1d7fc76a | all | **Done (killCurrentProcess marks the caller killPending; by reading, no reproducer).** A fault or unhandled-exception kill spares the calling thread without marking killPending, so its THREAD_EXITING can wait for ever on its own process's debugger | kernel/Kernel/Object/Process.swift:826 (exitThread :579) | confirmed-in-code | no | needs adapting |
| B021 | 1d7fc76a | all | **Done (a failed first spawn tears the process down; objects.md).** A first thread whose spawn fails decrements running but never tears the process down, leaving it stuck dying with its handles and aspace | kernel/Kernel/Object/Process.swift:537 | confirmed-in-code | no | needs adapting |
| B022 | 1d7fc76a | all | **Done (a task that ended is BAD_STATE for a new exception channel, its channel closes; usertest 766-770 seen failing without the release).** A dead thread or job still accepts a new exception channel (dead process too for non-debugger channels), and exit/kill never releases existing ones, so the user end never sees PEER_CLOSED | kernel/Kernel/Object/Exception.swift:355 (:373), kernel/Kernel/Object/Process.swift:579 | confirmed-in-code | yes | needs adapting |
| B023 | 23fb61fe | amd64 | **Done (amd64 moves an MSI-X vector outside the object lock; drivers.md; the existing affinity checks pass, the race itself is not reproduced).** interrupt_set_affinity on an MSI-X vector takes the irq table lock under the interrupt's object lock, while dispatchMsi takes them in the other order: deadlock | kernel/Kernel/Object/MsiObject.swift:280 (InterruptObject.swift:477, Irq/DeviceIrqs.swift:303) | confirmed-in-code | no | needs adapting |
| B024 | 23fb61fe | all | **Done (rings closes the handles it added).** TraceControl.rings leaves the handles already added in the table when a later CPU's ring fails | kernel/Kernel/Object/VmoObject.swift:284 | confirmed-in-code | no | needs adapting |
| B025 | 28bfc16c | all | **Done (pageCounts takes the lock 16384 pages at a time; by reading).** Pmm.pageCounts scans every page record under pmmLock with interrupts masked (and copies arenas per page), stalling all CPUs for seconds on large machines at each KMEM_STATS query. | kernel/Kernel/Pmm.swift:292-303 | confirmed-in-code | no | clean |
| B026 | 6664b397 | all | **Done** (memory.md, "Bounded work under the address-space lock"). mapPresent (vmar MAP_RANGE) walks the whole range page by page under the aspace spinlock, so a small VMO mapped over terabytes holds a CPU with interrupts masked for minutes | kernel/Kernel/Vm/UserAspace.swift:704 | confirmed-in-code | no | needs adapting |
| B027 | 6664b397 | all | **Done** (memory.md, "Bounded work under the address-space lock"). No cap on mappings per address space or VMO: findGap, mapper de-duplication, task stats and harvest are quadratic or cubic under spinlocks | kernel/Kernel/Vm/UserAspace.swift:525 (also :1040; Vmo.swift:450) | confirmed-in-code | yes | needs adapting |
| B028 | 6664b397 | all | **Done** (memory.md, "Bounded work under the address-space lock"). mapView removes the old views before the new one can be refused, and every unmap path skips releasing removed holders on error: a hole and leaked VMO references | kernel/Kernel/Vm/UserAspace.swift:342 (also :290, :376) | confirmed-in-code | no | needs adapting |
| B029 | 6664b397 | arm64 | **Done (an execute fault on an entry that cannot execute is refused; AspaceReviewSelfTest, seen failing).** An execute fault on a present device page mapped with execute rights is reported resolved and faults forever | kernel/Kernel/Vm/UserAspace.swift:779 (checkMapping allows execute on device) | confirmed-in-code | yes | needs adapting |
| B030 | 6664b397 | rv64 | **Done (as B029).** An execute fault on a present device page mapped with execute rights is reported resolved and faults forever | kernel/Kernel/Vm/UserAspace.swift:779 (checkMapping allows execute on device) | confirmed-in-code | yes | needs adapting |
| B031 | 77c03dd0 | all | **Done (a channel closes at its last handle; ObjectSelfTest, seen failing).** A channel closes only when its record is destroyed, not at its last handle, so with a channel_call pending through it the peer never sees PEER_CLOSED and the call can wait for ever | kernel/Kernel/Object/KernelObject.swift:90 (Channel.swift:245) | confirmed-in-code | yes | needs adapting |
| B032 | 77c03dd0 | all | **Done (a port cancels its async waits at its last handle; PortSelfTest, seen failing).** A port's bindings are not canceled at its last handle; each ONCE binding holds a port reference, so the port and its packets leak while the source never signals | kernel/Kernel/Object/KernelObject.swift:90 (Wait.swift:178) | confirmed-in-code | yes | needs adapting |
| B033 | 77c03dd0 | all | **Closed: croi follows Zircon here (no cap; the observer-limit policy exception already exists), and the cancel walk's quadratic repeat scan is fixed. The walks under spinlocks stay linear in what a program registers; the larger remedy is the address-space-style Mutex decision, not a cap.** Bindings per object are uncapped and port_cancel/untrack are linear or quadratic under object/packets spinlocks with interrupts masked, so a process can stall a CPU for a very long time | kernel/Kernel/Object/Port.swift:365 (also :387), Wait.swift:196 | confirmed-in-code | yes | needs adapting |
| B034 | 81f99ee6 | all | **Done (channel_call frees the reply when the actual counts cannot be written; by reading).** channel_call and channel_call_etc leak the reply message and its handles when writing actual_bytes/actual_handles faults | kernel/Kernel/User/IpcSyscalls.swift:143 (also :111) | confirmed-in-code | no | needs adapting |
| B035 | 81f99ee6 | all | **Done (Syscalls.addPair; HeapFaultSelfTest, seen failing).** channel_create/eventpair_create (and fifo's second add) and process_create leak the first handle and the unadded object reference when a handle add fails, and the handles when writing the out values faults | kernel/Kernel/User/IpcSyscalls.swift:26, kernel/Kernel/User/TaskSyscalls.swift:34 | confirmed-in-code | no | needs adapting |
| B036 | 81f99ee6 | all | **Done (vmar_allocate destroys the region it made when a later step fails; by reading).** A vmar_allocate that fails after the region is made (makeVmar, handle add or out copy) leaves the region reserved with no handle to destroy it, and a failed handle add also leaks the VMAR object reference | kernel/Kernel/User/TaskSyscalls.swift:149 | confirmed-in-code | no | needs adapting |
| B037 | 89d86498 | arm64 | **Done by reading (the failed command is replaced by a CMD_SYNC before the acknowledge; hardware only).** SMMUv3 command error is acknowledged without replacing the failed command, so the queue stays stopped on it and later TLB/config invalidations never run (callers use try?), leaving devices with stale translations to freed memory. | kernel/Kernel/Iommu/SmmuV3.swift:583 | confirmed-in-code | no | needs adapting |
| B038 | 933da9bc | all | **Done (a read that finds the queue empty clears a stale READABLE; ObjectSelfTest, seen failing).** A channel write sets the peer's READABLE after unlocking, so a late set can leave it asserted on an empty queue; peek/take never clear it, giving spurious wakeups (level waiters spin) and no rise for the next message (edge waiters never wake) | kernel/Kernel/Object/Channel.swift:360 (late set), :373 and :395 (SHOULD_WAIT without clearing) | confirmed-in-code | yes | needs adapting |
| B039 | 98df049f | all | **Done (MAY_DISCARD lends nothing; a copy-out fault after the read gives the lend back, Channels.undoDonation; by reading).** A request dropped by channel_read MAY_DISCARD (or lost to a copy-out fault) still lends the caller's profile to the reader, who can never reply, until the caller's deadline | kernel/Kernel/Object/Channel.swift:412 (discard :388) | confirmed-in-code | no | needs adapting |
| B040 | b9c6ca78 | all | **Done (PacketSource.make frees its record).** PacketSourcePointer.make leaks its record when the packet allocation fails | kernel/Kernel/Object/Port.swift:473 | confirmed-in-code | no | needs adapting |
| B041 | d7fa6f2e | all | **Done (a pager fault whose page changed hands asks the pager again).** A mapped fault on a pager VMO whose page changes hands (eviction, ZERO, writeback, supply) between the pagerGap check and commit fails, raising a spurious fatal page fault instead of retrying (Reclaim eviction can take the page in between; take only the retry hunk). | kernel/Kernel/Vm/UserAspace.swift:829 | confirmed-in-code | no | needs adapting |
| B042 | def49a81 | all | **Done by the mayRun group (cpu.md).** A deadline thread whose mask excludes its admitted CPU is preempted and requeued to the same CPU in a loop under the scheduler lock until its budget runs out | kernel/Kernel/Sched/Scheduler.swift:1950 (requeue :1795) | confirmed-in-code | no | needs adapting |
| B043 | e0226dbf | all | **Done (a child gives its page back if the parent's is owed again; by reading).** A child's first touch checks for an owed pager page before taking the lock, so an eviction in between makes the child commit zeros in place of file data permanently | kernel/Kernel/Vm/Vmo.swift:273 | confirmed-in-code | no | needs adapting |
| B044 | e0226dbf | all | **Done (ZERO on a child checks for a kill and fails NO_MEMORY on a page it cannot make; existing tests only).** ZERO on a huge child VMO ignores commit failures and kills, looping over the whole range so the thread cannot be killed | kernel/Kernel/Vm/Vmo.swift:1105 | confirmed-in-code | yes | needs adapting |

## Severity 3: wrong result or hardware-only

| Id | From | Arch | Bug | croi | Confidence | ABI | Patch |
|---|---|---|---|---|---|---|---|
| B045 | 025167fd | arm64 | **Done by reading (the IORT's named components size the stream table; never run: QEMU has none).** The SMMUv3 linear stream table is sized from root-complex mappings only, so IORT named-component devices with higher stream ids abort (C_BAD_STREAMID) once the SMMU is on (take SmmuV3.swift without the Sky1 takeover). | kernel/Kernel/Iommu/SmmuV3.swift:377 | confirmed-in-code | no | clean |
| B046 | 03bc58ff | arm64 | **Done by reading (as Linux's gic_eoi_irq; QEMU's GIC doesn't match, so never run).** GIC-700 erratum 2941627 is not worked around: an SPI deactivated by an EOI on a CPU other than its target can stay active and stop firing (CIX Sky1). | kernel/Kernel/Irq/Interrupts.swift:109 | confirmed-in-code | no | clean |
| B047 | 1d7fc76a | all | **Done (jobs start with NO_JOBS and NO_PROCESSES, each follows its kind of child, a dead process leaves its job at once; usertest 775-782).** A job starts without NO_JOBS/NO_PROCESSES, the signals do not follow each child kind, and a dead process stays listed until its last handle closes | kernel/Kernel/Object/Process.swift:270, :349, :393 | confirmed-in-code | yes | needs adapting |
| B048 | 1d7fc76a | all | **Done (a killed job is TERMINATED when its last child has gone; Process.finish).** task_kill on a job asserts TERMINATED at once, before its children are gone | kernel/Kernel/Object/Process.swift:798 | confirmed-in-code | yes | needs adapting |
| B049 | 1d7fc76a | all | **Done, deliberately unlike Zircon (job_set_policy refuses a condition no call enforces, NOT_SUPPORTED; WRONG_OBJECT is enforced; usertest 783).** job_set_policy accepts conditions that no call enforces (e.g. VMAR_WX), so the policy silently does nothing | kernel/Kernel/Object/Exception.swift:641 | confirmed-in-code | yes | needs adapting |
| B050 | 1d7fc76a | all | **Done.** A child job copies its parent's policy under a separate lock hold from adding itself, so a racing job_set_policy is lost in the child | kernel/Kernel/Object/Process.swift:284 | confirmed-in-code | no | needs adapting |
| B051 | 1d7fc76a | all | **Done.** Handler list is capped at 48, silently dropping job debuggers and job exception channels past it | kernel/Kernel/Object/Exception.swift:182 | confirmed-in-code | no | needs adapting |
| B052 | 1d7fc76a | amd64 | **Done (HardwareDebug.switchTo loads state for any thread that has it).** Debug registers written at THREAD_STARTING are not loaded until the thread's next context switch because switchTo requires an aspace | kernel/Kernel/Object/HardwareDebug.swift:57 | confirmed-in-code | no | needs adapting |
| B053 | 1d7fc76a | arm64 | **Done (as B052).** Debug registers written at THREAD_STARTING are not loaded until the thread's next context switch because switchTo requires an aspace | kernel/Kernel/Object/HardwareDebug.swift:57 | confirmed-in-code | no | needs adapting |
| B054 | 1d7fc76a | all | **Done (admission leaves out the context being replaced; ProfileReapplySelfTest).** Reapplying a deadline profile admits it while the thread's old context is still counted, so it can be refused spuriously | kernel/Kernel/Object/ProfileObject.swift:198, kernel/Kernel/Sched/Scheduler.swift:1008 | confirmed-in-code | yes | needs adapting |
| B055 | 2172c2ac | rv64 | **Done by reading (SpinLock, console lock, timer queue lock, Ipi busy word take by exchange; Syscalls.count and the Ipi counters wrap; never run on an X60).** Spin locks (SpinLock, console, timer queue, Ipi.busy) are LR/SC compare-and-swap loops and Syscalls.count is a checked add, which on SpacemiT X60 hardware starved neighbouring harts for 18 s | kernel/Kernel/SpinLock.swift:58,101,121; Irq/Ipi.swift:71; Time/Timers.swift:282; Uart.swift:147; User/Syscalls.swift:173 | confirmed-in-code | no | clean |
| B056 | 23fb61fe | all | **Done (a pin counts itself in flight and reads the properties once; set_properties is BAD_STATE meanwhile).** bti_set_properties can change the window or memory type while a bti_pin is in flight (livePins not yet counted), which pin reads repeatedly | kernel/Kernel/Object/Dma.swift:243 (pin :283) | confirmed-in-code | yes | needs adapting |
| B057 | 23fb61fe | all | **Done (supply rechecks the size under the VMO lock).** pager_supply_pages does not recheck the size under the VMO lock, so a racing shrink leaves pages inserted past the end | kernel/Kernel/Object/Pager.swift:672 | confirmed-in-code | no | needs adapting |
| B058 | 28bc2c03 | arm64 | **Done (VmoCache.detect before the interrupt controllers).** VmoCache.line is set after interrupt bring-up, so the ITS table and command cache cleans are no-ops and a non-coherent ITS reads stale memory. | kernel/Kernel/Main.swift:369 (vs 293), kernel/Kernel/Irq/Its.swift:86 | confirmed-in-code | no | clean |
| B059 | 28bc2c03 | arm64 | **Done (PMCR.LP cleared).** PMU init ORs E into firmware's PMCR_EL0, keeping LP (64-bit counters), so 32-bit reloads never overflow and PMU sampling gets nothing on such firmware. | kernel/Kernel/Trace/Pmu.swift:76 | confirmed-in-code | no | clean |
| B060 | 3b3d1ac6 | all | **Done (Vmo.writeCode syncs the instruction cache; vDSO and the self-test programs).** The vDSO code (mapped into every process) and seven self-test programs are copied into pages with writeBytes and executed without instruction-cache sync, so real hardware can fetch stale instructions. | kernel/Kernel/User/Vdso.swift:105 | confirmed-in-code | no | clean |
| B061 | 480f01fb | all | **Done (idleSince; read with a retry).** CPU stats idle_time omits the idle wait still in progress, so a CPU asleep through a whole sampling interval reads 100% busy. | kernel/Kernel/Smp.swift:88 | confirmed-in-code | yes | clean |
| B062 | 6664b397 | amd64 | **Done (protect uses each mapping's own key).** protect applies the last overlapping mapping's JIT protection key to all mappings in the range | kernel/Kernel/Vm/UserAspace.swift:439 | confirmed-in-code | no | needs adapting |
| B063 | 706ae247 | arm64 | **Done by reading (the STE is changed word 1 first, then word 0 in one store; never run).** SMMUv3 attach does break-then-make on a live bypass stream entry, so a device already doing DMA (firmware scan-out) hits an invalid STE (C_BAD_STE) | kernel/Kernel/Iommu/SmmuV3.swift:142-147 | confirmed-in-code | no | needs adapting |
| B064 | 7113ed25 | all | **Done (Smp.count published with release).** Smp.count is a plain variable bumped after storing records[count], so a running secondary's shootdown/IPI can see the new count before the slot and trap on a nil record at bring-up (weakly ordered CPUs: arm64, rv64; seen on rv64) | kernel/Kernel/Smp.swift:213-214 | confirmed-in-code | no | clean |
| B065 | 78ccc3b6 | rv64 | **Done by reading (sampling takes an hpmcounter only; scountovf by CSR; QEMU still samples).** PMU sampling may take the cycle/instret counters, which cannot raise overflow interrupts, and tests scountovf by SBI counter index instead of the counter CSR number. | kernel/Kernel/Trace/Pmu.swift:389 | confirmed-in-code | yes | clean |
| B066 | 7fa2339b | all | **Done (boot waits for every secondary after the SMP self-test's gate).** The boot only waits for secondaries to take IPIs inside ipiSelfTest, so with self-tests off a slow CPU misses callOthers setup (FP/vector enable, PMU, PKU) and later kills the user thread that uses it | kernel/Kernel/Main.swift:331 (only wait is :815, self-test only), setup at :348 and :370 | confirmed-in-code | no | clean |
| B067 | 806ff7a6 | all | **Done (the rest of a period is carried over an idle stretch).** The sampler re-arms a whole period after each idle stretch, so threads running in bursts shorter than a period are almost never sampled. | kernel/Kernel/Trace/Sampler.swift:46-68 | confirmed-in-code | no | needs adapting |
| B068 | 81f99ee6 | all | **Done (usertest 772-774).** process_start does not consume the arg1 handle when the process or thread lookup or ownership check fails (Zircon always removes it) | kernel/Kernel/User/TaskSyscalls.swift:37 | confirmed-in-code | yes | needs adapting |
| B069 | 81f99ee6 | all | **Done (usertest 771).** vmar_protect ignores option bits that are not permissions instead of INVALID_ARGS | kernel/Kernel/User/TaskSyscalls.swift:92 | confirmed-in-code | yes | needs adapting |
| B070 | 81f99ee6 | all | **Done for the trace and PMU arguments; futex_wake's count is uint32 in Zircon too, so it stays.** futex_wake count, pmu_configure event and trace_configure categories/mode are cut from 64 to 32 bits, and unknown trace category bits are accepted | kernel/Kernel/User/SyncSyscalls.swift:13, kernel/Kernel/User/Syscalls.swift:378, :466 | confirmed-in-code | yes | needs adapting |
| B071 | 895aa33d | all | **Done (up to 10 s).** Reboot/shutdown waits only 100 ms for the debuglog to reach the console, so a slow serial port loses the last output (VectraOS raised its cap to 10 s) | kernel/Kernel/Power.swift:170 | confirmed-in-code | no | needs adapting |
| B072 | 89d86498 | arm64 | **Done by reading (arch_device_write_barrier before CMDQ_PROD).** No barrier between the SMMUv3 command-queue (and table) write in normal memory and the CMDQ_PROD store, so a coherent SMMU can read an empty slot and raise CERROR_ILL (seen on CIX Sky1). | kernel/Kernel/Iommu/SmmuV3.swift:562 | confirmed-in-code | no | needs adapting |
| B073 | 8d85f3b7 | arm64 | **Done by reading (nTWE set in the three SCTLR values, CNTKCTL.EVNTEN).** After the EL2 drop SCTLR_EL1 is 0x30d00800 (nTWE clear), nTWE is never set and the event stream is off, so EL0 wfe traps (EC 1) and kills the thread; Swift's contended Mutex uses wfe (take fd7a4507+8d85f3b7: nTWE only, CNTKCTL EVNTEN). | boot/arch/arm64/enter.S:29, kernel/arch/arm64/smp.S:13, kernel/arch/arm64/cpu.S:469-479 | confirmed-in-code | yes | clean |
| B074 | a7f33a29 | all | **Done (PortSelfTest).** port_cancel with a source returns OK when it cancelled nothing, where Zircon (and croi's own port_cancel_key) returns NOT_FOUND. | kernel/Kernel/Object/Port.swift:315 | confirmed-in-code | yes | needs adapting |
| B075 | a7f33a29 | all | **Done (an edge wait needs one of its bits to have risen; PortSelfTest).** updateSignals notifies even when no signal rose, so a wait_async with ZX_WAIT_ASYNC_EDGE on an already-set signal fires at the next channel write or non-emptying read (gate on rises, but counter value waits must still run). | kernel/Kernel/Object/KernelObject.swift:79 and kernel/Kernel/Object/Channel.swift:427 | confirmed-in-code | yes | needs adapting |
| B076 | a92ef1b0 | all | **Done (the carried remainder has no slack).** Follow-up to 806ff7a6: a carried sampling remainder armed with period/8 slack is cancelled by bursts shorter than the slack, so it must be armed with none. | kernel/Kernel/Trace/Sampler.swift:63 | confirmed-in-code | no | needs adapting |
| B077 | ad06bb85 | rv64 | **Done by reading (with B055).** Overflow-checked Atomic add/subtract compiles to LR/SC loops, including the IPI acknowledgement taken with interrupts masked, which starved for seconds on the SpacemiT X60 (spin-lock half is 2172c2ac in part 2). | kernel/Kernel/Irq/Ipi.swift:179 | confirmed-in-code | no | needs adapting |
| B078 | ae66e828 | rv64 | **Done by reading (Sstc when the SBI has no TIME extension and every hart has it).** The timer is armed only through SBI TIME with the error ignored, so on firmware without that extension no timer ever fires and the system hangs. | kernel/Kernel/Time/Timers.swift:546 | confirmed-in-code | no | clean |
| B079 | b413048e | all | **Done (MMIO exclusivity is tested on whole pages).** Driver isolation: MMIO resource exclusivity is tested by byte range while grants round to whole pages, so two holders (one exclusive) of sub-page ranges can map the same register page; needs a parent MMIO resource, and taking it is a Zircon divergence to record in docs/zircon-divergences.md. | kernel/Kernel/Object/Resource.swift:120 | confirmed-in-code | yes | clean |
| B080 | b96e3b0f | all | **Done by reading (MCFG's base is bus 0's; every segment 0 window is walked).** ECAM addresses are computed relative to the window's start bus although MCFG's base is bus 0's, so with startBus != 0 config reads, requester ids and MSI-X owner walks are wrong (hang on Sky1); the walk also covers only window 0 | kernel/Kernel/Acpi/Mcfg.swift:40,49,68 | confirmed-in-code | no | clean |
| B081 | c9b23502 | all | **Done (a mask alone that leaves out the deadline's CPU is NO_RESOURCES with NO_ELIGIBLE_CPU; ProfileReapplySelfTest).** A CPU-mask profile that excludes a deadline thread's admitted CPU is accepted and has no effect instead of being refused | kernel/Kernel/Object/ProfileObject.swift:206 | confirmed-in-code | yes | needs adapting |
| B082 | def49a81 | all | **Already so in croi (the reservation test comes before the slice test).** A fair thread alone on a CPU is not moved when the CPU is reserved for others because the slice test is taken before the allowed test | kernel/Kernel/Sched/Scheduler.swift:1947 | confirmed-in-code | no | needs adapting |
| B083 | def49a81 | all | **Done (a queued thread that moves keeps its position as lag).** A queued thread that is moved (reservation or profile change) is re-placed with the lag from when it last blocked, not its queue position | kernel/Kernel/Sched/Scheduler.swift:1254 (also :1115) | confirmed-in-code | no | needs adapting |
| B084 | e0226dbf | all | **Done (commit looks at the parent limit before waiting for the pager).** commit refuses a child page whose parent offset is owed by the pager even when it is past the child's parentLimit (and should read as zero) | kernel/Kernel/Vm/Vmo.swift:273 | confirmed-in-code | no | needs adapting |
| B085 | e0226dbf | all | **Done (clamped at creation, lowered by the child's shrink; a page-source parent that shrinks lowers its children's limits through the new child list, as Zircon's update_child_limits; anonymous resizable parents refuse COW children).** A child's parentLimit is not clamped to the parent's size at creation or lowered on shrink, so regrowing a child (or parent) reads through to parent data Zircon would hide | kernel/Kernel/Vm/Vmo.swift:607 (init childOf; setSize ~:950) | confirmed-in-code | yes | needs adapting |
| B086 | e0226dbf | all | **Done (checked and changed in one lock hold).** setCachePolicy checks, drops the lock, then sets the policy, so a mapping or pin made meanwhile keeps the old memory type | kernel/Kernel/Vm/Vmo.swift:1138 | confirmed-in-code | no | needs adapting |
| B087 | e0226dbf | all | **Done (a pin made meanwhile zeroes in place).** ZERO on a plain VMO checks pinning in one lock hold and decommits in another, so a concurrent pin makes ZERO fail instead of zeroing in place | kernel/Kernel/Vm/Vmo.swift:1084 | confirmed-in-code | no | needs adapting |
| B088 | 23fb61fe | all | **Done (the pin asks the pager again, up to 8 times).** bti_pin fails NO_MEMORY when a pager page is evicted between ensureRange and pin instead of asking again | kernel/Kernel/Object/Dma.swift:292 | likely | no | needs adapting |
| B089 | 459a27fb | amd64 | **Done (device memory is never executable on amd64).** Device-memory mappings can be executable on amd64 (NX not set for cache == device) | lib/pagetables/PageTables/PageTableFormat.swift:85 | likely | yes | needs adapting |
| B090 | 81f99ee6 | all | **Done.** bti_pin accepts a pin with no READ/WRITE/EXECUTE permission | kernel/Kernel/User/DmaSyscalls.swift:98 | likely | yes | needs adapting |
| B091 | 81f99ee6 | all | **Done.** vmar_unmap_handle_close_thread_exit with close handle 0 fails the close and traps, where Zircon treats closing 0 as success | kernel/Kernel/User/TaskSyscalls.swift:419 | likely | yes | needs adapting |
| B092 | 9dc4fecb | arm64 | **Done by reading (Watchdog.refreshMethod: a one-entry ACPI quirk, FADT OEM ID CIXTEK and table ID SKY1EDK2 refresh through WOR; no general board-rules subsystem; never run on the board).** The CIX Sky1's SBSA refresh frame does not work; croi has the WOR refresh method but nothing selects it, so that board resets about 30 s into boot | kernel/Kernel/Time/Watchdog.swift:112 (always .refreshFrame) | likely | no | needs adapting |
| B093 | a7f33a29 | all | **Done (Thread.pagerWait).** Thread info reports threads blocked on a pager inside vmar_op_range, bti_pin, process_read/write_memory or vmo_set_size as wait_one instead of BLOCKED_PAGER. | kernel/Kernel/User/InfoTopics.swift:230 | likely | yes | needs adapting |
| B094 | ad06bb85 | rv64 | **Done (sstatus.SIE cleared before sepc is written).** Latent: the trap return to the kernel writes sepc before masking interrupts (it relies on arch_exception returning masked, which it does today). | kernel/arch/rv64/exceptions.S:80 | likely | no | clean |
| B095 | d7fa6f2e | all | **Done (a fatal page fault's synth_code is NOT_FOUND for nothing mapped, else ACCESS_DENIED; other causes are reported as ACCESS_DENIED, not their own status).** A fatal page fault's exception report carries synth_code 0 instead of the fault handler's status, which Zircon provides and docs/zircon-divergences.md does not list as a difference. | kernel/Kernel/User/Syscalls.swift:33 (handleFault returns only Bool); ../fuchsia/zircon/kernel/arch/x86/include/arch/x86.h:32 | likely | yes | needs adapting |

## Severity 4: flaky self-test or tooling

| Id | From | Arch | Bug | croi | Confidence | ABI | Patch |
|---|---|---|---|---|---|---|---|
| B096 | 2675091c | all | **Done (setCapacity records each context's new wall utilization, so destroying one subtracts what is counted).** Latent: after setCapacity, destroying a reservation subtracts the utilization charged at admission, so the UInt64 subtraction can trap (panic) once any reachable code calls setCapacity (only the self-test does today). | kernel/Kernel/Sched/Scheduler.swift:1049 and 1273 | confirmed-in-code | no | clean |
| B097 | 2b98cc6c | all | **Done (armed and cancelled with interrupts masked).** Timer self-test arms three timers and cancels the third with interrupts on, so a stalled vCPU can fire it first or split the coalesced pair and panic | kernel/Kernel/Main.swift:990-994 | confirmed-in-code | no | clean |
| B098 | 73480224 | all | **Done (a 60 s deadline, not a spin count).** SMP self-test gives each CPU a fixed 200M-spin budget, which slow or oversubscribed cores can exceed, failing the boot | kernel/Kernel/Smp.swift:311 | confirmed-in-code | no | needs adapting |
| B099 | 7863bc38 | all | **Done (every user binary depends on the ABI headers).** The user binaries' custom commands list no header dependencies, so changing an ABI header leaves usertest, the vDSO and user programs stale. | cmake/CroiUser.cmake:42,51,170 | confirmed-in-code | no | needs adapting |
| B100 | e8ce6b39 | all | **Done with B071 (up to 10 s).** Reboot/poweroff gives the debuglog only 100 ms to drain (about 1 KB at 115200 baud), cutting off final console output on real serial ports. | kernel/Kernel/Power.swift:170 | confirmed-in-code | no | needs adapting |
| B101 | f77054d7 | all | **Done (a signed delta).** The leftover report converts a negative count delta to UInt64, so a count that fell traps before saying what leaked | kernel/Kernel/Object/ProcessSelfTest.swift:359-363 | confirmed-in-code | no | needs adapting |
| B102 | fbf5661d | all | **Done (test_report is NOT_SUPPORTED outside a test boot).** test_report (syscall 5) is open to every process, so any program can overwrite the boot self-test's reported value; gate it like syscall 6. | kernel/Kernel/User/Syscalls.swift:226 | confirmed-in-code | yes | needs adapting |
| B103 | 707adf4f | all | **Done (the same period is required only when the wakeups came within 400 ms).** usertest check 632 requires two wakeups to fall in the same CBS period, which depends on host timing and fails on a loaded host. | user/test/usertest.c:2643 | likely | no | needs adapting |
| B104 | aebb7710 | all | **Done (idle checks poll up to 2 s for the state they judge).** usertest idle-state checks 729-736 judge fixed 50 ms windows and failed twice on rv64 | user/test/usertest.c:5817,5832 | likely | no | needs adapting |
| B105 | d9e6ab1f | all | **Done (a generated source, rewritten when kernel/include changes, makes the Swift module rebuild).** A changed header in kernel/include does not recompile the Swift Kernel module (no header dependencies), leaving a stale kernel | kernel/CMakeLists.txt:1 (kernel-swift target; build.ninja lists no kernel/include headers) | likely | no | needs adapting |
| B106 | f202bda1 | all | **Done (with B103).** usertest CHECK 632 requires a second wakeup to keep the same CBS period, which depends on how fast the host got there (2 s period), so it flakes under load. | user/test/usertest.c:2643 | likely | no | needs adapting |

## Severity 5: performance (needs a bench; no KVM on this Mac)

| Id | From | Arch | Bug | croi | Confidence | ABI | Patch |
|---|---|---|---|---|---|---|---|
| B107 | 030b612c | arm64 | Loading the user PAC key does an unneeded isb before eret (the fix also sets SCTLR_EL1.EOS in arch_pac_enable) | kernel/arch/arm64/cpu.S:1215 | confirmed-in-code | no | clean |
| B108 | 050fa905 | all | The debuglog dumper writes each whole line to a real UART under ConsoleLock with interrupts masked (about 28 ms for a 320-byte line at 115200 baud). | kernel/Kernel/Uart.swift:33 | confirmed-in-code | no | needs adapting |
| B109 | 2d7e3fa8 | all | A one-page contiguous allocation scans every in-use page from the arena base with pmmLock held and interrupts masked (0.5 ms on 32 GiB), paid by heap page allocations | kernel/Kernel/Pmm.swift:262-286 | confirmed-in-code | no | clean |
| B110 | 2eae86a4 | all | MSI interrupt objects are treated as level and mask/unmask the MSI-X entry on every delivery (a VM exit each under KVM) | kernel/Kernel/Object/InterruptObject.swift:124 | confirmed-in-code | yes | needs adapting |
| B111 | 4304db4f | all | Every syscall and user-fault exit takes the global scheduler lock just to read the thread's own suspendRetry | kernel/Kernel/User/Syscalls.swift:36,180 | confirmed-in-code | no | needs adapting |
| B112 | 48435c2f | all | The IPI self-test waits with a for-where loop that runs all 200M iterations per secondary even once it is ready (about 55 ms a CPU on self-test boots). | kernel/Kernel/Main.swift:817 | confirmed-in-code | no | needs adapting |
| B113 | 4f549335 | all | arch_percpu and interrupt save/restore are out-of-line assembly calls on every spinlock and Scheduler.current | kernel/include/kernel.h:45 | confirmed-in-code | no | clean |
| B114 | 6acc2f7e | all | arch_copy_from_user/arch_copy_to_user copy one byte per loop iteration | kernel/arch/rv64/usercopy.S:60 | confirmed-in-code | no | clean |
| B115 | 86672b5a | all | lib/rt memset, memcpy and memmove are byte loops (page zeroing was two thirds of a fresh fault on VectraOS's board). | lib/rt/string.c:51-75 | confirmed-in-code | no | clean |
| B116 | 8da2d685 | all | Channel messages over 2 KiB need contiguous pages from the scanning allocator (slow with interrupts masked, and can fail under fragmentation) | kernel/Kernel/Object/Channel.swift:81; Heap.swift:114 | confirmed-in-code | no | needs adapting |
| B117 | 9c3c05b1 | arm64 | Every newly mapped page broadcasts a TLBI and dsb ish though a not-present entry needs none, and unmap waits once per page instead of once per range. | kernel/Kernel/Vm/ArchAspace.swift:126 | confirmed-in-code | no | clean |
| B118 | c3f743d6 | all | An idle CPU steals a thread just woken onto another idle CPU (any queued fair thread qualifies), bouncing client/server pairs between cold caches. | kernel/Kernel/Sched/Scheduler.swift:1557 | confirmed-in-code | no | needs adapting |
| B119 | ca2d093b | all | Reclaim harvest/age/evict/discard/hint and Loans.borrow walk every page of a VMO under one spinlock hold with interrupts masked | kernel/Kernel/Vm/Reclaim.swift:122 (also :250; Loans.swift:95) | confirmed-in-code | no | needs adapting |
| B120 | da1850bc | all | PMM init looks up the arena and boot-allocator spans for every page, so boot time grows with RAM (4.9 s on 32 GiB) | kernel/Kernel/Pmm.swift:152-156 | confirmed-in-code | no | clean |
| B121 | eeb1737d | all | Every syscall does an atomic add to Syscalls.count, which nothing reads, and pays the full dispatch frame | kernel/Kernel/User/Syscalls.swift:173 | confirmed-in-code | no | needs adapting |
| B122 | 0b9f2c9d | all | The out-pointer check cache holds one mapping, so a call checking stack and buffer takes the aspace lock each time | kernel/Kernel/User/Syscalls.swift:535 | likely | no | needs adapting |
| B123 | 459a27fb | all | Kernel unmaps shoot down one page at a time and harvestAccessed waits a dsb per page on arm64 | kernel/Kernel/Vm/KernelAspace.swift (releasePages); kernel/Kernel/Vm/ArchAspace.swift:299 | likely | no | needs adapting |
| B124 | 54da3a0b | all | Handle-path helpers are not force-inlined and Observers.notify does work with no observers (extract's Swift fixes; croi's HandleTable differs) | kernel/Kernel/Object/HandleTable.swift:102 | unsure | no | needs adapting |
| B125 | f4226e8d | all | Heap size class is found by trying each class in turn, and SpinLock acquire/release read the per-CPU record twice | kernel/Kernel/Heap.swift:66 (kernel/Kernel/SpinLock.swift:57) | likely | no | needs adapting |

## Unexamined

- Cut, redesign, feature, board and userland changes were mostly judged
  from their messages and file lists, not their diffs.
- Not judged: IRQ setKernelHandler claiming its slot without the table
  lock; ArchAspace.map not publishing a partial failure to other CPUs;
  protect doing break-before-make for an unchanged encoding; the extract's
  other unlisted fixes (1ac03799), suspension meeting a wait among them.
- "Patch" was checked with git apply for part of the rows only; none was
  built.
- Hardware-only rows (cache maintenance, SMMUv3 queue, ITS, rv64 LR/SC
  starvation) cannot be reproduced under QEMU: verified by reading only.
