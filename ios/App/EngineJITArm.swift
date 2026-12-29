import Foundation

// BLACKCOMB_ARM_LISTING lets an Intel Mac write the code out to be read; it cannot run it.
#if os(macOS) && (arch(arm64) || BLACKCOMB_ARM_LISTING)
/// The speed compiler for Apple's M chips. Everything it uses has been in all of them since the M1.
///
/// The fast lane's registers stay in memory at x19. x20 is the fuel, x21 the call depth, x22 what was handed in, x23 the end
/// of the register file. The busiest slots of a function live in d8...d31, and d0...d7 are for working things out.
struct ArmAssembler {
    enum Flag: UInt32 { case equal = 0, notEqual, notBelow, below, minus, plus, overflow, noOverflow, above, notAbove, atLeast, less, more, atMost
        var opposite: UInt32 { rawValue ^ 1 }
    }
    private(set) var words: [UInt32] = []
    /// Something was further away than an instruction can reach. Such a program runs the slower way.
    private(set) var tooFar = false
    private var labels: [Int: Int] = [:]
    private var fixups: [(at: Int, label: Int, wide: Bool)] = []
    private var fresh = -1
    private var pool: [UInt64: Int] = [:]
    private var held: [Int32: Int] = [:]
    private var later: [(inout ArmAssembler) -> Void] = []
    var bytes: [UInt8] { words.flatMap { w in [UInt8(w & 255), UInt8(w >> 8 & 255), UInt8(w >> 16 & 255), UInt8(w >> 24)] } }

    private static let base = 19, fuel = 20, depth = 21, given = 22, end = 23, link = 30, sp = 31, zero = 31

    private mutating func put(_ w: UInt32) { words.append(w) }
    /// Most instructions: an operation, where the answer goes, and one or two places it comes from.
    private mutating func put(_ op: UInt32, _ d: Int, _ n: Int, _ m: Int = 0) { put(op | UInt32(m) << 16 | UInt32(n) << 5 | UInt32(d)) }

    // Memory, always in eights
    private mutating func memory(_ op: UInt32, _ r: Int, _ base: Int, _ offset: Int) {
        guard offset >= 0, offset % 8 == 0, offset / 8 < 4096 else { tooFar = true; return }
        put(op | UInt32(offset / 8) << 10, r, base)
    }
    private mutating func read(_ x: Int, _ base: Int, _ offset: Int) { memory(0xF940_0000, x, base, offset) }
    private mutating func write(_ x: Int, _ base: Int, _ offset: Int) { memory(0xF900_0000, x, base, offset) }
    private mutating func readDouble(_ d: Int, _ base: Int, _ offset: Int) { memory(0xFD40_0000, d, base, offset) }
    private mutating func writeDouble(_ d: Int, _ base: Int, _ offset: Int) { memory(0xFD00_0000, d, base, offset) }
    private mutating func push(_ a: Int, _ b: Int) { put(0xA980_0000 | UInt32(0x7E) << 15 | UInt32(b) << 10, a, Self.sp) }   // 16 bytes down
    private mutating func pop(_ a: Int, _ b: Int) { put(0xA8C0_0000 | UInt32(2) << 15 | UInt32(b) << 10, a, Self.sp) }

    // Whole registers
    private mutating func copy(_ to: Int, _ from: Int) { put(0xAA00_03E0, to, 0, from) }
    private mutating func set(_ x: Int, _ v: UInt64) {
        put(0xD280_0000 | UInt32(v & 0xFFFF) << 5 | UInt32(x))
        for part in 1..<4 where v >> (16 * part) & 0xFFFF != 0 { put(0xF280_0000 | UInt32(part) << 21 | UInt32(v >> (16 * part) & 0xFFFF) << 5 | UInt32(x)) }
    }
    private mutating func add(_ to: Int, _ from: Int, _ n: Int) {
        if n < 4096 { put(0x9100_0000 | UInt32(n) << 10, to, from) } else { set(17, UInt64(n)); put(0x8B00_0000, to, from, 17) }
    }
    private mutating func compareWhole(_ a: Int, _ b: Int) { put(0xEB00_001F, 0, a, b) }

