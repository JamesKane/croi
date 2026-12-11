import CKernel
import Synchronization

/// A process's handles (Zircon's handle table; processes come in K7):
/// slots of (object, rights). A handle value names a slot and its
/// generation, so a stale value is caught after the slot is reused: bits
/// 31:10 slot + 1, 9:2 generation, 1:0 set (Zircon's fixed bits).
struct HandleTableRecord: ~Copyable {
    struct Slot {
        var object: UInt64 = 0
        var rights = Rights(rawValue: 0)
        var generation: UInt32 = 0
    }

    let lock = SpinLock()
    var slots = SlotStore()
    var count = 0
}

/// The slots, grown by doubling from the heap, which can say no (a
/// `UniqueArray` traps when the heap is out, and a program fills its table).
@safe struct SlotStore: ~Copyable {
    private var address: UInt64 = 0
    private(set) var count = 0
    private var capacity = 0

    init() {}

    subscript(index: Int) -> HandleTableRecord.Slot {
        unsafeAddress { unsafe UnsafePointer<HandleTableRecord.Slot>(bitPattern: UInt(address))! + index }
        unsafeMutableAddress { unsafe UnsafeMutablePointer<HandleTableRecord.Slot>(bitPattern: UInt(address))! + index }
    }

    /// Adds `slot`; false (nothing changed) if the heap is out.
    mutating func append(_ slot: HandleTableRecord.Slot) -> Bool {
        if count == capacity {
            let grown = max(8, capacity * 2)
            let size = MemoryLayout<HandleTableRecord.Slot>.stride
            guard let raw = unsafe heap.allocate(size: grown * size, alignment: 16) else { return false }
            let slots = unsafe raw.bindMemory(to: HandleTableRecord.Slot.self, capacity: grown)
            if count > 0 {
                let old = unsafe UnsafeMutablePointer<HandleTableRecord.Slot>(bitPattern: UInt(address))!
                unsafe slots.moveInitialize(from: old, count: count)
                unsafe heap.free(UnsafeMutableRawPointer(old))
            }
            address = UInt64(UInt(bitPattern: raw))
            capacity = grown
        }
        unsafe (UnsafeMutablePointer<HandleTableRecord.Slot>(bitPattern: UInt(address))! + count).initialize(to: slot)
        count += 1
        return true
    }

    deinit {
        if address != 0 { unsafe heap.free(UnsafeMutableRawPointer(bitPattern: UInt(address))!) }
    }
}

@safe struct HandleTablePointer {
    let address: UInt64

    var pointee: HandleTableRecord {
        unsafeAddress { unsafe UnsafePointer<HandleTableRecord>(bitPattern: UInt(address))! }
        nonmutating unsafeMutableAddress { unsafe UnsafeMutablePointer<HandleTableRecord>(bitPattern: UInt(address))! }
    }
}

struct HandleTable: ~Copyable {
    private let table: HandleTablePointer

    static var maxHandles: Int { 1 << 20 }

    init() throws(Status) {
        guard let raw = unsafe heap.allocate(size: MemoryLayout<HandleTableRecord>.size,
                                             alignment: max(16, MemoryLayout<HandleTableRecord>.alignment)) else {
            throw .noMemory
        }
        unsafe raw.bindMemory(to: HandleTableRecord.self, capacity: 1).initialize(to: HandleTableRecord())
        table = HandleTablePointer(address: UInt64(UInt(bitPattern: raw)))
    }

    /// A non-owning view of a table that someone else owns and keeps alive
    /// (threads of one process share its table; K7). `forget()` it.
    static func borrowing(address: UInt64) -> HandleTable {
        HandleTable(view: HandleTablePointer(address: address))
    }

    private init(view: HandleTablePointer) {
        table = view
    }

    /// Ends a borrowed view without closing anything.
    @export(interface)
    consuming func forget() {
        discard self
    }

