import Foundation
#if os(macOS)
import Darwin
#endif

/// The fast lane's instructions turned into the processor's own, so nothing is looked up while they run. Macs only: this
/// file writes for Intel and EngineJITArm.swift for the M chips. iPhone and iPad do not let an app run code it has written,
/// and a Mac may refuse too; then `init` gives nil and the loop in `EngineFast.swift` does the work, with the same answers.
///
/// On Intel the fast lane's registers stay in memory at rbx. r12 is the fuel, r13 the call depth, r14 what was handed in,
/// r15 the end of the register file. Calls use the processor's own call and return, on a stack big enough for them.
final class FastNative {
#if os(macOS)
    private let memory: UnsafeMutableRawPointer
    private let size: Int

    private typealias Entry = @convention(c) (UnsafeMutablePointer<Int>) -> Int
#if arch(x86_64)
    /// AVX: every Intel Mac since 2011.
    private static let modern: Bool = {
        var yes: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.avx1_0", &yes, &size, nil, 0) == 0 && yes == 1
    }()
#endif
    static let off = ProcessInfo.processInfo.environment["BLACKCOMB_NOJIT"] != nil

    init?(_ functions: [(code: [FastUnit.Ins], registers: Int, params: Int, memo: Bool)], memos: [UnsafeMutablePointer<FastUnit.Memo>?]) {
        // Labels are numbered on the assumption that no program is enormous; one that is runs the slower way.
        guard !Self.off, functions.reduce(0, { $0 + $1.code.count }) < 20_000 else { return nil }
#if arch(arm64)
        var a = ArmAssembler()
        a.build(functions, memos: memos)
        guard !a.tooFar else { return nil }
#else
        guard Self.modern else { return nil }
        var a = IntelAssembler()
        a.build(functions, memos: memos)
#endif
        size = (a.bytes.count + 16383) & ~16383
        guard let raw = mmap(nil, size, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0), raw != MAP_FAILED else { return nil }
        // Never writable and runnable at once: M chips switch between the two for this thread, Intel for these pages.
#if arch(arm64)
        pthread_jit_write_protect_np(0)
        a.bytes.withUnsafeBytes { raw.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        pthread_jit_write_protect_np(1)
        sys_icache_invalidate(raw, a.bytes.count)
#else
        guard mprotect(raw, size, PROT_READ | PROT_WRITE) == 0 else { munmap(raw, size); return nil }
        a.bytes.withUnsafeBytes { raw.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        guard mprotect(raw, size, PROT_READ | PROT_EXEC) == 0 else { munmap(raw, size); return nil }
#endif
        memory = raw
    }

    deinit { munmap(memory, size) }

    /// 0 finished, 1 ran out of fuel or room, 2 read past a list.
    func run(context: UnsafeMutablePointer<Int>) -> Int { unsafeBitCast(memory, to: Entry.self)(context) }
#else
    static let off = false
    init?(_ functions: [(code: [FastUnit.Ins], registers: Int, params: Int, memo: Bool)], memos: [UnsafeMutablePointer<FastUnit.Memo>?]) { return nil }
    func run(context: UnsafeMutablePointer<Int>) -> Int { 1 }
#endif
}

/// What both compilers need to know about a function before writing it.
enum FastShape {
    /// The `room` slots this function touches most, loops counting for much more.
    static func busiest(_ code: [FastUnit.Ins], room: Int, from first: Int) -> [Int32: Int] {
        var depth = [Int](repeating: 0, count: code.count)
        for (n, i) in code.enumerated() {
            switch i.op {
            case .add, .sub, .mul, .div, .rem, .pow, .move, .load, .addK, .subK, .mulK, .divK, .remK, .negate, .not, .bitNot, .bitAnd, .bitOr,
                 .bitXor, .left, .right, .rightZero, .sqrt, .abs, .floor, .ceil, .trunc, .round, .max, .min, .atan2, .hypot, .maths,
                 .tick, .call, .give, .stop, .item, .setItem, .count, .push: break
            default: if Int(i.a) <= n { for m in Int(i.a)...n { depth[m] += 1 } }
            }
        }
        var weight: [Int32: Int] = [:]
        for (n, i) in code.enumerated() {
            var used: [Int32]
            switch i.op {
            case .jump, .tick, .stop: used = []
            case .load, .count: used = [i.a]
            case .move, .addK, .subK, .mulK, .divK, .remK, .negate, .not, .bitNot, .sqrt, .abs, .floor, .ceil, .trunc, .round, .maths: used = [i.a, i.b]
            case .add, .sub, .mul, .div, .rem, .pow, .bitAnd, .bitOr, .bitXor, .left, .right, .rightZero, .max, .min, .atan2, .hypot: used = [i.a, i.b, i.c]
            case .ifTrue, .unlessTrue, .ifLessK, .unlessLessK, .ifMoreK, .unlessMoreK, .ifLessEqualK, .unlessLessEqualK, .ifMoreEqualK,
                 .unlessMoreEqualK, .ifEqualK, .unlessEqualK, .give: used = [i.b]
            case .ifLess, .unlessLess, .ifLessEqual, .unlessLessEqual, .ifEqual, .unlessEqual: used = [i.b, i.c]
            case .call: used = [i.a]
            case .item, .setItem, .push: used = [i.a, i.c]
            }
            for slot in used { weight[slot, default: 0] += 1 << min(depth[n] * 4, 20) }
        }
        let best = weight.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(room)
        return Dictionary(uniqueKeysWithValues: best.enumerated().map { ($0.element.key, $0.offset + first) })
    }

    static func isTest(_ op: FastUnit.Code) -> Bool {
        switch op {
        case .ifTrue, .unlessTrue, .ifLess, .unlessLess, .ifLessEqual, .unlessLessEqual, .ifEqual, .unlessEqual, .ifLessK, .unlessLessK,
             .ifMoreK, .unlessMoreK, .ifLessEqualK, .unlessLessEqualK, .ifMoreEqualK, .unlessMoreEqualK, .ifEqualK, .unlessEqualK: true
        default: false
        }
    }

    static func targets(_ code: [FastUnit.Ins]) -> [Int: Int] {
        var counts: [Int: Int] = [:]
        for i in code where i.op == .jump || isTest(i.op) { counts[Int(i.a), default: 0] += 1 }
        return counts
    }

    static func reads(_ i: FastUnit.Ins, _ slot: Int32) -> Bool {
        switch i.op {
        case .load, .jump, .tick, .stop, .count: false
        case .move, .addK, .subK, .mulK, .divK, .remK, .negate, .not, .bitNot, .sqrt, .abs, .floor, .ceil, .trunc, .round, .maths, .ifTrue,
             .unlessTrue, .ifLessK, .unlessLessK, .ifMoreK, .unlessMoreK, .ifLessEqualK, .unlessLessEqualK, .ifMoreEqualK,
             .unlessMoreEqualK, .ifEqualK, .unlessEqualK, .give: i.b == slot
        case .add, .sub, .mul, .div, .rem, .pow, .bitAnd, .bitOr, .bitXor, .left, .right, .rightZero, .max, .min, .atan2, .hypot, .ifLess,
             .unlessLess, .ifLessEqual, .unlessLessEqual, .ifEqual, .unlessEqual: i.b == slot || i.c == slot
        case .call: slot >= i.c
        case .item, .push: i.c == slot
        case .setItem: i.a == slot || i.c == slot
        }
    }

    /// For each instruction, which of `slots` (the first is bit 0) hold something that is still wanted when it is reached.
    static func wanted(_ code: [FastUnit.Ins], _ slots: [Int32]) -> [UInt32] {
        var uses = [UInt32](repeating: 0, count: code.count), kills = uses, out = [UInt32](repeating: 0, count: code.count + 1)
        for (n, i) in code.enumerated() {
            for (b, slot) in slots.enumerated() {
                if reads(i, slot) || (i.op == .stop && slot <= FastCompiler.outerRoom) { uses[n] |= 1 << UInt32(b) }
                if answers(i.op), i.a == slot { kills[n] |= 1 << UInt32(b) }
            }
        }
        var changed = true
        while changed {
            changed = false
            for n in code.indices.reversed() {
                let i = code[n]
                var after: UInt32 = i.op == .jump || i.op == .give || i.op == .stop ? 0 : out[n + 1]
                if i.op == .jump || isTest(i.op) { after |= out[Int(i.a)] }
                let now = uses[n] | after & ~kills[n]
                if now != out[n] { out[n] = now; changed = true }
            }
        }
        return out
    }

    /// Whether what is in `slot` can still be looked at from any of `from` on. When in doubt, yes.
    static func live(_ slot: Int32, from: [Int], _ code: [FastUnit.Ins]) -> Bool {
        var seen = Set<Int>(), left = from
        while let n = left.popLast() {
            guard n < code.count, seen.insert(n).inserted else { continue }
            if seen.count > 400 { return true }
            let i = code[n]
            if reads(i, slot) { return true }
            switch i.op {
            case .stop: if slot <= FastCompiler.outerRoom { return true }     // variables are read back after a loop
            case .give: break
            case .jump: left.append(Int(i.a))
            case .tick, .setItem: left.append(n + 1)
            default:
                if isTest(i.op) { left.append(Int(i.a)); left.append(n + 1) }
                else if i.a != slot { left.append(n + 1) }
            }
        }
        return false
    }

    /// An `if`/`else` at `h` whose sides are a few sums each, ending in the same place.
    static func sides(of h: Int, _ code: [FastUnit.Ins], _ targets: [Int: Int]) -> (first: Range<Int>, other: Range<Int>)? {
        let e = Int(code[h].a), m = e - 1
        guard m > h + 1, m < code.count, code[m].op == .jump else { return nil }
        let end = Int(code[m].a)
        guard end > e, end <= code.count, m - h - 1 <= 4, end - e <= 4, targets[e] == 1,
              ((h + 1)..<end).allSatisfy({ $0 == e || targets[$0] == nil }) else { return nil }
        let first = (h + 1)..<m, other = e..<end
        let cheap: Set<FastUnit.Code> = [.move, .load, .add, .sub, .mul, .div, .addK, .subK, .mulK, .divK, .negate, .abs]
        let result = code[end - 1].a
        guard code[first].allSatisfy({ cheap.contains($0.op) }), code[other].allSatisfy({ cheap.contains($0.op) }),
              code[m - 1].a == result else { return nil }
        for side in [first, other] {
            for i in code[side].dropLast() where i.a == result || live(i.a, from: [end], code) { return nil }
        }
        // The second side must not see what the first left behind.
        let left = Set(code[first].dropLast().map(\.a))
        var written = Set<Int32>()
        for i in code[other] {
            if left.subtracting(written).contains(where: { reads(i, $0) }) { return nil }
            written.insert(i.a)
        }
        return (first, other)
    }

    static func isPowerOfTwo(_ k: Double) -> Bool { k >= 1 && k <= 2_147_483_648 && k.significandBitPattern == 0 }

    /// Takes out steps that only carry a number from one place to another, and puts constants into the sums that use them.
    static func tidy(_ given: [FastUnit.Ins]) -> [FastUnit.Ins] {
        guard given.count < 5000 else { return given }
        var code = given
        let targets = targets(code)
        // A step that is no longer wanted becomes a jump to the next one until they are all taken out at the end.
        func drop(_ n: Int) { code[n] = .init(op: .jump, a: Int32(n + 1)) }
        for n in code.indices.dropLast() {
            let i = code[n], j = code[n + 1]
            if i.op == .load, targets[n + 1] == nil, j.a == i.a || !live(i.a, from: [n + 2], code) {
                let first = j.b == i.a, second = j.c == i.a
                let other: FastUnit.Code? = switch j.op {
                case .add where first != second: .addK
                case .mul where first != second: .mulK
                case .sub where second && !first: .subK
                case .div where second && !first: .divK
                default: nil
                }
                if let other { code[n + 1] = .init(op: other, a: j.a, b: first ? j.c : j.b, k: i.k); drop(n); continue }
            }
            if answers(i.op), j.op == .move, j.b == i.a, j.a != i.a, targets[n + 1] == nil, !live(i.a, from: [n + 2], code) {
                code[n].a = j.a
                drop(n + 1)
            }
        }
        // The same where the two sides of an `if` meet.
        for m in code.indices where code[m].op == .jump && m > 0 && targets[m] == nil {
            let end = Int(code[m].a)
            guard end > m + 1, end < code.count, targets[end] == 1, code[end].op == .move else { continue }
            let from = code[end].b, to = code[end].a
            guard from != to, answers(code[m - 1].op), answers(code[end - 1].op), code[m - 1].a == from, code[end - 1].a == from,
                  !live(from, from: [end + 1], code) else { continue }
            code[m - 1].a = to; code[end - 1].a = to
            drop(end)
        }
        var place = [Int](), kept: [FastUnit.Ins] = []
        for (n, i) in code.enumerated() {
            place.append(kept.count)
            if !(i.op == .jump && Int(i.a) == n + 1) { kept.append(i) }
        }
        place.append(kept.count)
        for n in kept.indices where kept[n].op == .jump || isTest(kept[n].op) { kept[n].a = Int32(place[Int(kept[n].a)]) }
        return kept
    }

    /// Whether an instruction leaves a number in `a`.
    private static func answers(_ op: FastUnit.Code) -> Bool {
        switch op {
        case .jump, .tick, .give, .stop, .setItem: false
        default: !isTest(op)
        }
    }
}

#if os(macOS)
// What the compiled code calls for the jobs that are not one instruction.
let remainderCall: @convention(c) (Double, Double) -> Double = { jsRemainder($0, $1) }
let powerCall: @convention(c) (Double, Double) -> Double = { jsPower($0, $1) }
let roundCall: @convention(c) (Double) -> Double = { jsRound($0) }
let int32Call: @convention(c) (Double) -> Int = { Int(jsInt32($0)) }
let maxCall: @convention(c) (Double, Double) -> Double = { jsMax($0, $1) }
let minCall: @convention(c) (Double, Double) -> Double = { jsMin($0, $1) }
let atan2Call: @convention(c) (Double, Double) -> Double = { atan2($0, $1) }
let hypotCall: @convention(c) (Double, Double) -> Double = { jsHypot([$0, $1]) }
let libm: [String: @convention(c) (Double) -> Double] = [
    "sin": { sin($0) }, "cos": { cos($0) }, "tan": { tan($0) }, "asin": { asin($0) }, "acos": { acos($0) }, "atan": { atan($0) },
    "exp": { exp($0) }, "log": { log($0) }, "log2": { log2($0) }, "log10": { log10($0) }, "cbrt": { cbrt($0) },
    "sinh": { sinh($0) }, "cosh": { cosh($0) }, "tanh": { tanh($0) }, "expm1": { expm1($0) }, "log1p": { log1p($0) }]
let mathsCall: @convention(c) (Double, Int) -> Double = { FastCompiler.slowMaths[$1].1($0) }
let pushCall: @convention(c) (UnsafeMutableRawPointer, Int, Double) -> Double = { lists, n, value in
    let l = lists.assumingMemoryBound(to: FastList.self) + n
    if l.pointee.count == l.pointee.room {
        guard l.pointee.room < 100_000 else { return -1 }
        let more = UnsafeMutablePointer<Double>.allocate(capacity: l.pointee.room * 2)
        more.update(from: l.pointee.items, count: l.pointee.count)
        l.pointee.items.deallocate()
        l.pointee.items = more
        l.pointee.room *= 2
    }
    l.pointee.items[l.pointee.count] = value
    l.pointee.count += 1
    return Double(l.pointee.count)
}

#endif

#if os(macOS) && arch(x86_64)
/// Just enough of an x86-64 assembler.
private struct IntelAssembler {
    /// When a jump is to be taken: on a processor flag, or on two numbers being equal (which a not-a-number never is).
    enum Test { case flag(UInt8), equal(Bool) }
    var bytes: [UInt8] = []
    private var labels: [Int: Int] = [:]
    private var fixups: [(at: Int, label: Int)] = []
    private var fresh = -1

    // Registers by number. xmm registers use the same numbers.
    static let rax = 0, rcx = 1, rdx = 2, rbx = 3, rsp = 4, rbp = 5, rsi = 6, rdi = 7, r12 = 12, r13 = 13, r14 = 14, r15 = 15
    // Condition codes.
    static let below: UInt8 = 0x82, notBelow: UInt8 = 0x83, equal: UInt8 = 0x84, notEqual: UInt8 = 0x85, notAbove: UInt8 = 0x86,
               above: UInt8 = 0x87, negative: UInt8 = 0x88, parity: UInt8 = 0x8A

    mutating func byte(_ b: UInt8...) { bytes += b }
    private mutating func int32(_ v: Int) { withUnsafeBytes(of: Int32(v).littleEndian) { bytes += $0 } }
    private func reg(_ mode: Int, _ a: Int, _ b: Int) -> UInt8 { UInt8(mode << 6 | (a & 7) << 3 | (b & 7)) }
    private func rex(_ a: Int, _ b: Int) -> UInt8 { UInt8(0x48 | (a >> 3) << 2 | b >> 3) }

    // Doubles. `slot` is one of the fast lane's registers. The busiest eleven of a function live in xmm4...xmm14,
    // the rest in memory at rbx; before anything else can look, they are all put back.
    var held: [Int32: Int] = [:]
    private mutating func sseCode(_ prefix: UInt8, _ op: UInt8, _ x: Int, _ y: Int) {
        byte(prefix)
        if x > 7 || y > 7 { byte(UInt8(0x40 | (x >> 3) << 2 | y >> 3)) }
        byte(0x0F, op, reg(3, x, y))
    }
    private mutating func sseMemory(_ prefix: UInt8, _ op: UInt8, _ x: Int, _ slot: Int32) {
        byte(prefix)
        if x > 7 { byte(0x44) }
        byte(0x0F, op, reg(2, x, Self.rbx)); int32(Int(slot) * 8)
    }
    mutating func load(_ x: Int, _ slot: Int32) { if let h = held[slot] { move(x, h) } else { sseMemory(0xF2, 0x10, x, slot) } }
    mutating func store(_ slot: Int32, _ x: Int) { if let h = held[slot] { move(h, x) } else { sseMemory(0xF2, 0x11, x, slot) } }
    mutating func sse(_ op: UInt8, _ x: Int, slot: Int32) { if let h = held[slot] { sse(op, x, h) } else { sseMemory(0xF2, op, x, slot) } }
    mutating func sse(_ op: UInt8, _ x: Int, _ y: Int) { sseCode(0xF2, op, x, y) }
    mutating func move(_ x: Int, _ y: Int) { if x != y { sseCode(0x66, 0x28, x, y) } }   // movsd would wait for the old x
    mutating func compare(_ x: Int, _ y: Int) { sseCode(0x66, 0x2E, x, y) }
    mutating func compare(_ x: Int, slot: Int32) { if let h = held[slot] { compare(x, h) } else { sseMemory(0x66, 0x2E, x, slot) } }
    /// Those of them still wanted after the instruction being written. The rest need not survive a call.
    private var needed: [(slot: Int32, h: Int)] = []
    mutating func putBack() { for (slot, h) in needed { sseMemory(0xF2, 0x11, h, slot) } }
    mutating func takeUp() { for (slot, h) in needed { sseMemory(0xF2, 0x10, h, slot) } }
    private mutating func rarely(_ write: @escaping (inout IntelAssembler) -> Void) {
        let now = needed
        later.append { a in a.needed = now; write(&a) }
    }
    mutating func and(_ x: Int, _ y: Int) { sseCode(0x66, 0x54, x, y) }
    mutating func or(_ x: Int, _ y: Int) { sseCode(0x66, 0x56, x, y) }
    mutating func xor(_ x: Int, _ y: Int) { sseCode(0x66, 0x57, x, y) }
    /// 9 rounds down, 10 up, 11 towards zero. Scratch registers only.
    mutating func round(_ x: Int, _ y: Int, _ mode: UInt8) { move(x, y); byte(0x66, 0x0F, 0x3A, 0x0B, reg(3, x, x), mode) }
    mutating func toInteger(_ r: Int, _ x: Int) { byte(0xF2, rex(r, x), 0x0F, 0x2C, reg(3, r, x)) }
    mutating func toDouble(_ x: Int, _ r: Int) { xor(x, x); byte(0xF2, rex(x, r), 0x0F, 0x2A, reg(3, x, r)) }
    mutating func fromBits(_ x: Int, _ r: Int) { byte(0x66, rex(x, r), 0x0F, 0x6E, reg(3, x, r)) }
    mutating func toBits(_ r: Int, _ x: Int) { byte(0x66, rex(x, r), 0x0F, 0x7E, reg(3, x, r)) }
    private var pool: [UInt64: Int] = [:]
    /// `op x, [a constant]`.
    mutating func sseConstant(_ prefix: UInt8, _ op: UInt8, _ x: Int, _ v: Double) {
        byte(prefix)
        if x > 7 { byte(0x44) }
        byte(0x0F, op, reg(0, x, 5)); point(at: v)
    }
    private mutating func point(at v: Double) {
        let l = pool[v.bitPattern] ?? label()
        pool[v.bitPattern] = l
        fixups.append((bytes.count, l)); int32(0)
    }
    mutating func constant(_ x: Int, _ v: Double) { if v.bitPattern == 0 { xor(x, x) } else { sseConstant(0xF2, 0x10, x, v) } }

    // Whole registers.
    mutating func set(_ r: Int, _ v: Int) { byte(rex(0, r), UInt8(0xB8 + (r & 7))); withUnsafeBytes(of: v.littleEndian) { bytes += $0 } }
    private mutating func two(_ op: UInt8, _ to: Int, _ from: Int) { byte(rex(from, to), op, reg(3, from, to)) }
    mutating func copy(_ to: Int, _ from: Int) { two(0x89, to, from) }
    mutating func add(_ to: Int, _ from: Int) { two(0x01, to, from) }
    mutating func exclusive(_ to: Int, _ from: Int) { two(0x31, to, from) }
    mutating func compareWhole(_ a: Int, _ b: Int) { two(0x39, a, b) }
    mutating func times(_ to: Int, _ from: Int) { byte(rex(to, from), 0x0F, 0xAF, reg(3, to, from)) }
    mutating func shiftDown(_ r: Int, _ n: UInt8) { byte(rex(0, r), 0xC1, reg(3, 5, r), n) }
    /// add is 0, sub 5, cmp 7.
    mutating func immediate(_ op: Int, _ r: Int, _ v: Int) { byte(rex(0, r), 0x81, reg(3, op, r)); int32(v) }
    /// `r` and `base` must not be rsp or r12.
    mutating func read(_ r: Int, _ base: Int, _ offset: Int) { byte(rex(r, base), 0x8B, reg(2, r, base)); int32(offset) }
    mutating func write(_ base: Int, _ offset: Int, _ r: Int) { byte(rex(r, base), 0x89, reg(2, r, base)); int32(offset) }
    mutating func address(_ r: Int, _ base: Int, _ offset: Int) { byte(rex(r, base), 0x8D, reg(2, r, base)); int32(offset) }
    mutating func push(_ r: Int) { if r > 7 { byte(0x41) }; byte(UInt8(0x50 + (r & 7))) }
    mutating func pop(_ r: Int) { if r > 7 { byte(0x41) }; byte(UInt8(0x58 + (r & 7))) }

    /// x becomes all ones if the comparison holds, else nought. 0 equal, 1 less, 2 less or equal; 4, 5, 6 are their opposites.
    mutating func ask(_ question: UInt8, _ x: Int, _ y: Int) { byte(0xF2, 0x0F, 0xC2, reg(3, x, y), question) }

    // Going elsewhere.
    mutating func label() -> Int { fresh -= 1; return fresh }
    mutating func mark(_ l: Int) { labels[l] = bytes.count }
    /// Intel chips of 2015 to 2019 drop code from their fast cache when a jump touches a 32-byte edge, so none may.
    private mutating func clearEdge(_ length: Int) {
        let left = 32 - bytes.count % 32
        guard left <= length else { return }
        let gaps: [[UInt8]] = [[], [0x90], [0x66, 0x90], [0x0F, 0x1F, 0], [0x0F, 0x1F, 0x40, 0], [0x0F, 0x1F, 0x44, 0, 0], [0x66, 0x0F, 0x1F, 0x44, 0, 0]]
        bytes += gaps[left]
    }
    /// Code for the rare case, written after the function so the usual case runs straight through.
    private var later: [(inout IntelAssembler) -> Void] = []
    mutating func jump(_ l: Int) { clearEdge(5); byte(0xE9); fixups.append((bytes.count, l)); int32(0) }
    mutating func jump(if c: UInt8, _ l: Int) { clearEdge(6); byte(0x0F, c); fixups.append((bytes.count, l)); int32(0) }
    mutating func jump(on test: Test, _ l: Int) {
        switch test {
        case .flag(let f): jump(if: f, l)
        case .equal(true): let skip = label(); jump(if: Self.parity, skip); jump(if: Self.equal, l); mark(skip)
        case .equal(false): jump(if: Self.parity, l); jump(if: Self.notEqual, l)
        }
    }
    mutating func call(_ l: Int) { clearEdge(5); byte(0xE8); fixups.append((bytes.count, l)); int32(0) }
    /// Out to Swift or C, with the stack lined up the way they expect.
    mutating func out(_ function: UInt) {
        putBack()
        copy(Self.rbp, Self.rsp)
        byte(0x48, 0x83, 0xE4, 0xF0)
        set(Self.rax, Int(bitPattern: function)); byte(0xFF, 0xD0)
        copy(Self.rsp, Self.rbp)
        takeUp()
    }

    mutating func build(_ functions: [(code: [FastUnit.Ins], registers: Int, params: Int, memo: Bool)], memos: [UnsafeMutablePointer<FastUnit.Memo>?]) {
        // Instruction i of function f has label f * 100_000 + i. Labels made here are negative.
        let limit = label(), bail = label(), leave = label()
        for r in [Self.rbp, Self.rbx, Self.r12, Self.r13, Self.r14, Self.r15] { push(r) }
        copy(Self.r14, Self.rdi)
        write(Self.r14, 8, Self.rsp)
        read(Self.r12, Self.r14, 0)
        read(Self.r15, Self.r14, 40)
        read(Self.rbx, Self.r14, 48)
        exclusive(Self.r13, Self.r13)
        read(Self.rsp, Self.r14, 32)
        call(Self.entry(0))
        toBits(Self.rax, 0); write(Self.r14, 24, Self.rax)
        exclusive(Self.rax, Self.rax)
        mark(leave)
        write(Self.r14, 0, Self.r12)
        read(Self.rsp, Self.r14, 8)
        for r in [Self.r15, Self.r14, Self.r13, Self.r12, Self.rbx, Self.rbp] { pop(r) }
        byte(0xC3)
        mark(limit); set(Self.rax, 1); jump(leave)
        mark(bail); set(Self.rax, 2); jump(leave)

        for (f, function) in functions.enumerated() {
            held = FastShape.busiest(function.code, room: 11, from: 4)
            let code = function.code, targets = FastShape.targets(code)
            let slots = held.sorted { $0.value < $1.value }.map { (slot: $0.key, h: $0.value) }, wanted = FastShape.wanted(code, slots.map(\.slot))
            func among(_ bits: UInt32) -> [(slot: Int32, h: Int)] { slots.enumerated().filter { bits >> UInt32($0.offset) & 1 == 1 }.map(\.element) }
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
            // After an `if` whose branches both return there is a jump to here that never runs; it still needs a target.
            mark(f * 100_000 + function.code.count)
            byte(0x0F, 0x0B)
            let rare = later
            later = []
            for write in rare { write(&self) }
        }
        while bytes.count % 8 != 0 { bytes.append(0xCC) }
        for (v, l) in pool { labels[l] = bytes.count; withUnsafeBytes(of: v.littleEndian) { bytes += $0 } }
        for fix in fixups {
            let gap = Int32(labels[fix.label]! - fix.at - 4)
            withUnsafeBytes(of: gap.littleEndian) { bytes.replaceSubrange(fix.at..<fix.at + 4, with: $0) }
        }
    }

    /// Far below anything `label()` hands out.
    static func entry(_ f: Int) -> Int { -1_000_000 - f }

    /// Sums in the form that puts the answer anywhere (AVX), so nothing has to be copied first.
    private mutating func binary(_ i: FastUnit.Ins, _ op: UInt8) {
        let d = held[i.a] ?? 0, from = held[i.b] ?? 0
        load(from, i.b)
        if let h = held[i.c] { sum(op, d, from, high: h > 7); byte(reg(3, d, h)) }
        else { sum(op, d, from, high: false); byte(reg(2, d, Self.rbx)); int32(Int(i.c) * 8) }
        store(i.a, d)
    }
    private mutating func binaryK(_ i: FastUnit.Ins, _ op: UInt8, _ k: Double? = nil) {
        let d = held[i.a] ?? 0, from = held[i.b] ?? 0
        load(from, i.b)
        sum(op, d, from, high: false); byte(reg(0, d, 5)); point(at: k ?? i.k)
        store(i.a, d)
    }
    private mutating func sum(_ op: UInt8, _ d: Int, _ from: Int, high: Bool) {
        let first: UInt8 = d < 8 ? 0x80 : 0, second = UInt8(~from & 15) << 3 | 3
        if high { byte(0xC4, first | 0x41, second, op) } else { byte(0xC5, first | second, op) }
    }
    private mutating func pair(_ i: FastUnit.Ins, _ function: UInt) { load(0, i.b); load(1, i.c); out(function); store(i.a, 0) }

    /// The whole-number remainder is worked out here; everything else goes to the shared routine.
    private mutating func remainder(_ i: FastUnit.Ins, constantDivisor: Bool) {
        let slow = label(), done = label()
        load(0, i.b)
        if constantDivisor { constant(1, i.k) } else { load(1, i.c) }
        let k = i.k
        if !constantDivisor || (k >= 1 && k <= 2_147_483_647 && k == k.rounded(.towardZero)) {
            xor(2, 2); compare(0, 2); jump(if: Self.notAbove, slow)
            constant(3, 4_503_599_627_370_496); compare(3, 0); jump(if: Self.notAbove, slow)
            if !constantDivisor {
                constant(3, 1); compare(1, 3); jump(if: Self.below, slow)
                constant(3, 2_147_483_647); compare(3, 1); jump(if: Self.below, slow)
                round(2, 1, 11); compare(2, 1); jump(if: Self.notEqual, slow)
            }
            round(2, 0, 11); compare(2, 0); jump(if: Self.notEqual, slow)
            move(2, 0)
            if constantDivisor { sseConstant(0xF2, 0x59, 2, 1 / k) } else { sse(0x5E, 2, 1) }
            round(2, 2, 11); sse(0x59, 2, 1); sse(0x5C, 0, 2)
            let under = label()
            xor(2, 2); compare(0, 2); jump(if: Self.below, under)
            let over = label()
            if constantDivisor { compare(0, 1); jump(if: Self.notBelow, over) }
            rarely { a in
                a.mark(under); a.sse(0x58, 0, 1); a.jump(done)
                a.mark(over); a.sse(0x5C, 0, 1); a.jump(done)     // the quotient came out one too low
            }
        } else { jump(slow) }
        mark(done); store(i.a, 0)
        rarely { a in a.mark(slow); a.out(unsafeBitCast(remainderCall, to: UInt.self)); a.jump(done) }
    }

    /// Leaves `slot` as a JavaScript 32-bit integer in rax.
    private mutating func integer(_ slot: Int32) {
        let fine = label(), big = label()
        load(0, slot); toInteger(Self.rax, 0)
        set(Self.rdx, Int.min); compareWhole(Self.rax, Self.rdx); jump(if: Self.equal, big)
        mark(fine)
        rarely { a in a.mark(big); a.out(unsafeBitCast(int32Call, to: UInt.self)); a.jump(fine) }
    }
    private mutating func bits(_ i: FastUnit.Ins, _ finish: [UInt8], unsigned: Bool = false) {
        // Working out the first may go through Swift, and the second is still to be read.
        let after = needed
        if let h = held[i.b], !needed.contains(where: { $0.slot == i.b }) { needed.append((i.b, h)) }
        integer(i.c); push(Self.rax)
        needed = after
        integer(i.b); pop(Self.rcx)
        bytes += finish                       // works on eax and cl
        if unsigned { byte(0x89, 0xC0) }      // clears the top half, so it reads as a positive number
        else { byte(0x48, 0x63, 0xC0) }       // carries the sign up
        toDouble(0, Self.rax); store(i.a, 0)
    }

    /// rax points at the lists, rcx at the place in list `b` named by register `c`.
    private mutating func place(_ i: FastUnit.Ins, bail: Int) {
        let l = Int(i.b) * MemoryLayout<FastList>.stride
        load(0, i.c); toInteger(Self.rcx, 0); toDouble(1, Self.rcx)
        compare(0, 1); jump(if: Self.notEqual, bail); jump(if: Self.parity, bail)
        read(Self.rax, Self.r14, 16)
        byte(0x48, 0x3B, reg(2, Self.rcx, Self.rax)); int32(l + MemoryLayout<FastList>.offset(of: \.count)!)
        jump(if: Self.notBelow, bail)         // as unsigned, so below zero is out too
        read(Self.rdx, Self.rax, l + MemoryLayout<FastList>.offset(of: \.items)!)
    }

    /// Sets the flags for a conditional jump and says which of them means "jump".
    private mutating func test(_ i: FastUnit.Ins) -> Test {
        // ucomisd says "above" only for ordered numbers, so asking the question the other way round handles NaN.
        func lessThan(_ small: Int32, _ big: Int32, _ f: UInt8) -> Test { load(0, big); compare(0, slot: small); return .flag(f) }
        func withK() {
            if let h = held[i.b] { sseConstant(0x66, 0x2E, h, i.k) } else { load(0, i.b); sseConstant(0x66, 0x2E, 0, i.k) }
        }
        func kFirst(_ f: UInt8) -> Test { constant(1, i.k); compare(1, slot: i.b); return .flag(f) }
        switch i.op {
        case .ifTrue: load(0, i.b); xor(1, 1); compare(0, 1); return .flag(Self.notEqual)
        case .unlessTrue: load(0, i.b); xor(1, 1); compare(0, 1); return .flag(Self.equal)
        case .ifLess: return lessThan(i.b, i.c, Self.above)
        case .unlessLess: return lessThan(i.b, i.c, Self.notAbove)
        case .ifLessEqual: return lessThan(i.b, i.c, Self.notBelow)
        case .unlessLessEqual: return lessThan(i.b, i.c, Self.below)
        case .ifEqual: load(0, i.b); compare(0, slot: i.c); return .equal(true)
        case .unlessEqual: load(0, i.b); compare(0, slot: i.c); return .equal(false)
        case .ifLessK: return kFirst(Self.above)
        case .unlessLessK: return kFirst(Self.notAbove)
        case .ifLessEqualK: return kFirst(Self.notBelow)
        case .unlessLessEqualK: return kFirst(Self.below)
        case .ifMoreK: withK(); return .flag(Self.above)
        case .unlessMoreK: withK(); return .flag(Self.notAbove)
        case .ifMoreEqualK: withK(); return .flag(Self.notBelow)
        case .unlessMoreEqualK: withK(); return .flag(Self.below)
        case .ifEqualK: withK(); return .equal(true)
        default: withK(); return .equal(false)
        }
    }

    /// `n % d === 0`: whether it goes in exactly needs no remainder. Leaves the zero flag set when it does.
    private mutating func divides(_ i: FastUnit.Ins) {
        let slow = label(), ready = label(), odd = label()
        load(0, i.b)
        if i.op == .remK && FastShape.isPowerOfTwo(i.k) {
            toInteger(Self.rax, 0); toDouble(1, Self.rax); compare(0, 1); jump(if: Self.notEqual, slow); jump(if: Self.parity, slow)
            immediate(4, Self.rax, Int(i.k) - 1)
        } else {
            if i.op == .remK { constant(1, i.k) } else { load(1, i.c) }
            if i.op == .rem || (i.k >= 1 && i.k <= 4_503_599_627_370_496 && i.k == i.k.rounded(.towardZero)) {
                // Two whole numbers below 2^52: the divisor goes in exactly when the quotient comes out whole.
                constant(3, 4_503_599_627_370_496); compare(3, 0); jump(if: Self.notAbove, slow)
                xor(2, 2); compare(0, 2); jump(if: Self.below, slow)
                round(2, 0, 11); compare(2, 0); jump(if: Self.notEqual, slow)
                if i.op == .rem {
                    constant(2, 1); compare(1, 2); jump(if: Self.below, slow)
                    compare(3, 1); jump(if: Self.below, slow)
                    round(2, 1, 11); compare(2, 1); jump(if: Self.notEqual, slow)
                }
                move(2, 0); sse(0x5E, 2, 1); round(3, 2, 11); compare(3, 2)
            } else { jump(slow) }
        }
        mark(ready)
        rarely { a in
            a.mark(slow)
            if i.op == .remK { a.constant(1, i.k) }
            a.out(unsafeBitCast(remainderCall, to: UInt.self))
            a.xor(1, 1); a.compare(0, 1); a.jump(if: Self.parity, odd); a.jump(ready)
            a.mark(odd); a.exclusive(Self.rax, Self.rax); a.immediate(0, Self.rax, 1)      // not a number: clears the flag
            a.jump(ready)
        }
    }

    /// As `test`, but the answer is the top bit of xmm0, for picking without a jump.
    private mutating func ask(_ i: FastUnit.Ins) {
        func pair(_ question: UInt8) { load(0, i.b); load(1, i.c); ask(question, 0, 1) }
        func withK(_ question: UInt8) { load(0, i.b); constant(1, i.k); ask(question, 0, 1) }
        func kFirst(_ question: UInt8) { constant(0, i.k); load(1, i.b); ask(question, 0, 1) }
        // Not-a-number counts as false, so the question is whether the size is above nought.
        func truth(_ question: UInt8) {
            constant(1, Double(bitPattern: 0x7FFF_FFFF_FFFF_FFFF)); load(0, i.b); and(1, 0); xor(0, 0); ask(question, 0, 1)
        }
        switch i.op {
        case .ifTrue: truth(1)
        case .unlessTrue: truth(5)
        case .ifLess: pair(1)
        case .unlessLess: pair(5)
        case .ifLessEqual: pair(2)
        case .unlessLessEqual: pair(6)
        case .ifEqual: pair(0)
        case .unlessEqual: pair(4)
        case .ifLessK: withK(1)
        case .unlessLessK: withK(5)
        case .ifLessEqualK: withK(2)
        case .unlessLessEqualK: withK(6)
        case .ifMoreK: kFirst(1)
        case .unlessMoreK: kFirst(5)
        case .ifMoreEqualK: kFirst(2)
        case .unlessMoreEqualK: kFirst(6)
        case .ifEqualK: withK(0)
        default: withK(4)
        }
    }

    /// As `divides`, but in the top bit of xmm0: set when the divisor does not go in, or when it does if that is what is wanted.
    private mutating func leftOver(_ i: FastUnit.Ins, wanted: Bool) {
        if i.op == .remK && i.k == 2 && !wanted {
            // Odd or even is the lowest bit; moved to the top it is the answer.
            let slow = label(), ready = label()
            load(0, i.b); toInteger(Self.rax, 0); toDouble(1, Self.rax); compare(0, 1); jump(if: Self.notEqual, slow); jump(if: Self.parity, slow)
            fromBits(0, Self.rax)
            byte(0x66, 0x0F, 0x73, 0xF0, 63)                 // psllq
            mark(ready)
            rarely { a in
                a.mark(slow); a.constant(1, 2); a.out(unsafeBitCast(remainderCall, to: UInt.self)); a.xor(1, 1); a.ask(4, 0, 1); a.jump(ready)
            }
            return
        }
        divides(i)
        set(Self.rax, 0); byte(0x0F, wanted ? 0x94 : 0x95, 0xC0)      // sete or setne; a plain move keeps the flags
        fromBits(0, Self.rax); byte(0x66, 0x0F, 0x73, 0xF0, 63)
    }

    /// Two things the processor does far better when told at once. Returns how many instructions were dealt with.
    private mutating func together(at n: Int, in f: Int, _ code: [FastUnit.Ins], _ targets: [Int: Int],
                                   _ functions: [(code: [FastUnit.Ins], registers: Int, params: Int, memo: Bool)],
                                   _ memos: [UnsafeMutablePointer<FastUnit.Memo>?], limit: Int, bail: Int) -> Int? {
        let i = code[n]
        // A remainder that is only compared with nought.
        var divisibility = false
        if i.op == .rem || i.op == .remK, n + 1 < code.count, targets[n + 1] == nil {
            let j = code[n + 1]
            divisibility = (j.op == .ifEqualK || j.op == .unlessEqualK) && j.b == i.a && j.k == 0 && !FastShape.live(i.a, from: [n + 2, Int(j.a)], code)
        }
        let h = divisibility ? n + 1 : n
        guard FastShape.isTest(code[h].op) else { return nil }
        let head = code[h]
        func decide() -> Test {
            if divisibility { divides(i); return .flag(head.op == .ifEqualK ? Self.equal : Self.notEqual) }
            return test(head)
        }
        guard let sides = FastShape.sides(of: h, code, targets) else {
            guard divisibility else { return nil }
            let t = decide()
            jump(on: t, f * 100_000 + Int(head.a))
            return 2
        }
        // Both sides are worked out, their answers kept apart, and one is picked.
        if divisibility { leftOver(i, wanted: head.op == .ifEqualK) } else { ask(head) }
        let free = (Array(sides.first) + Array(sides.other)).allSatisfy {
            code[$0].op != .negate && code[$0].op != .abs && ($0 == sides.first.upperBound - 1 || $0 == sides.other.upperBound - 1 || held[code[$0].a] != nil)
                && ([.load].contains(code[$0].op) || held[code[$0].b] != nil)
        }
        if !free { move(15, 0) }
        let result = code[sides.other.upperBound - 1].a
        for (range, slot, x) in [(sides.first, Int32(-2), 2), (sides.other, Int32(-3), 3)] {
            held[slot] = x
            for k in range {
                var step = code[k]
                if k == range.upperBound - 1 { step.a = slot }
                write(step, in: f, functions, memos, limit: limit, bail: bail)
            }
        }
        held[-2] = nil; held[-3] = nil
        if !free { move(0, 15) }
        byte(0x66, 0x0F, 0x38, 0x15, 0xD3)      // blendvpd: xmm3 over xmm2 where xmm0 has its top bit
        store(result, 2)
        return sides.other.upperBound - n
    }

    private mutating func write(_ i: FastUnit.Ins, in f: Int, _ functions: [(code: [FastUnit.Ins], registers: Int, params: Int, memo: Bool)],
                                _ memos: [UnsafeMutablePointer<FastUnit.Memo>?], limit: Int, bail: Int) {
        let target = f * 100_000 + Int(i.a)
        switch i.op {
        case .move: if let d = held[i.a] { load(d, i.b) } else if let h = held[i.b] { store(i.a, h) } else { load(0, i.b); store(i.a, 0) }
        case .load: let d = held[i.a] ?? 0; constant(d, i.k); store(i.a, d)
        case .add: binary(i, 0x58)
        case .sub: binary(i, 0x5C)
        case .mul: binary(i, 0x59)
        case .div: binary(i, 0x5E)
        case .addK: binaryK(i, 0x58)
        case .subK: binaryK(i, 0x5C)
        case .mulK: binaryK(i, 0x59)
        case .divK:
            if FastShape.isPowerOfTwo(i.k) { binaryK(i, 0x59, 1 / i.k) } else { binaryK(i, 0x5E) }
        case .rem: remainder(i, constantDivisor: false)
        case .remK:
            if FastShape.isPowerOfTwo(i.k) {
                let other = label(), done = label()
                load(0, i.b)
                // A whole number above zero, the usual case, needs only its low bits.
                toInteger(Self.rax, 0); toDouble(1, Self.rax); compare(0, 1); jump(if: Self.notEqual, other); jump(if: Self.parity, other)
                byte(0x48, 0x85, 0xC0); jump(if: 0x8E, other)
                immediate(4, Self.rax, Int(i.k) - 1); toDouble(0, Self.rax)
                mark(done); store(i.a, 0)
                // Anything else: exact for every number, and the answer keeps the sign it was asked about.
                rarely { a in
                    a.mark(other); a.move(3, 0)
                    a.move(2, 0); a.sseConstant(0xF2, 0x59, 2, 1 / i.k); a.round(2, 2, 11); a.sseConstant(0xF2, 0x59, 2, i.k); a.sse(0x5C, 0, 2)
                    a.constant(1, -0.0); a.and(3, 1); a.or(0, 3); a.jump(done)
                }
            } else { remainder(i, constantDivisor: true) }
        case .pow: pair(i, unsafeBitCast(powerCall, to: UInt.self))
        case .max: pair(i, unsafeBitCast(maxCall, to: UInt.self))
        case .min: pair(i, unsafeBitCast(minCall, to: UInt.self))
        case .atan2: pair(i, unsafeBitCast(atan2Call, to: UInt.self))
        case .hypot: pair(i, unsafeBitCast(hypotCall, to: UInt.self))
        case .maths:
            load(0, i.b)
            if let direct = libm[FastCompiler.slowMaths[Int(i.c)].0] { out(unsafeBitCast(direct, to: UInt.self)) }
            else { set(Self.rdi, Int(i.c)); out(unsafeBitCast(mathsCall, to: UInt.self)) }
            store(i.a, 0)
        case .round: load(0, i.b); out(unsafeBitCast(roundCall, to: UInt.self)); store(i.a, 0)
        case .negate: constant(1, -0.0); load(0, i.b); xor(0, 1); store(i.a, 0)
        case .abs: constant(1, Double(bitPattern: 0x7FFF_FFFF_FFFF_FFFF)); load(0, i.b); and(0, 1); store(i.a, 0)
        case .sqrt: load(0, i.b); sse(0x51, 0, 0); store(i.a, 0)
        case .floor: load(0, i.b); round(0, 0, 9); store(i.a, 0)
        case .ceil: load(0, i.b); round(0, 0, 10); store(i.a, 0)
        case .trunc: load(0, i.b); round(0, 0, 11); store(i.a, 0)
        case .not:
            load(0, i.b); xor(1, 1); exclusive(Self.rax, Self.rax); compare(0, 1); byte(0x0F, 0x94, 0xC0)
            toDouble(0, Self.rax); store(i.a, 0)
        case .bitNot: integer(i.b); byte(0xF7, 0xD0, 0x48, 0x63, 0xC0); toDouble(0, Self.rax); store(i.a, 0)
        case .bitAnd: bits(i, [0x21, 0xC8])
        case .bitOr: bits(i, [0x09, 0xC8])
        case .bitXor: bits(i, [0x31, 0xC8])
        case .left: bits(i, [0xD3, 0xE0])
        case .right: bits(i, [0xD3, 0xF8])
        case .rightZero: bits(i, [0xD3, 0xE8], unsigned: true)

        case .jump: jump(target)
        case .ifTrue, .unlessTrue, .ifLess, .unlessLess, .ifLessEqual, .unlessLessEqual, .ifEqual, .unlessEqual, .ifLessK, .unlessLessK,
             .ifMoreK, .unlessMoreK, .ifLessEqualK, .unlessLessEqualK, .ifMoreEqualK, .unlessMoreEqualK, .ifEqualK, .unlessEqualK:
            jump(on: test(i), target)

        case .tick: immediate(5, Self.r12, 1); jump(if: Self.negative, limit)
        case .call:
            let next = Int(i.b), called = functions[next], up = Int(i.c) * 8
            immediate(5, Self.r12, 1); jump(if: Self.negative, limit)
            immediate(7, Self.r13, FastStack.depth); jump(if: Self.equal, limit)
            address(Self.rax, Self.rbx, up + called.registers * 8); compareWhole(Self.rax, Self.r15); jump(if: Self.above, limit)
            putBack()          // the one called uses the same xmm registers, and reads its arguments from memory
            for (slot, h) in held where slot >= i.c && Int(slot - i.c) < called.params && !needed.contains(where: { $0.slot == slot }) { sseMemory(0xF2, 0x11, h, slot) }
            func enter() {
                push(Self.rbx); immediate(0, Self.rbx, up); immediate(0, Self.r13, 1)
                call(Self.entry(next))
                immediate(5, Self.r13, 1); pop(Self.rbx)
            }
            let done = label()
            if let memo = memos[next] {
                let plain = label(), miss = label()
                load(0, i.c); compare(0, 0); jump(if: Self.parity, plain)
                toBits(Self.rax, 0); immediate(0, Self.rax, 1)     // the tag: never 0, which marks an empty place
                if called.params > 1 { read(Self.rdx, Self.rbx, up + 8) } else { exclusive(Self.rdx, Self.rdx) }
                copy(Self.rcx, Self.rax); shiftDown(Self.rcx, 32); exclusive(Self.rcx, Self.rax)
                copy(Self.rsi, Self.rdx); shiftDown(Self.rsi, 29); exclusive(Self.rsi, Self.rdx)
                set(Self.rdi, Int(bitPattern: 0xC2B2_AE3D_27D4_EB4F)); times(Self.rsi, Self.rdi); exclusive(Self.rcx, Self.rsi)
                set(Self.rdi, Int(bitPattern: 0x9E37_79B9_7F4A_7C15)); times(Self.rcx, Self.rdi)
                shiftDown(Self.rcx, UInt8(64 - FastUnit.memoBits))
                set(Self.rdi, MemoryLayout<FastUnit.Memo>.stride); times(Self.rcx, Self.rdi)
                set(Self.rdi, Int(bitPattern: memo)); add(Self.rdi, Self.rcx)
                read(Self.rsi, Self.rdi, 0); compareWhole(Self.rsi, Self.rax); jump(if: Self.notEqual, miss)
                read(Self.rsi, Self.rdi, 8); compareWhole(Self.rsi, Self.rdx); jump(if: Self.notEqual, miss)
                read(Self.rsi, Self.rdi, 16); fromBits(0, Self.rsi); store(i.a, 0); jump(done)
                mark(miss)
                push(Self.rdi); push(Self.rax); push(Self.rdx)
                enter()
                pop(Self.rdx); pop(Self.rax); pop(Self.rdi)
                write(Self.rdi, 0, Self.rax); write(Self.rdi, 8, Self.rdx)
                toBits(Self.rsi, 0); write(Self.rdi, 16, Self.rsi)
                takeUp(); store(i.a, 0); jump(done)
                mark(plain)
            }
            enter(); takeUp(); store(i.a, 0)
            mark(done)
        case .give: load(0, i.b); byte(0xC3)
        case .stop: needed = held.filter { $0.key <= FastCompiler.outerRoom }.map { ($0.key, $0.value) }; putBack(); xor(0, 0); byte(0xC3)

        case .item: place(i, bail: bail); byte(0xF2, 0x0F, 0x10, 0x04, 0xCA); store(i.a, 0)
        case .setItem: place(i, bail: bail); load(0, i.a); byte(0xF2, 0x0F, 0x11, 0x04, 0xCA)
        case .count:
            read(Self.rax, Self.r14, 16)
            read(Self.rax, Self.rax, Int(i.b) * MemoryLayout<FastList>.stride + MemoryLayout<FastList>.offset(of: \.count)!)
            toDouble(0, Self.rax); store(i.a, 0)
        case .push:
            load(0, i.c); read(Self.rdi, Self.r14, 16); set(Self.rsi, Int(i.b))
            out(unsafeBitCast(pushCall, to: UInt.self))
            xor(1, 1); compare(0, 1); jump(if: Self.below, limit)
            store(i.a, 0)
        }
    }
}
#endif