    // Doubles
    /// Copied as a whole vector register: the chip does that by renaming, at no cost, but takes two steps to copy a double.
    private mutating func move(_ d: Int, _ n: Int) { if d != n { put(0x4EA0_1C00, d, n, n) } }
    private mutating func compare(_ a: Int, _ b: Int) { put(0x1E60_2000, 0, a, b) }
    private mutating func compareNought(_ a: Int) { put(0x1E60_2008, 0, a) }
    /// The register a slot lives in, or `spare` with its value.
    private mutating func value(_ slot: Int32, _ spare: Int) -> Int {
        if let h = held[slot] { return h }
        readDouble(spare, Self.base, Int(slot) * 8)
        return spare
    }
    private func place(_ slot: Int32) -> Int { held[slot] ?? 0 }
    private mutating func store(_ slot: Int32, _ d: Int) { if let h = held[slot] { move(h, d) } else { writeDouble(d, Self.base, Int(slot) * 8) } }
    private mutating func constant(_ d: Int, _ v: Double) {
        let b = v.bitPattern
        if b == 0 { put(0x9E67_0000, d, Self.zero); return }
        // Small round numbers fit in the instruction itself.
        let top = b >> 54 & 0xFF, low = b & 0xFFFF_FFFF_FFFF
        if low == 0, (b >> 62 & 1 == 0 && top == 0xFF) || (b >> 62 & 1 == 1 && top == 0) {
            let small = UInt32(b >> 63) << 7 | UInt32(top & 1) << 6 | UInt32(b >> 48 & 0x3F)
            put(0x1E60_1000 | small << 13 | UInt32(d))
            return
        }
        let l = pool[b] ?? label()
        pool[b] = l
        fixups.append((words.count, l, false)); put(0x5C00_0000 | UInt32(d))
    }
    /// The held slots still wanted after the instruction being written. The rest need not survive a call.
    private var needed: [(slot: Int32, d: Int)] = []
    private mutating func putBack() { for (slot, d) in needed { writeDouble(d, Self.base, Int(slot) * 8) } }
    private mutating func takeUp() { for (slot, d) in needed { readDouble(d, Self.base, Int(slot) * 8) } }
    private mutating func rarely(_ write: @escaping (inout ArmAssembler) -> Void) {
        let now = needed
        later.append { a in a.needed = now; write(&a) }
    }

    // Going elsewhere
    private mutating func label() -> Int { fresh -= 1; return fresh }
    private mutating func mark(_ l: Int) { labels[l] = words.count }
    private mutating func jump(_ l: Int) { fixups.append((words.count, l, true)); put(0x1400_0000) }
    private mutating func jump(if f: Flag, _ l: Int) { fixups.append((words.count, l, false)); put(0x5400_0000 | f.rawValue) }
    private mutating func jump(unlessNought x: Int, _ l: Int) { fixups.append((words.count, l, false)); put(0xB500_0000 | UInt32(x)) }
    private mutating func call(_ l: Int) { fixups.append((words.count, l, true)); put(0x9400_0000) }
    private mutating func finish() { put(0xD65F_03C0) }
    private mutating func out<F>(_ function: F) {
        let away = needed.filter { $0.d > 15 }      // d8...d15 survive a call to Swift
        for (slot, d) in away { writeDouble(d, Self.base, Int(slot) * 8) }
        push(Self.link, Self.zero)
        set(16, UInt64(unsafeBitCast(function, to: UInt.self))); put(0xD63F_0000, 0, 16)
        pop(Self.link, Self.zero)
        for (slot, d) in away { readDouble(d, Self.base, Int(slot) * 8) }
    }
    private static func entry(_ f: Int) -> Int { -1_000_000 - f }

