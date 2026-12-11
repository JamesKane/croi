# croi roadmap

What is left to do, in the order to take it. What was done lives in
`docs/design/` (per subsystem, with tests and the bugs that shaped it) and
in git history: the previous roadmap, a milestone-by-milestone record of K1
to K15 and the Todhchai requirements, is `git show f40c78c:docs/roadmap.md`.
Every difference from Zircon, done or open, is in `docs/zircon-divergences.md`;
the VectraOS backport rows are in `docs/backport.md`.

Todhchai, croi's first consumer, is deleted; its milestones M2 to M4 were met
(K1 to K15 are complete on amd64, arm64 and rv64). The kernel boots, runs
user space, and has IPC, objects, a VMM with pager and reclaim, IOMMUs,
MSIs, a profiled scheduler, tracing and sampling. Nothing below is needed
to boot; each item is a gap, a risk or an unchecked claim.

Not planned: the hypervisor, IOB, restricted mode, membarrier, non-UEFI
boot, devicetree. (croi has its own ktrace and sampler calls instead of
Zircon's.)

## 1. The ABI seen from outside: done 2026-12-11

The record of the statuses each syscall returns on the smoke boot
(`syscall-statuses`, `tests/syscall-statuses`), the frozen ABI facts
(`abi-facts`, `tests/abi`) and the error-order checks (usertest mode 19)
are in; docs/design/user.md, "The ABI as a program outside croi's tests
sees it", says what each sees and doesn't. Follow-ups, not blocking:

- Extend the error-order checks to sockets, FIFOs, streams, VMOs, VMARs,
  futexes and the info calls (with item 2's review of those subsystems).
- Two orders differ from Zircon's and are pinned as they are (a user
  pointer before the handle in port_wait/port_queue; task_suspend on a
  non-task is ACCESS_DENIED): decide whether to follow Zircon, as an ABI
  change.

## 2. Review croi's own subsystems against VectraOS's classes

The questions (docs/backport.md, "Lessons"): is every walk over a
user-built tree a loop or depth-capped; is each reference taken before the
lock that found it drops; what does each `try` leave done; is each masked
walk bounded by what exists; does a claimed trap happen on every arch;
is user arithmetic checked; what if it changes while queued or waiting.
Done for what the backports touched. Not yet reviewed:

- sockets, FIFOs, streams, events and the clock objects, and the channel
  `_etc` calls (VectraOS cut or redesigned them, so it never looked);
- design notes not diffed against VectraOS's for fixes the commit scan
  missed;
- from VectraOS's unexamined list: IRQ `setKernelHandler` claiming its slot
  without the table lock; `ArchAspace.map` not publishing a partial
  failure to other CPUs; `protect` doing break-before-make for an
  unchanged encoding; suspension meeting a wait.

Known defects found by reading, not fixed:

- Heap exhaustion: `UniqueArray` growth traps on an empty heap instead of
  failing NO_MEMORY (memory.md); the pager's page states (B003's
  remainder). VectraOS leaves the same open.
- Socket page allocation reports NO_MEMORY as SHOULD_WAIT or INVALID_ARGS.
- Single-step set at THREAD_STARTING isn't armed.
- `setCachePolicy` can lose a mapping's bytes to an old dirty line.
- Low items: the EFI seed isn't wiped from the stack; userboot and
  `ElfImage` overflow traps on malformed ELFs; SMC filter misses
  SYSTEM_OFF2; arm64 `msi_create` cleanup; `HandleTable.add`'s linear slot
  search under its lock; NMI/#MC pick GS from the saved CS (no paranoid
  entry; NMIs are fatal); REMAP_IRQ resources are checked against the ISA
  number only; `iommu_create`'s reserved ranges are trusted; an IOMMU's own
  PCI config space is grantable.

## 3. Backports still open (docs/backport.md)

- **Severity 5, performance** (B107 to B125, 19 rows): needs a bench, and
  this Mac has no KVM, so it waits for a Linux/KVM machine. Includes the
  syscall-path scheduler lock (B111), `memset`/`memcpy` byte loops
  (B115), usercopy byte loops (B114), per-page TLBI (B117, B123), PMM
  init and one-page contiguous scans (B109, B120), unthrottled debuglog
  UART writes under a masked lock (B108), reclaim walks under one
  spinlock hold (B119), MSI level handling (B110), idle steal bouncing
  (B118).
- **A fast path for the address-space Mutex** that avoids the scheduler
  lock when uncontended, only if a bench says spawn pays for it
  (VectraOS measured 3%).
- **B033's remainder:** walks under object spinlocks stay linear in what a
  program registers (no cap, as Zircon). The larger answer would be Mutexes
  there, a design decision, not a patch.