    /// Runs `body` with a borrowed view of the table at `address`.
    static func withBorrowed<R>(_ address: UInt64, _ body: (borrowing HandleTable) throws(Status) -> R) throws(Status) -> R {
        let table = borrowing(address: address)
        let result: R
        do throws(Status) {
            result = try body(table)
        } catch {
            table.forget()
            throw error
        }
        table.forget()
        return result
    }

    /// Identifies the table to observers (for cancellation on close).
    var address: UInt64 { table.address }

    var count: Int { table.pointee.lock.withLock { table.pointee.count } }

    /// Adds a handle owning one reference to `object` (the caller's).
    func add(_ object: ObjectPointer, rights: Rights) throws(Status) -> UInt32 {
        try table.pointee.lock.withLock { () throws(Status) -> UInt32 in
            var index = -1
            for i in 0..<table.pointee.slots.count where table.pointee.slots[i].object == 0 {
                index = i
                break
            }
            if index < 0 {
                guard table.pointee.slots.count < Self.maxHandles else { throw .noResources }
                guard table.pointee.slots.append(HandleTableRecord.Slot()) else { throw .noMemory }
                index = table.pointee.slots.count - 1
            }
            table.pointee.slots[index].object = object.address
            table.pointee.slots[index].rights = rights
            table.pointee.count += 1
            object.header.handleCount.add(1, ordering: .relaxed)
            return Self.value(index, table.pointee.slots[index].generation)
        }
    }

    /// A reference to the object behind `handle`, if it has `rights` (and,
    /// with `type`, is of that type). Zircon's order of errors: bad handle,
    /// wrong type, access denied.
    func get(_ handle: UInt32, type: ObjectType? = nil, rights: Rights = Rights()) throws(Status) -> ObjectRef {
        let object = try table.pointee.lock.withLock { () throws(Status) -> ObjectPointer in
            let index = try slot(handle)
            let entry = table.pointee.slots[index]
            let object = ObjectPointer(address: entry.object)
            if let type, object.header.type != type { throw .wrongType }
            guard entry.rights.isSuperset(of: rights) else { throw .accessDenied }
            object.retain()
            return object
        }
        return ObjectRef(object: object)
    }

    /// `get`, with the handle's rights in `have` from the same lookup
    /// (review fix: `get` then `rights(of:)` took the lock twice, and a
    /// slot reused in between paired one object with another's rights).
    func get(_ handle: UInt32, type: ObjectType? = nil, rights: Rights = Rights(),
             have: inout Rights) throws(Status) -> ObjectRef {
        let (object, held) = try table.pointee.lock.withLock { () throws(Status) -> (ObjectPointer, Rights) in
            let index = try slot(handle)
            let entry = table.pointee.slots[index]
            let object = ObjectPointer(address: entry.object)
            if let type, object.header.type != type { throw .wrongType }
            guard entry.rights.isSuperset(of: rights) else { throw .accessDenied }
            object.retain()
            return (object, entry.rights)
        }
        have = held
        return ObjectRef(object: object)
    }

    /// A handle's rights alone (no object to pair them with).
    func rights(of handle: UInt32) throws(Status) -> Rights {
        try table.pointee.lock.withLock { () throws(Status) -> Rights in
            table.pointee.slots[try slot(handle)].rights
        }
    }

    /// Closes `handle`; waits through it are canceled.
    func close(_ handle: UInt32) throws(Status) {
        let object = try table.pointee.lock.withLock { () throws(Status) -> ObjectPointer in
            let index = try slot(handle)
            let object = ObjectPointer(address: table.pointee.slots[index].object)
            table.pointee.slots[index].object = 0
            table.pointee.slots[index].generation = (table.pointee.slots[index].generation + 1) & 0xFF
            table.pointee.count -= 1
            return object
        }
        Observers.handleClosed(object, table: table.address, handle: handle)
        object.handleGone()
        object.release()
    }