    mutating func build(_ functions: [(code: [FastUnit.Ins], registers: Int, params: Int, memo: Bool)], memos: [UnsafeMutablePointer<FastUnit.Memo>?]) {
        let limit = label(), bail = label(), leave = label()
        // Everything Swift expects to find again afterwards: x19...x24, x29, x30 and d8...d15.
        let keep: [(UInt32, UInt32, Int, Int)] = [(0xA900_0000, 0xA940_0000, 19, 20), (0xA900_0000, 0xA940_0000, 21, 22), (0xA900_0000, 0xA940_0000, 23, 24),
            (0xA900_0000, 0xA940_0000, 29, 30), (0x6D00_0000, 0x6D40_0000, 8, 9), (0x6D00_0000, 0x6D40_0000, 10, 11), (0x6D00_0000, 0x6D40_0000, 12, 13), (0x6D00_0000, 0x6D40_0000, 14, 15)]
        put(0xD100_0000 | 128 << 10, Self.sp, Self.sp)
        for (n, k) in keep.enumerated() { put(k.0 | UInt32(n * 2) << 15 | UInt32(k.3) << 10, k.2, Self.sp) }
        copy(Self.given, 0)
        add(9, Self.sp, 0); write(9, Self.given, 8)
        read(Self.fuel, Self.given, 0); read(Self.end, Self.given, 40); read(Self.base, Self.given, 48)
        copy(Self.depth, Self.zero)
        read(9, Self.given, 32); add(Self.sp, 9, 0)
        call(Self.entry(0))
        writeDouble(0, Self.given, 24)
        set(0, 0)
        mark(leave)
        write(Self.fuel, Self.given, 0)
        read(9, Self.given, 8); add(Self.sp, 9, 0)
        for (n, k) in keep.enumerated() { put(k.1 | UInt32(n * 2) << 15 | UInt32(k.3) << 10, k.2, Self.sp) }
        add(Self.sp, Self.sp, 128)
        finish()
        mark(limit); set(0, 1); jump(leave)
        mark(bail); set(0, 2); jump(leave)

        // Instruction i of function f has label f * 100_000 + i. Labels made here are negative.
        for (f, function) in functions.enumerated() {
            held = FastShape.busiest(function.code, room: 24, from: 8)
            let code = function.code, targets = FastShape.targets(code)
            let slots = held.sorted { $0.value < $1.value }.map { (slot: $0.key, d: $0.value) }, wanted = FastShape.wanted(code, slots.map(\.slot))
            func among(_ bits: UInt32) -> [(slot: Int32, d: Int)] { slots.enumerated().filter { bits >> UInt32($0.offset) & 1 == 1 }.map(\.element) }
            needed = among(wanted[0])
            mark(Self.entry(f)); takeUp()
            var n = 0
            while n < code.count {
                mark(f * 100_000 + n)
                needed = among(wanted[n + 1] | (n + 1 < code.count && FastShape.isTest(code[n + 1].op) ? wanted[n + 2] | wanted[Int(code[n + 1].a)] : 0))
                if let used = together(at: n, in: f, code, targets, functions, memos, limit: limit, bail: bail) { n += used; continue }
                write(code[n], in: f, functions, memos, limit: limit, bail: bail)
                n += 1
            }
            mark(f * 100_000 + code.count)
            put(0xD420_0000)      // never reached; a jump after two returns still needs somewhere to point
            let rare = later
            later = []
            for write in rare { write(&self) }
        }
        if words.count % 2 != 0 { put(0xD420_0000) }
        for (v, l) in pool { labels[l] = words.count; put(UInt32(truncatingIfNeeded: v)); put(UInt32(v >> 32)) }
        guard words.count < 250_000 else { tooFar = true; return }       // a conditional jump reaches a megabyte
        for fix in fixups {
            let gap = labels[fix.label]! - fix.at
            words[fix.at] |= fix.wide ? UInt32(truncatingIfNeeded: gap) & 0x3FF_FFFF : (UInt32(truncatingIfNeeded: gap) & 0x7_FFFF) << 5
        }
    }

    // MARK: Whole numbers

    /// The double in `d` as a whole number above nought in register `x`; anything else goes to `slow`.
    private mutating func whole(_ x: Int, _ d: Int, _ slow: Int) {
        put(0x9E78_0000, x, d); put(0x9E62_0000, 3, x); compare(d, 3); jump(if: .notEqual, slow)
        put(0xD100_0000 | 1 << 10, 9, x); put(0xD340_FC00 | 62 << 16, 9, 9); jump(unlessNought: 9, slow)      // 1 up to 2^62
    }
    private static func isWhole(_ k: Double) -> Bool { k >= 1 && k <= 4_503_599_627_370_496 && k == k.rounded(.towardZero) }