- Hardware-only rows marked "by reading" (SMMUv3 command queue and STE
  updates, GIC-700 erratum, rv64 LR/SC starvation, Sstc, nTWE, ITS cache
  cleans, Sky1 watchdog) are unverified until run on the boards.

## 4. Hardware verification

Written from specifications or by reading, never run, because QEMU has
none of it. Do these first when a board is at hand.

- arm64: SMMUv2 (MMU-500), SError policy and its paths, the SBSA watchdog
  and the Sky1's WOR refresh, the GIC-700 workaround, IORT named
  components, the ITS on non-coherent hardware.
- amd64: AMD-Vi (this host has one but croi doesn't boot it here), VT-d on
  real units, MSI-X source behaviour.
- rv64: the RISC-V IOMMU on silicon (QEMU builds no RIMT for its platform
  IOMMU), SpacemiT X60 spin-lock behaviour, Svpbmt (needs RHCT ISA
  detection).
- Budgets on hardware: `irq.wait_wake_median` (5 µs; ~12 µs under KVM) and
  `port.wake_median` without idle polling are unmeasured; `channel_call`
  (1 µs target, ~1.4 µs under KVM) is met by neither croi nor Zircon.
  Trace the round trip on hardware before any IPC rework.
- The README's budgets were measured under KVM on Linux and haven't been
  re-run since the backports.

## 5. Zircon pieces not implemented

Ordered by who would hit them first. Each entry's detail is in
docs/zircon-divergences.md.

**Memory and reclaim**
- OOM that survives: jobkill, `ZX_PROP_JOB_KILL_ON_OOM`, a HaltToken that
  cuts the reboot wait short, continuous eviction, delayed CAN_WAIT
  allocations. Today OOM only reboots.
- Compression (zram), zero-page dedupe, page-table reclaim, high-priority
  VMOs (`reclaim_disabled_bytes` is 0), memory stall watching.
- No page queues (croi walks a reclaimable-VMO list), so eviction cost
  grows with reclaimable pages. Single-page eviction (Zircon takes the
  aligned 64 KiB block). No active-ratio early aging.
- KMEM_STATS fields still 0: loaned, ipc, cache, slab, zram.
- COMMIT, PREFETCH, ALWAYS_NEED, a child's ZERO and a TRAP_DIRTY pager
  VMO's ZERO still touch every page of their range (runs until memory or
  the pager gives out on an UNBOUNDED VMO).
- Hidden-node snapshots: full snapshots copy at creation, a child of a
  shrinking parent's limit isn't clamped permanently, children copy on
  first touch, a child's zeroing past a stream size has no markers.
- DECOMMIT on a pager VMO (NOT_SUPPORTED); snapshot-child DECOMMIT.
- Anonymous-VMO slices.
- Pager: one request in flight per VMO and request withdrawal.
- Thread info: page-fault and lock-contention time.
- A fatal page fault's `synth_code` is only NOT_FOUND or ACCESS_DENIED.

**Interrupts, drivers and DMA**
- IOMMU gaps: ATS/PRI, two-level SMMUv3 stream tables (a linear one is 4
  MiB on QEMU), SMMU stage 2, queue MSIs, extended stream ids, global
  faults, units firmware left disabled, the GPU's split TTBR1; VT-d device
  scopes behind bridges and large pages in domains; AMD-Vi IVHD device
  scopes, 5/6-level tables and event-log restart after overflow; RISC-V
  IOMMU interrupts (IMSIC MSIs, wired lines), process directories, second
  stage; the Sky1's firmware-enabled SMMUv3s with RMRs.
- Devices no driver claims stay pass-through (Zircon blocks them): a
  boot-time block-by-default decision.
- MSI: posted interrupts, source verification for MSI-X, GICv4, two-level
  ITS device tables, several ITSs, RISC-V IPIs through the IMSIC, AIA
  guest files, APLIC direct mode, several sockets; identity-level MSI
  isolation on rv64; amd64 APIC ids above 255 without interrupt remapping;
  `interrupt_set_affinity` for plain MSI.
- Board bring-up: handoff v4 board rules (the Sky1 watchdog method is a
  one-entry ACPI quirk, not a rules subsystem), GIC erratum checks keyed
  on IIDR beyond the one, a GENI UART for the Q8B, a text console on the
  framebuffer (needs a font).
- SError: delivery of a recoverable SError to the faulting process (croi
  panics on any uncorrected one).

