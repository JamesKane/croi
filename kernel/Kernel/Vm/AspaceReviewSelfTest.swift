import CKernel
import Fmt
import PageTables

/// Boot self-test for the address-space review (VectraOS's wave 3, rows
/// 1, 2, 6 and 12): the work under the aspace lock is bounded, a refused
/// view leaves the old one, and a VMO counts each address space once.
/// Panics on failure.
enum AspaceReviewSelfTest {
    private static var page: UInt64 { KernelLayout.pageSize }

    static func run(_ console: Uart) {
        let limit = UserAspaces.entryLimit
        var step = 0
        do throws(VmError) {
            let a = try UserAspace()

            step = 1
            // MAP_RANGE visits the present pages: a VMO of four pages (one
            // committed) mapped over 64 GiB is one page of work, not
            // 2^28 (it held the lock, masked, for minutes).
            let huge: UInt64 = 1 << 36  // rv64 Sv39 has 2^38 of user space
            let sparse = try Vmo(anonymous: 4 * page)
            let at = try a.map(sparse, size: huge, rights: .read | .write)
            try sparse.commit(offset: page, size: page)
            let began = Clock.now()
            a.record.mapPresent(at, huge)
            guard Clock.now() - began < 2_000_000_000 else { panic("aspace review: MAP_RANGE walked the range") }
            guard a.record.pointee.arch.query(at + page) != nil, a.record.pointee.arch.query(at) == nil,
                  a.record.pointee.arch.query(at + 2 * page) == nil else {
                panic("aspace review: MAP_RANGE mapped the wrong pages")
            }
            try a.unmap(at, size: huge)

            step = 2
            // A VMO lists an address space once, with its count of
            // mappings (task stats were cubic in them).
            let shared = try Vmo(anonymous: 4 * page)
            var bases: InlineArray<3, UInt64> = [0, 0, 0]
            for i in 0..<3 { bases[i] = try a.map(shared, size: page, rights: .read) }
            guard shared.record.pointee.mappers.count == 1, shared.record.mappingCount == 3 else {
                panic("aspace review: a VMO lists an address space once per mapping")
            }
            // findGap: a hole left by an unmap is the first fit again.
            try a.unmap(bases[1], size: page)
            guard try a.map(shared, size: page, rights: .read) == bases[1] else {
                panic("aspace review: the sweep missed a hole")
            }
            try a.unmap(bases[0], size: page)
            try a.unmap(bases[1], size: page)
            try a.unmap(bases[2], size: page)
            guard shared.record.pointee.mappers.count == 0, shared.record.mappingCount == 0 else {
                panic("aspace review: a mapper outlived its mappings")
            }

            step = 3
            // A cap on mappings and regions: refused past it, room again
            // after an unmap.
            UserAspaces.entryLimit = a.mappingCount + a.regionCount + 5
            defer { UserAspaces.entryLimit = limit }
            var held = InlineArray<4, UInt64>(repeating: 0)
            for i in 0..<4 { held[i] = try a.map(shared, size: page, rights: .read) }
            let wide = try a.map(sparse, size: 3 * page, rights: .read)
            do throws(VmError) {
                _ = try a.map(shared, size: page, rights: .read)
                panic("aspace review: a mapping past the cap")
            } catch { guard error == .tooMany else { panic("aspace review: the cap's error") } }
            do throws(VmError) {
                _ = try a.allocateRegion(size: page)
                panic("aspace review: a region past the cap")
            } catch { guard error == .tooMany else { panic("aspace review: the cap's error (region)") } }
            // A change that splits needs two more; refused whole.
            try a.unmap(held[0], size: page)  // removing needs no room
            held[0] = try a.map(shared, size: page, rights: .read)  // and room is back
            do throws(VmError) {
                try a.unmap(wide + page, size: page)  // a split and a trim
                panic("aspace review: a split past the cap")
            } catch { guard error == .tooMany else { panic("aspace review: the cap's error (split)") } }
            for i in 0..<4 { try a.unmap(held[i], size: page) }
            try a.unmap(wide, size: 3 * page)
            UserAspaces.entryLimit = limit

            step = 4
            // An execute fault on a present device page (the tables never
            // make device memory executable on arm64 and rv64) is refused,
            // not "resolved" for the thread to take again for ever.
            #if !arch(x86_64)
            let device = try Vmo(contiguous: page, cache: .device)
            let deviceAt = try a.map(device, size: page, rights: .read | .execute)
            Scheduler.setAspace(a.record)
            let first = UserAspaces.handleFault(at: deviceAt, write: false, execute: true)
            let second = UserAspaces.handleFault(at: deviceAt, write: false, execute: true)
            Scheduler.setAspace(nil)
            guard !second else { panic("aspace review: an execute fault on a device page was resolved again") }
            _ = first
            try a.unmap(deviceAt, size: page)
            #endif

            // A view that can't be inserted leaves the old one: a shared
            // read-only page can only be mapped read (the refusal came
            // after the old view went).
            let reservation = try a.allocateRegion(size: 8 * page, reservation: true)
            let old = try Vmo(anonymous: 2 * page)
            try a.mapView(old, size: 2 * page, at: reservation.base, in: reservation.id, rights: .read | .write)
            let before = a.mappingCount
            let kernelPage = try Vmo(sharedKernelPage: Clock.timePage)
            do throws(VmError) {
                try a.mapView(kernelPage, size: page, at: reservation.base, in: reservation.id, rights: .read | .write)
                panic("aspace review: a writable view of a read-only page")
            } catch { guard error == .invalidArgument else { panic("aspace review: the view's error") } }
            guard a.mappingCount == before, old.record.pointee.mappers.count == 1,
                  a.record.pointee.mappings[0].base == reservation.base else {
                panic("aspace review: a refused view left a hole")
            }
            try a.unmapView(at: reservation.base, size: 2 * page, in: reservation.id)
        } catch {
            console.write("aspace review: failed in step ")
            console.write(decimal: UInt64(step))
            console.write("\n")
            panic("aspace review: setup failed")
        }
        console.write("  aspace review: bounded MAP_RANGE, mapper counts, cap, refused views keep the old\n")
    }
}