    private mutating func remainder(_ i: FastUnit.Ins) {
        let slow = label(), done = label()
        let a = value(i.b, 0), power = i.op == .remK && FastShape.isPowerOfTwo(i.k), d = place(i.a)
        if i.op == .remK, !Self.isWhole(i.k) { jump(slow) } else {
            whole(10, a, slow)
            if power {
                if i.k == 1 { copy(10, Self.zero) } else { put(0x9240_0000 | UInt32(Int(i.k).trailingZeroBitCount - 1) << 10, 10, 10) }
            } else {
                if i.op == .remK { set(11, UInt64(i.k)) } else { whole(11, value(i.c, 1), slow) }
                put(0x9AC0_0800, 12, 10, 11); put(0x9B00_8000 | 10 << 10, 10, 12, 11)
            }
            put(0x9E62_0000, d, 10)
        }
        mark(done); store(i.a, d)
        rarely { a in a.mark(slow); a.slowRemainder(i); a.move(d, 0); a.jump(done) }
    }
    private mutating func slowRemainder(_ i: FastUnit.Ins) {
        let b = i.op == .remK ? 1 : value(i.c, 1)
        if i.op == .remK { constant(1, i.k) } else { move(1, b) }
        move(0, value(i.b, 0))
        out(remainderCall)
    }

    /// `n % d === 0`: leaves "equal" set when the divisor goes in exactly.
    private mutating func divides(_ i: FastUnit.Ins) {
        let slow = label(), ready = label()
        let a = value(i.b, 0)
        if i.op == .remK && FastShape.isPowerOfTwo(i.k) {
            let bits = Int(i.k).trailingZeroBitCount, wide = label()
            // Made for JavaScript: to a 32-bit whole number, saying whether that was exact.
            put(0x1E7E_0000, 10, a); jump(if: .notEqual, wide)
            if bits == 0 { compareWhole(Self.zero, Self.zero) } else { put(0x7200_0000 | UInt32(bits - 1) << 10, Self.zero, 10) }
            rarely { s in
                s.mark(wide)
                s.whole(10, a, slow)
                if bits == 0 { s.compareWhole(Self.zero, Self.zero) } else { s.put(0xF240_0000 | UInt32(bits - 1) << 10, Self.zero, 10) }
                s.jump(ready)
            }
        } else if i.op == .remK, !Self.isWhole(i.k) { jump(slow) } else {
            whole(10, a, slow)
            if i.op == .remK { set(11, UInt64(i.k)) } else { whole(11, value(i.c, 1), slow) }
            put(0x9AC0_0800, 12, 10, 11); put(0x9B00_7C00, 12, 12, 11); compareWhole(12, 10)
        }
        mark(ready)
        rarely { s in s.mark(slow); s.slowRemainder(i); s.compareNought(0); s.jump(ready) }
    }

    /// The same for a power of two, with the answer in d4: all ones when it goes in, else nought.
    private mutating func goesIn(_ i: FastUnit.Ins) {
        let slow = label(), ready = label(), a = value(i.b, 0)
        put(0x5EE1_B800, 4, a); put(0x5E61_D800, 3, 4); compare(a, 3); jump(if: .notEqual, slow)      // whole?
        constant(3, 9_223_372_036_854_775_808); compare(a, 3); jump(if: .equal, slow)                 // one more than fits
        put(0x5F00_5400 | UInt32(128 - Int(i.k).trailingZeroBitCount) << 16, 4, 4)                    // only the low bits
        put(0x5EE0_9800, 4, 4)
        mark(ready)
        rarely { s in s.mark(slow); s.slowRemainder(i); s.put(0x5EE0_D800, 4, 0); s.jump(ready) }
    }

    // MARK: Tests and choices

    /// Sets the flags for a conditional jump and says which of them means "jump". Each also gets not-a-number right.
    private mutating func test(_ i: FastUnit.Ins) -> Flag {
        func pair() { let a = value(i.b, 0), b = value(i.c, 1); compare(a, b) }
        func withK() { let a = value(i.b, 0); if i.k == 0 { compareNought(a) } else { constant(1, i.k); compare(a, 1) } }
        func truth() { put(0x1E60_C000, 1, value(i.b, 0)); compareNought(1) }
        switch i.op {
        case .ifTrue: truth(); return .more
        case .unlessTrue: truth(); return .atMost
        case .ifLess: pair(); return .minus
        case .unlessLess: pair(); return .plus
        case .ifLessEqual: pair(); return .notAbove
        case .unlessLessEqual: pair(); return .above
        case .ifEqual: pair(); return .equal
        case .unlessEqual: pair(); return .notEqual
        case .ifLessK: withK(); return .minus
        case .unlessLessK: withK(); return .plus
        case .ifLessEqualK: withK(); return .notAbove
        case .unlessLessEqualK: withK(); return .above
        case .ifMoreK: withK(); return .more
        case .unlessMoreK: withK(); return .atMost
        case .ifMoreEqualK: withK(); return .atLeast
        case .unlessMoreEqualK: withK(); return .less
        case .ifEqualK: withK(); return .equal
        default: withK(); return .notEqual
        }
    }

