# croi

**A Zircon-style microkernel written in Embedded Swift.**

croi (Irish *croí*, "heart") rewrites Fuchsia's Zircon kernel in Embedded
Swift 6.4. It keeps Zircon's object model, syscall semantics and ABI
constants, and replaces C++ with Swift's ownership model. The kernel has no
ARC and no garbage collection: it uses `~Copyable` types, typed throws and
`Span`, and every unsafe operation is marked under
`-strict-memory-safety`. C and assembly are used only where Swift can't be:
entry code, trap vectors, context switches, user-copy fixups and the
compiler runtime.

It boots on **amd64, arm64 and rv64** from UEFI with ACPI, runs SMP on all
three, and starts Embedded Swift programs from a Zircon-format bootfs
through userboot. Boards and firmware are reached through ACPI only (no
devicetree), and there is no hypervisor.

## Where it is

The kernel is feature-complete against the plan it was written to: every
milestone from K1 to K15 is done. croi was built for Todhchai, a native OS
that ran on it (since deleted) through its launcher, device manager,
virtio drivers, a file system, a framebuffer console and a desktop's
kernel needs; those requirements shaped what is here, and `docs/roadmap.md`
is the record of them.

The work now is **making it right and bringing it back toward Zircon**:

- **Backports from VectraOS**, a fork that kept fixing croi after
  Todhchai's deletion. `docs/backport.md` lists 125 findings by severity.
  Severity 1 and 2 (panics, memory unsafety, leaks, hangs) are done but for a few rows it names (heap exhaustion in array growth, one board-only);
  severity 3 to 5 (wrong results, flaky tests, performance) are open.
- **Zircon is the reference** (`../fuchsia`, pinned in `CLAUDE.md`). Where
  VectraOS and Zircon disagree, Zircon wins; each deliberate difference is
  in `docs/zircon-divergences.md`.
- **Undecided:** whether an address space's lock becomes a blocking Mutex,
  as VectraOS did (`docs/backport.md`, "Since the inventory").
- **Unverified on hardware:** SMMUv2, the SError and watchdog paths, the
  GIC-700 workaround and the IORT named-component sizing. QEMU runs
  everything else.

### What it contains

About 40,000 lines of Swift in the kernel, 5,300 lines of assembly (three
architectures), about 100 lines of C (the compiler runtime and a trace
shim), and the C headers that define the loader, kernel and user ABIs.
Boot tests run the kernel's self-tests and 665 user-space checks on every
architecture.

| Area | State |
|---|---|
| Boot | UEFI loader, handoff ABI, KASLR, EL2 drop, ACPI (MADT, SPCR/DBG2, GTDT, PPTT, RHCT, IORT, DMAR, MCFG) |
| CPU | SMP, IPIs and TLB shootdown, tickless timers, fair + EDF scheduling with priority inheritance and scheduling contexts, CPU reservation, idle and power control |
| Memory | PMM with page loaning, slab heap, VMOs of every child kind (snapshot, slice, reference, COW), resizable and unbounded VMOs, pager with eviction, accounts, JIT reservations, ASIDs |
| Objects | Handles and rights, ports, channels, eventpairs, futexes with owners, timers, FIFOs, sockets, streams, counters, timelines, clocks, jobs, processes, threads, exceptions, profiles |
| Drivers' needs | Resources, physical VMOs, interrupt objects with affinity, MSI/MSI-X, ITS and AIA, BTIs, VT-d, AMD-Vi, SMMUv3 and v2, RISC-V IOMMU, interrupt remapping, SMC |
| User mode | vDSO and shared pages, user FP/SIMD, SMEP/SMAP/PAN/SUM, PAC and BTI, debugger syscalls |
| Observability | Per-CPU trace rings with flow ids, tick and PMU sampling, debuglog, a watchdog; crashlog and lockup detection (in scope) are not built |

Not implemented, by choice or not yet: the hypervisor, IOB, restricted
mode, membarrier, ATS and PRI, two-level SMMUv3 stream tables, amd64
5-level paging. See `docs/zircon-divergences.md`.

### Budgets

Timings are judged by `tools/bench.py` against this machine's history, and
each missed budget is checked against Zircon first
(`tools/zircon-bench`). Figures under KVM on amd64 at the time of the
last recorded run; a shared machine, so typical, not exact:

| Measurement | Value | Budget |
|---|---|---|
| Kernel entry to userboot (self-tests off) | ~77 ms | < 100 ms |
| Spawn a program until its `main` runs | ~50 µs | < 200 µs |
| Null syscall | ~33 ns | < 100 ns |
| `channel_call` round trip, one core, deadline donation | ~1.45 µs | < 1 µs (a hardware target; Zircon measures ~2.2 µs on the same VM) |
| Port wake from another core (median) | ~1.85 µs | < 2 µs (through idle polling under a hypervisor) |
| Real-time wake error, p99 | ~26 µs | < 100 µs |
| Interrupt to the waiting thread (median) | ~12 µs | < 5 µs on hardware |
| Enabled trace event | ~18 ns | < 30 ns |

The Mac this tree is now built on has no KVM, so these were not
re-measured after the VectraOS backports; `tools/bench.py` needs Linux.

## Relationship to Zircon

croi ports Zircon's *semantics*, not its C++ structure. The reference is
`../fuchsia/zircon/` at a pinned revision (see `CLAUDE.md`).

### Kept

What a Zircon user-space program would recognize:

- **Object model:** koids, handles with rights and generations, signals,
  observers, `object_wait_one/many/async`, and Zircon's status codes,
  rights, signal bits and object type numbers.
- **Ports** with the `zx_port_packet_t` layout as the single wait
  primitive.
- **VMOs and VMARs:** anonymous, physical and contiguous VMOs; demand
  paging; commit/decommit; cache operations and cache policy.
- **Scheduler disciplines:** fair (weighted virtual runtime, Zircon's
  priority table) plus deadline (EDF), with Zircon's profile-inheritance
  rules through owned wait queues.
- **vDSO** as the user-space interface, with the clock readable without a
  syscall.
- **Resources** gating privileged operations; the root resource mints the
  rest.
- **IPC and tasks:** channels (with `channel_call` transaction ids),
  events, eventpairs, futexes with owners, timers with slack, jobs,
  processes, threads, exception channels and job policy.
- **Startup:** Zircon's bootfs format, userboot, and the processargs
  bootstrap message; debuglog with Zircon's record layout.
- **Profiles:** `profile_create` / `object_set_profile` with
  `zx_profile_info_t`.
- **Internal designs followed closely:** PmmNode-style physical memory,
  a physmap-backed heap, `acpi_lite`-style table parsing, `mp_sync_exec`
  cross-calls, and RefPtr-style intrusive reference counts.

### Replaced

| Zircon | croi |
|---|---|
| C++ (and some Rust) | Embedded Swift 6.4, ownership only (`~Copyable`, `Ref<T>`, `UniqueArray`) |
| physboot, ZBI, boot shims | A UEFI loader with its own handoff ABI (`lib/handoff`) |
| Devicetree and platform IDs | ACPI only (MADT, SPCR/DBG2, GTDT, PPTT, RHCT, IORT, DMAR…) |
| cmpctmalloc | Slab heap: 13 size classes, bookkeeping in the page records |
| Thread-bound scheduler state | Scheduling contexts separate from threads (seL4 MCS style) |
| ktrace format | Per-CPU 32-byte record rings, lock-free, exported as read-only VMOs, with flow ids shared by a call and its reply |
| Rust userboot | userboot in Embedded Swift |
| GN / Bazel | CMake + Ninja, one tree per architecture |

### Modified or extended

These are additions the first consumer needed. Each was checked against Zircon first.

- **Real-time:** admission control that refuses with a reason against a
  per-user budget; capacity-aware EDF on heterogeneous cores; budget
  overrun packets to a port; IPC deadline donation through
  `channel_call`; reserved CPUs.
- **Memory:** memory accounts with pressure packets; device-local and
  pinned VMOs that are never evicted; atomic view replacement inside a
  reservation; contiguous VMOs with a physical address limit and a boot
  pool.
- **W^X everywhere:** JIT reservations get per-thread write toggling with
  amd64 protection keys, or dual RW/RX views where the hardware has none.
- **Shared read-only pages:** topology, power hints and (later) vblank
  timing, seqlocked and mapped next to the vDSO.
- **Interrupts:** every IRQ, and each MSI-X vector, has an explicit CPU
  affinity (`interrupt_set_affinity`). MSIs go through the GICv3 ITS and
  RISC-V AIA as well as amd64's (Zircon's ITS is unimplemented).