**CPU, power and scheduling**
- CPU hotplug.
- Idle states that stop the timer or lose context (skipped and counted
  until an always-on wake timer and context save exist); the always-on
  wake timer itself; the frequency floor (CPPC; Todhchai's ext 12). Both
  need the user-space power service, which has no consumer now.
- Powerctl: suspend, hotplug, PL1 and bootloader/recovery reboots are
  NOT_SUPPORTED on every arch; plain SHUTDOWN on amd64.
- Load balancing of fair threads beyond wakeup placement.
- amd64 5-level paging; VHE-only arm64 CPUs (`HCR_EL2.E2H` RES1).
- Lazy AMX via XFD, SME/streaming mode, per-thread SVE vector length
  (none testable under QEMU TCG).
- A real BOOT timeline (equal to monotonic until suspend exists).
- The scheduling "frame intent" (stored only).

**ABI**
- `job_set_policy` conditions no call enforces (VMAR_WX and the numbers
  past NEW_PAGER) are refused instead of ignored: enforce them, then
  accept them.
- Zircon-style SMC resources by OEN (croi scopes by function ID).

## 6. Housekeeping

- Repin follow-up: the bench tree (`../fuchsia-jiri`) is at the old pin;
  `docs/zircon-divergences.md` entries were written at `e8b19ec7` and are
  rechecked against `986afef0` as each is touched (checked so far: job
  tree height, ASID exhaustion, debugger writes, ENLARGE on split,
  deferred dispatcher deletion).
- The sampler self-test's user-frame ratio flakes under load (rv64
  boot-aia, once in 12 runs; VectraOS has the same check).
- The kernel/user CMake flag split.
- Code comments cite roadmap sections that no longer exist ("Trace",
  "Shared read-only pages"); the design notes (`user.md`, `cpu.md`) hold
  that material. Repoint them when touched.

## Budgets against Zircon (tools/zircon-bench)

Kept from the old roadmap because CLAUDE.md and the bench cite it.

When croi misses a budget, the question is whether the target is
attainable with Zircon's design at all. tools/zircon-bench runs m2's
bench, ported to Zircon at croi's reference pin, under the same VM on the
same machine, interleaved with croi's boots (README there: setup,
`compare.py`, and the rule for reading a missed budget). Every m2 budget
croi misses is mirrored there; one croi meets needs no mirror.

Figures at 6e93cf0, KVM, AMD Ryzen 7 9700X, six interleaved rounds on a
busy host (load 6.5-7.5), so patterns, not measurements. Medians:

| Budget (target) | croi | croi, no idle poll | Zircon | Zircon, no mitigations |
|---|---|---|---|---|
| `syscall.null` (100 ns) | 33 ns | 34 ns | 39 ns | 33 ns |
| `ipc.channel_call` (1 µs) | 1.45 µs | 1.39 µs | 2.24 µs | 2.04 µs |
| `port.wake_median` (2 µs) | 1.86 µs | 6.16 µs | 5.94 µs | 5.77 µs |
| `timer.wake_error_p99` (100 µs) | 26 µs | 35 µs | 1.84 ms | 2.02 ms |

Decisions (2026-10-10): port wake is recorded as a QEMU-with-polling
figure until measured on hardware; IRQ-wait wake is judged on hardware only.

- **`channel_call`, 1 µs: neither kernel meets it.** croi is 0.6-0.8 µs
  faster than Zircon, so Zircon is no evidence the target is attainable
  under KVM. It stays a hardware target; under KVM m2's 1.6 µs limit
  guards against regressions.
- **`port.wake_median`, 2 µs: croi meets it only through idle polling**
  (`croi.idle_poll_us`, 200 µs under a hypervisor, 0 on hardware). Without
  polling croi and Zircon are level at ~6 µs (an IPI and a HLT exit under
  KVM). Any change to the polling default is a change to this budget.
- **`timer.wake_error_p99`, 100 µs: croi meets it; Zircon misses it by
  ~20x** (errors spread over 0-2 ms, unexplained). Late wakes of a halted
  vCPU under host load are the suspect; polling helps here too.
- **`syscall.null`**: met by both; Zircon's mitigations cost ~6 ns.
- **`process.spawn_to_main`, 200 µs: met (~50 µs)**, not mirrored.
  **`irq.wait_wake_median`, 5 µs** is a hardware target.

## Replacing the Todhchai check

`todhchai-check` booted a consumer's own programs on the tree's kernel.
Stand-ins: usertest check 752 (root resource grants ioports 0xCF8-0xCFF
on amd64: the one regression it caught was port 0xCF9 breaking port-based
PCI access), and `boot-plain-machine` (`qemu.sh --plain`: no IOMMU, no
edu device). The ABI half is item 1 above.