    /// A remainder only compared with nought, and a small if/else, are each done in one go. Returns how many instructions were dealt with.
    private mutating func together(at n: Int, in f: Int, _ code: [FastUnit.Ins], _ targets: [Int: Int],
                                   _ functions: [(code: [FastUnit.Ins], registers: Int, params: Int, memo: Bool)],
                                   _ memos: [UnsafeMutablePointer<FastUnit.Memo>?], limit: Int, bail: Int) -> Int? {
        let i = code[n]
        var divisibility = false
        if i.op == .rem || i.op == .remK, n + 1 < code.count, targets[n + 1] == nil {
            let j = code[n + 1]
            divisibility = (j.op == .ifEqualK || j.op == .unlessEqualK) && j.b == i.a && j.k == 0 && !FastShape.live(i.a, from: [n + 2, Int(j.a)], code)
        }
        let h = divisibility ? n + 1 : n
        guard FastShape.isTest(code[h].op) else { return nil }
        let sides = FastShape.sides(of: h, code, targets), head = code[h]
        guard divisibility || sides != nil else { return nil }
        var flag = Flag.equal
        // Going from doubles to whole registers and back is slow on these chips, so a choice stays among the doubles.
        let among = divisibility && sides != nil && i.op == .remK && i.k > 1 && FastShape.isPowerOfTwo(i.k)
        if among { goesIn(i) } else if divisibility { divides(i); flag = head.op == .ifEqualK ? .equal : .notEqual } else { flag = test(head) }
        guard let sides else { jump(if: flag, f * 100_000 + Int(head.a)); return 2 }
        // Both sides are worked out, their answers kept apart, and one is picked. Sums leave the flags alone.
        // The second side's answer goes straight where it belongs: by then everything that was there has been read.
        let result = code[sides.other.upperBound - 1].a, d = held[result] ?? 7
        for (range, slot, d) in [(sides.first, Int32(-2), 6), (sides.other, Int32(-3), d)] {
            held[slot] = d
            for k in range {
                var step = code[k]
                if k == range.upperBound - 1 { step.a = slot }
                write(step, in: f, functions, memos, limit: limit, bail: bail)
            }
        }
        held[-2] = nil; held[-3] = nil
        // The jump would go to the second side, so when it is not wanted the first is put over it.
        if among { put(head.op == .ifEqualK ? 0x2EE0_1C00 : 0x2EA0_1C00, d, 6, 4) }
        else { put(0x1E60_0C00 | flag.rawValue << 12, d, d, 6) }
        store(result, d)
        return sides.other.upperBound - n
    }

    // MARK: One instruction

    private mutating func pair(_ i: FastUnit.Ins, _ op: UInt32) { let a = value(i.b, 0), b = value(i.c, 1), d = place(i.a); put(op, d, a, b); store(i.a, d) }
    private mutating func withK(_ i: FastUnit.Ins, _ op: UInt32, _ k: Double) { let a = value(i.b, 0), d = place(i.a); constant(1, k); put(op, d, a, 1); store(i.a, d) }
    private mutating func single(_ i: FastUnit.Ins, _ op: UInt32) { let a = value(i.b, 0), d = place(i.a); put(op, d, a); store(i.a, d) }
    private mutating func outside<F>(_ i: FastUnit.Ins, _ function: F, two: Bool) {
        if two { move(1, value(i.c, 1)) }
        move(0, value(i.b, 0)); out(function); store(i.a, 0)
    }
    /// Two JavaScript 32-bit whole numbers in, one out.
    private mutating func bits(_ i: FastUnit.Ins, _ op: UInt32, unsigned: Bool = false) {
        put(0x1E7E_0000, 10, value(i.b, 0)); put(0x1E7E_0000, 11, value(i.c, 1)); put(op, 10, 10, 11)
        let d = place(i.a)
        put(unsigned ? 0x1E63_0000 : 0x1E62_0000, d, 10); store(i.a, d)
    }
    /// x12 points at the numbers of list `b`, x10 is the place in it named by register `c`.
    private mutating func item(_ i: FastUnit.Ins, bail: Int) {
        let l = Int(i.b) * MemoryLayout<FastList>.stride
        put(0x1E7E_0000, 10, value(i.c, 1)); jump(if: .notEqual, bail)
        read(11, Self.given, 16)
        read(12, 11, l + MemoryLayout<FastList>.offset(of: \.count)!)
        compareWhole(10, 12); jump(if: .notBelow, bail)      // as unsigned, so below zero is out too
        read(12, 11, l + MemoryLayout<FastList>.offset(of: \.items)!)
    }