    /// Removes `handle` like `close`, but hands its reference and rights to
    /// the caller instead of dropping them.
    func take(_ handle: UInt32) throws(Status) -> (object: ObjectPointer, rights: Rights) {
        let entry = try table.pointee.lock.withLock { () throws(Status) -> (ObjectPointer, Rights) in
            let index = try slot(handle)
            let entry = table.pointee.slots[index]
            table.pointee.slots[index].object = 0
            table.pointee.slots[index].generation = (table.pointee.slots[index].generation + 1) & 0xFF
            table.pointee.count -= 1
            ObjectPointer(address: entry.object).header.handleCount.subtract(1, ordering: .relaxed)
            return (ObjectPointer(address: entry.object), entry.rights)
        }
        Observers.handleClosed(entry.0, table: table.address, handle: handle)
        return entry
    }

    /// A second handle to the same object with `rights` (a subset of the
    /// original's, or sameRights). Needs the duplicate right.
    func duplicate(_ handle: UInt32, rights: Rights) throws(Status) -> UInt32 {
        var have = Rights()
        let ref = try get(handle, rights: .duplicate, have: &have)
        let wanted = rights.contains(.sameRights) ? have : rights
        guard have.isSuperset(of: wanted) else { throw .invalidArgs }
        ref.object.retain()
        do throws(Status) {
            return try add(ref.object, rights: wanted)
        } catch {
            ref.object.release()
            throw error
        }
    }

    /// Replaces `handle` with a new one with `rights` (a subset); the old
    /// handle is gone even if this fails.
    func replace(_ handle: UInt32, rights: Rights) throws(Status) -> UInt32 {
        var have = Rights()
        let ref = try get(handle, have: &have)
        let wanted = rights.contains(.sameRights) ? have : rights
        guard have.isSuperset(of: wanted) else {
            try close(handle)
            throw .invalidArgs
        }
        // The new handle first: the count never passes through zero, which
        // would run the last handle's hook (a timer would be cancelled).
        ref.object.retain()
        let added: UInt32
        do throws(Status) {
            added = try add(ref.object, rights: wanted)
        } catch {
            ref.object.release()
            try close(handle)
            throw error
        }
        try? close(handle)  // closed meanwhile by another thread: gone either way
        return added
    }

    typealias Entry = (value: UInt32, object: UInt64, rights: Rights)

    /// Every live handle of the table at `address` (a process's, read
    /// under its lock so it can't go): value, object (retained: the caller
    /// releases), rights (ZX_INFO_HANDLE_TABLE, PROCESS_VMOS; K13e).
    static func snapshot(address: UInt64, into entries: inout UniqueArray<Entry>) {
        let table = HandleTablePointer(address: address)
        table.pointee.lock.withLock {
            for i in 0..<table.pointee.slots.count where table.pointee.slots[i].object != 0 {
                let slot = table.pointee.slots[i]
                ObjectPointer(address: slot.object).retain()
                entries.append((Self.value(i, slot.generation), slot.object, slot.rights))
            }
        }
    }

    private func slot(_ handle: UInt32) throws(Status) -> Int {
        guard handle & 3 == 3 else { throw .badHandle }
        let index = Int(handle >> 10) - 1
        guard index >= 0, index < table.pointee.slots.count,
              table.pointee.slots[index].object != 0,
              table.pointee.slots[index].generation == (handle >> 2) & 0xFF else { throw .badHandle }
        return index
    }

    private static func value(_ index: Int, _ generation: UInt32) -> UInt32 {
        UInt32(index + 1) << 10 | (generation & 0xFF) << 2 | 3
    }

    deinit {
        // Closed one at a time, from a handle found under the lock: nothing
        // to allocate while a process dies.
        while true {
            let next = table.pointee.lock.withLock { () -> UInt32? in
                for i in 0..<table.pointee.slots.count where table.pointee.slots[i].object != 0 {
                    return Self.value(i, table.pointee.slots[i].generation)
                }
                return nil
            }
            guard let handle = next else { break }
            try? close(handle)
        }
        let raw = unsafe UnsafeMutablePointer<HandleTableRecord>(bitPattern: UInt(table.address))!
        unsafe raw.deinitialize(count: 1)
        unsafe heap.free(UnsafeMutableRawPointer(raw))
    }
}