- **DMA:** BTIs carry a DMA address width, a window of device addresses
  and a memory type, which can only be narrowed; a BTI with no IOMMU is a
  recorded trust decision. IOMMUs are core: VT-d, AMD-Vi, SMMUv3 (and
  v1/v2) and the RISC-V IOMMU, with interrupt remapping.
- **Firmware data for user space:** ACPI tables, SMBIOS and the GOP
  framebuffer reach drivers as ZBI-format boot data and physical VMOs
  under resources, with no ZBI boot protocol.
- **Hardening and board bring-up:** SMEP/SMAP, PAN and SUM on every CPU;
  the SBSA watchdog; an arm64 SError policy; DBG2 consoles; SMC resources
  scoped by function-ID range.

### Left out

- **The hypervisor** (guests, VCPUs).
- **Non-UEFI boot:** no devicetree, no ZBI, no legacy BIOS or vendor
  bootloader protocols.
- **Architectures** other than amd64, arm64 and rv64.
- **Fuchsia above the kernel:** components, FIDL, Driver Framework and
  the rest. User space is another project's.

## Building

The toolchain is pinned in `.swift-version` and found through
[swiftly](https://github.com/swiftlang/swiftly). QEMU runs with edk2
firmware from `/usr/share/edk2`; where that is missing (macOS), the images
come from Homebrew's QEMU (`cmake/Edk2.cmake`). On a Mac you also need
Homebrew's bash (4 or later) and coreutils (`timeout`) for `tools/qemu.sh`.

```sh
cmake --workflow --preset amd64     # configure, build, QEMU smoke test
cmake --build --preset arm64        # build only
ninja -C build/rv64 run             # boot interactively (Ctrl-A x quits)
```

Each test boot runs the kernel's self-tests (PMM, heap, SMP, IPIs and
shootdowns, timers, the scheduler, the VM, objects, user mode, IPC,
processes and exceptions, resources, interrupts, MSI, DMA, counters,
timelines, power control refusals, and a framebuffer screendump check),
then userboot starts `bin/m2`, the M2 exit test, which ends by counting
an idle machine's wakeups; then userboot powers the machine off
(`userboot.shutdown=poweroff`) and QEMU must exit by itself.
`croi.selftest=off` on the kernel command line skips the self-tests, as
a production boot would (`boot-lean` tests that path; on arm64 and rv64
`boot-lean-icount` runs it with guest time from instruction counts).

Timings are judged separately from correctness, as the first
consumer's discipline had it: every budget is printed as a `budget name=... value=...`
line, and

```sh
tools/bench.py                       # KVM boots: medians against this machine's history
tools/bench.py --compare <commit>    # this tree against a commit, boots interleaved
tools/zircon-bench/compare.py        # the same budgets measured on Zircon, interleaved
```

A missed budget is checked against Zircon first: if Zircon meets it the
target is attainable, if neither does it is a design decision
(`docs/roadmap.md`, "Budgets against Zircon").

## Layout

| Path | Contents |
|---|---|
| `boot/` | UEFI loader (ELF static PIE converted to PE32+ by `tools/elf2efi.py`) |
| `kernel/Kernel/` | The kernel in Swift: `Vm/`, `Sched/`, `Object/`, `User/`, `Irq/`, `Time/`, `Acpi/`, `Trace/` |
| `kernel/arch/` | Per-arch assembly: entry, exceptions, context switch, SMP trampolines, user copies |
| `lib/` | Shared by loader and kernel: handoff ABI, page tables, text formatting, C runtime |
| `user/` | User-space headers (`croi/syscall.h`), the C user runtime, the vDSO, userboot, `m2` and test programs |
| `tools/` | `mkbootfs.py`, `elf2efi.py`, the QEMU runner, `bench.py`, and `zircon-bench/` (croi's budgets on Zircon) |
| `bench/history/` | Recorded budget runs per machine (`tools/bench.py --record`) |
| `docs/` | Roadmap, Zircon divergences, design notes (`docs/design/`) |

`docs/design/` is the detailed design notebook for each subsystem (indexed
from `CLAUDE.md`, which holds the project rules).

## License

BSD 3-Clause; see [`LICENSE`](LICENSE).