    private mutating func write(_ i: FastUnit.Ins, in f: Int, _ functions: [(code: [FastUnit.Ins], registers: Int, params: Int, memo: Bool)],
                                _ memos: [UnsafeMutablePointer<FastUnit.Memo>?], limit: Int, bail: Int) {
        switch i.op {
        case .move: if let d = held[i.a] { move(d, value(i.b, d)) } else { store(i.a, value(i.b, 0)) }
        case .load: let d = place(i.a); constant(d, i.k); store(i.a, d)
        case .add: pair(i, 0x1E60_2800)
        case .sub: pair(i, 0x1E60_3800)
        case .mul: pair(i, 0x1E60_0800)
        case .div: pair(i, 0x1E60_1800)
        case .addK: withK(i, 0x1E60_2800, i.k)
        case .subK: withK(i, 0x1E60_3800, i.k)
        case .mulK: withK(i, 0x1E60_0800, i.k)
        case .divK: if FastShape.isPowerOfTwo(i.k) { withK(i, 0x1E60_0800, 1 / i.k) } else { withK(i, 0x1E60_1800, i.k) }
        case .rem, .remK: remainder(i)
        case .max: pair(i, 0x1E60_4800)
        case .min: pair(i, 0x1E60_5800)
        case .negate: single(i, 0x1E61_4000)
        case .abs: single(i, 0x1E60_C000)
        case .sqrt: single(i, 0x1E61_C000)
        case .floor: single(i, 0x1E65_4000)
        case .ceil: single(i, 0x1E64_C000)
        case .trunc: single(i, 0x1E65_C000)
        case .pow: outside(i, powerCall, two: true)
        case .atan2: outside(i, atan2Call, two: true)
        case .hypot: outside(i, hypotCall, two: true)
        case .round: outside(i, roundCall, two: false)
        case .maths:
            if let direct = libm[FastCompiler.slowMaths[Int(i.c)].0] { outside(i, direct, two: false) }
            else { move(0, value(i.b, 0)); set(0, UInt64(i.c)); out(mathsCall); store(i.a, 0) }
        case .not:
            put(0x1E60_C000, 1, value(i.b, 0)); compareNought(1)
            put(0x1A9F_07E0 | Flag.atMost.opposite << 12, 10, 0)
            let d = place(i.a); put(0x1E62_0000, d, 10); store(i.a, d)
        case .bitNot:
            put(0x1E7E_0000, 10, value(i.b, 0)); put(0x2A20_03E0, 10, 0, 10)
            let d = place(i.a); put(0x1E62_0000, d, 10); store(i.a, d)
        case .bitAnd: bits(i, 0x0A00_0000)
        case .bitOr: bits(i, 0x2A00_0000)
        case .bitXor: bits(i, 0x4A00_0000)
        case .left: bits(i, 0x1AC0_2000)
        case .right: bits(i, 0x1AC0_2800)
        case .rightZero: bits(i, 0x1AC0_2400, unsigned: true)

        case .jump: jump(f * 100_000 + Int(i.a))
        case .ifTrue, .unlessTrue, .ifLess, .unlessLess, .ifLessEqual, .unlessLessEqual, .ifEqual, .unlessEqual, .ifLessK, .unlessLessK,
             .ifMoreK, .unlessMoreK, .ifLessEqualK, .unlessLessEqualK, .ifMoreEqualK, .unlessMoreEqualK, .ifEqualK, .unlessEqualK:
            let flag = test(i)
            jump(if: flag, f * 100_000 + Int(i.a))

        case .tick: burn(limit)
        case .call: call(i, functions, memos, limit: limit)
        case .give: move(0, value(i.b, 0)); finish()
        case .stop: needed = held.filter { $0.key <= FastCompiler.outerRoom }.map { ($0.key, $0.value) }; putBack(); constant(0, 0); finish()

        case .item: item(i, bail: bail); let d = place(i.a); put(0xFC60_7800, d, 12, 10); store(i.a, d)
        case .setItem: item(i, bail: bail); put(0xFC20_7800, value(i.a, 0), 12, 10)
        case .count:
            read(11, Self.given, 16)
            read(11, 11, Int(i.b) * MemoryLayout<FastList>.stride + MemoryLayout<FastList>.offset(of: \.count)!)
            let d = place(i.a); put(0x9E62_0000, d, 11); store(i.a, d)
        case .push:
            move(0, value(i.c, 0)); read(0, Self.given, 16); set(1, UInt64(i.b))
            out(pushCall)
            compareNought(0); jump(if: .minus, limit)
            store(i.a, 0)
        }
    }

    private mutating func burn(_ limit: Int) { put(0xF100_0000 | 1 << 10, Self.fuel, Self.fuel); jump(if: .minus, limit) }

    private mutating func call(_ i: FastUnit.Ins, _ functions: [(code: [FastUnit.Ins], registers: Int, params: Int, memo: Bool)],
                               _ memos: [UnsafeMutablePointer<FastUnit.Memo>?], limit: Int) {
        let next = Int(i.b), called = functions[next], up = Int(i.c) * 8
        burn(limit)
        set(9, UInt64(FastStack.depth)); compareWhole(Self.depth, 9); jump(if: .equal, limit)
        add(9, Self.base, up + called.registers * 8); compareWhole(9, Self.end); jump(if: .above, limit)
        putBack()      // the one called uses the same registers, and reads its arguments from memory
        for (slot, d) in held where slot >= i.c && Int(slot - i.c) < called.params && !needed.contains(where: { $0.slot == slot }) { writeDouble(d, Self.base, Int(slot) * 8) }
        func enter() {
            push(Self.base, Self.link)
            add(Self.base, Self.base, up); add(Self.depth, Self.depth, 1)
            call(Self.entry(next))
            put(0xD100_0000 | 1 << 10, Self.depth, Self.depth)
            pop(Self.base, Self.link)
        }
        let done = label()
        if let memo = memos[next] {
            let plain = label(), miss = label()
            let first = value(i.c, 0)
            compare(first, first); jump(if: .notEqual, plain)
            put(0x9E66_0000, 10, first); add(10, 10, 1)                       // the tag: never 0, which marks an empty place
            if called.params > 1 { read(11, Self.base, up + 8) } else { copy(11, Self.zero) }
            put(0xCA40_0000 | 32 << 10, 12, 10, 10)                           // x12 = x10 ^ x10 >> 32
            put(0xCA40_0000 | 29 << 10, 13, 11, 11)
            set(14, 0xC2B2_AE3D_27D4_EB4F); put(0x9B00_7C00, 13, 13, 14); put(0xCA00_0000, 12, 12, 13)
            set(14, 0x9E37_79B9_7F4A_7C15); put(0x9B00_7C00, 12, 12, 14)
            put(0xD340_FC00 | UInt32(64 - FastUnit.memoBits) << 16, 12, 12)
            set(14, UInt64(MemoryLayout<FastUnit.Memo>.stride)); put(0x9B00_7C00, 12, 12, 14)
            set(14, UInt64(UInt(bitPattern: memo))); put(0x8B00_0000, 12, 12, 14)
            read(13, 12, 0); compareWhole(13, 10); jump(if: .notEqual, miss)
            read(13, 12, 8); compareWhole(13, 11); jump(if: .notEqual, miss)
            readDouble(0, 12, 16); store(i.a, 0); jump(done)
            mark(miss)
            push(10, 11); push(12, Self.zero)
            enter()
            pop(12, Self.zero); pop(10, 11)
            write(10, 12, 0); write(11, 12, 8); writeDouble(0, 12, 16)
            takeUp(); store(i.a, 0); jump(done)
            mark(plain)
        }
        enter(); takeUp(); store(i.a, 0)
        mark(done)
    }
}
#endif
