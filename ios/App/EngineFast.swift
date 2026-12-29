import Foundation

/// The engine's fast lane. A function or a loop that only does maths is turned into a short list of register instructions
/// on plain doubles, with no boxes, no names and no memory to manage while it runs. Anything it does not understand is
/// refused, and the ordinary interpreter runs that part instead, so the answers are the same either way.
///
/// Code in here cannot change anything outside itself, which allows one more trick: a function that calls itself twice or
/// more remembers its results, so fib(80) takes 80 steps and not the billions the text asks for.
final class FastUnit {
    enum Kind { case number, bool }

    enum Code: UInt8 {
        case move, load, add, sub, mul, div, rem, pow, addK, subK, mulK, divK, remK
        case negate, not, bitNot, bitAnd, bitOr, bitXor, left, right, rightZero
        case sqrt, abs, floor, ceil, trunc, round, max, min, atan2, hypot, maths
        case jump, ifTrue, unlessTrue, ifLess, unlessLess, ifLessEqual, unlessLessEqual, ifEqual, unlessEqual
        case ifLessK, unlessLessK, ifMoreK, unlessMoreK, ifLessEqualK, unlessLessEqualK, ifMoreEqualK, unlessMoreEqualK, ifEqualK, unlessEqualK
        case tick, call, give, stop, item, setItem, count, push
    }

    struct Ins { var op: Code, a: Int32 = 0, b: Int32 = 0, c: Int32 = 0, k = 0.0 }
    struct Memo { var tag: UInt64, second: UInt64, value: Double }
    struct Function { var code: UnsafeMutablePointer<Ins>, registers: Int, params: Int, memo: UnsafeMutablePointer<Memo>? }
    struct Frame { var back: UnsafeMutablePointer<Ins>, base: UnsafeMutablePointer<Double>, into: Int32, slot: UnsafeMutablePointer<Memo>?, tag: UInt64, second: UInt64, function: Int }

    static let memoBits: UInt64 = 15
    let table: UnsafeMutablePointer<Function>
    private(set) var native: FastNative?
    private let count: Int
    let kind: Kind
    /// What the code took as fixed: outer numbers and functions. If one has changed since, the unit is made again.
    let captures: [(home: Scope, name: Symbol, value: Value)]
    private let members: [(object: Obj, name: String, value: Value)]

    init(_ functions: [(code: [Ins], registers: Int, params: Int, memo: Bool)], kind: Kind, captures: [(home: Scope, name: Symbol, value: Value)], members: [(object: Obj, name: String, value: Value)], compiles: Bool = true) {
        let functions = compiles && !FastNative.off ? functions.map { (code: FastShape.tidy($0.code), registers: $0.registers, params: $0.params, memo: $0.memo) } : functions
        self.members = members
        count = functions.count
        self.kind = kind
        self.captures = captures
        table = .allocate(capacity: count)
        for (n, f) in functions.enumerated() {
            let code = UnsafeMutablePointer<Ins>.allocate(capacity: f.code.count)
            code.initialize(from: f.code, count: f.code.count)
            var memo: UnsafeMutablePointer<Memo>?
            if f.memo, let raw = calloc(1 << Int(Self.memoBits), MemoryLayout<Memo>.stride) {
                memo = raw.bindMemory(to: Memo.self, capacity: 1 << Int(Self.memoBits))
            }
            (table + n).initialize(to: Function(code: code, registers: f.registers, params: f.params, memo: memo))
        }
        if compiles { native = FastNative(functions, memos: (0..<count).map { table[$0].memo }) }
    }

    deinit {
        for n in 0..<count { table[n].code.deallocate(); free(table[n].memo) }
        table.deallocate()
    }

    var stillTrue: Bool {
        captures.allSatisfy { Self.same($0.home.vars[$0.name]?.value, $0.value) } && members.allSatisfy { Self.same($0.object[$0.name], $0.value) }
    }
    private static func same(_ now: Value?, _ then: Value) -> Bool {
        switch (now, then) {
        case (.number(let a)?, .number(let b)): a.bitPattern == b.bitPattern
        case (.bool(let a)?, .bool(let b)): a == b
        case (.object(let a)?, .object(let b)): a === b
        default: false
        }
    }
}

/// A list of numbers copied out for the length of one loop.
struct FastList {
    let object: Obj
    let kind: FastUnit.Kind
    var written = false
    var items: UnsafeMutablePointer<Double>
    var count: Int
    var room: Int
}

/// The registers and the call stack, shared by every fast run of one script.
final class FastStack {
    enum Failure: Error { case limit, bail }

    static let registers = 1 << 20, depth = 60_000
    private let r0 = UnsafeMutablePointer<Double>.allocate(capacity: FastStack.registers)
    private let frames = UnsafeMutablePointer<FastUnit.Frame>.allocate(capacity: FastStack.depth)
    deinit { r0.deallocate(); frames.deallocate(); compiledStack?.deallocate() }
    /// The compiled code calls with the processor's own stack; engines run on small threads, so it gets one of its own.
    private static let stackBytes = 4 << 20
    private var compiledStack: UnsafeMutableRawPointer?
    private var context = [Int](repeating: 0, count: 7)

    private func runNative(_ native: FastNative, fuel: inout Int, lists: UnsafeMutablePointer<FastList>?) throws -> Double {
        let stack = compiledStack ?? UnsafeMutableRawPointer.allocate(byteCount: Self.stackBytes, alignment: 16)
        compiledStack = stack
        context[0] = fuel
        context[2] = lists.map { Int(bitPattern: $0) } ?? 0
        context[4] = Int(bitPattern: stack + Self.stackBytes)
        context[5] = Int(bitPattern: r0 + Self.registers)
        context[6] = Int(bitPattern: r0)
        let status = context.withUnsafeMutableBufferPointer { native.run(context: $0.baseAddress!) }
        fuel = context[0]
        if status == 1 { throw Failure.limit }
        if status == 2 { throw Failure.bail }
        return Double(bitPattern: UInt64(bitPattern: Int64(context[3])))
    }

    /// The first registers of the outermost call: arguments go in here, and a loop's outer names come back out.
    var base: UnsafeMutablePointer<Double> { r0 }

    func run(_ unit: FastUnit, fuel: inout Int, lists: UnsafeMutablePointer<FastList>?) throws -> Double {
        if let native = unit.native { return try runNative(native, fuel: &fuel, lists: lists) }
        let table = unit.table
        var code = table[0].code, at = code, r = r0, depth = 0, left = fuel, here = 0
        let end = r0 + FastStack.registers
        defer { fuel = left }
        while true {
            let i = at
            at += 1
            switch i.pointee.op {
            case .move: r[Int(i.pointee.a)] = r[Int(i.pointee.b)]
            case .load: r[Int(i.pointee.a)] = i.pointee.k
            case .add: r[Int(i.pointee.a)] = r[Int(i.pointee.b)] + r[Int(i.pointee.c)]
            case .sub: r[Int(i.pointee.a)] = r[Int(i.pointee.b)] - r[Int(i.pointee.c)]
            case .mul: r[Int(i.pointee.a)] = r[Int(i.pointee.b)] * r[Int(i.pointee.c)]
            case .div: r[Int(i.pointee.a)] = r[Int(i.pointee.b)] / r[Int(i.pointee.c)]
            case .rem: r[Int(i.pointee.a)] = jsRemainder(r[Int(i.pointee.b)], r[Int(i.pointee.c)])
            case .pow: r[Int(i.pointee.a)] = jsPower(r[Int(i.pointee.b)], r[Int(i.pointee.c)])
            case .addK: r[Int(i.pointee.a)] = r[Int(i.pointee.b)] + i.pointee.k
            case .subK: r[Int(i.pointee.a)] = r[Int(i.pointee.b)] - i.pointee.k
            case .mulK: r[Int(i.pointee.a)] = r[Int(i.pointee.b)] * i.pointee.k
            case .divK: r[Int(i.pointee.a)] = r[Int(i.pointee.b)] / i.pointee.k
            case .remK: r[Int(i.pointee.a)] = jsRemainder(r[Int(i.pointee.b)], i.pointee.k)
            case .negate: r[Int(i.pointee.a)] = -r[Int(i.pointee.b)]
            case .not: let v = r[Int(i.pointee.b)]; r[Int(i.pointee.a)] = v == 0 || v != v ? 1 : 0
            case .bitNot: r[Int(i.pointee.a)] = Double(~jsInt32(r[Int(i.pointee.b)]))
            case .bitAnd: r[Int(i.pointee.a)] = Double(jsInt32(r[Int(i.pointee.b)]) & jsInt32(r[Int(i.pointee.c)]))
            case .bitOr: r[Int(i.pointee.a)] = Double(jsInt32(r[Int(i.pointee.b)]) | jsInt32(r[Int(i.pointee.c)]))
            case .bitXor: r[Int(i.pointee.a)] = Double(jsInt32(r[Int(i.pointee.b)]) ^ jsInt32(r[Int(i.pointee.c)]))
            case .left: r[Int(i.pointee.a)] = Double(jsInt32(r[Int(i.pointee.b)]) &<< jsInt32(r[Int(i.pointee.c)]))
            case .right: r[Int(i.pointee.a)] = Double(jsInt32(r[Int(i.pointee.b)]) &>> jsInt32(r[Int(i.pointee.c)]))
            case .rightZero:
                r[Int(i.pointee.a)] = Double(UInt32(bitPattern: jsInt32(r[Int(i.pointee.b)])) &>> UInt32(bitPattern: jsInt32(r[Int(i.pointee.c)])))
            case .sqrt: r[Int(i.pointee.a)] = r[Int(i.pointee.b)].squareRoot()
            case .abs: r[Int(i.pointee.a)] = Swift.abs(r[Int(i.pointee.b)])
            case .floor: r[Int(i.pointee.a)] = r[Int(i.pointee.b)].rounded(.down)
            case .ceil: r[Int(i.pointee.a)] = r[Int(i.pointee.b)].rounded(.up)
            case .trunc: r[Int(i.pointee.a)] = r[Int(i.pointee.b)].rounded(.towardZero)
            case .round: r[Int(i.pointee.a)] = jsRound(r[Int(i.pointee.b)])
            case .max:
                let x = r[Int(i.pointee.b)], y = r[Int(i.pointee.c)]
                r[Int(i.pointee.a)] = jsMax(x, y)
            case .min:
                let x = r[Int(i.pointee.b)], y = r[Int(i.pointee.c)]
                r[Int(i.pointee.a)] = jsMin(x, y)
            case .atan2: r[Int(i.pointee.a)] = Foundation.atan2(r[Int(i.pointee.b)], r[Int(i.pointee.c)])
            case .hypot: r[Int(i.pointee.a)] = jsHypot([r[Int(i.pointee.b)], r[Int(i.pointee.c)]])
            case .maths: r[Int(i.pointee.a)] = FastCompiler.slowMaths[Int(i.pointee.c)].1(r[Int(i.pointee.b)])

            case .jump: at = code + Int(i.pointee.a)
            case .ifTrue: let v = r[Int(i.pointee.b)]; if v == v, v != 0 { at = code + Int(i.pointee.a) }
            case .unlessTrue: let v = r[Int(i.pointee.b)]; if v != v || v == 0 { at = code + Int(i.pointee.a) }
            case .ifLess: if r[Int(i.pointee.b)] < r[Int(i.pointee.c)] { at = code + Int(i.pointee.a) }
            case .unlessLess: if !(r[Int(i.pointee.b)] < r[Int(i.pointee.c)]) { at = code + Int(i.pointee.a) }
            case .ifLessEqual: if r[Int(i.pointee.b)] <= r[Int(i.pointee.c)] { at = code + Int(i.pointee.a) }
            case .unlessLessEqual: if !(r[Int(i.pointee.b)] <= r[Int(i.pointee.c)]) { at = code + Int(i.pointee.a) }
            case .ifEqual: if r[Int(i.pointee.b)] == r[Int(i.pointee.c)] { at = code + Int(i.pointee.a) }
            case .unlessEqual: if r[Int(i.pointee.b)] != r[Int(i.pointee.c)] { at = code + Int(i.pointee.a) }
            case .ifLessK: if r[Int(i.pointee.b)] < i.pointee.k { at = code + Int(i.pointee.a) }
            case .unlessLessK: if !(r[Int(i.pointee.b)] < i.pointee.k) { at = code + Int(i.pointee.a) }
            case .ifMoreK: if r[Int(i.pointee.b)] > i.pointee.k { at = code + Int(i.pointee.a) }
            case .unlessMoreK: if !(r[Int(i.pointee.b)] > i.pointee.k) { at = code + Int(i.pointee.a) }
            case .ifLessEqualK: if r[Int(i.pointee.b)] <= i.pointee.k { at = code + Int(i.pointee.a) }
            case .unlessLessEqualK: if !(r[Int(i.pointee.b)] <= i.pointee.k) { at = code + Int(i.pointee.a) }
            case .ifMoreEqualK: if r[Int(i.pointee.b)] >= i.pointee.k { at = code + Int(i.pointee.a) }
            case .unlessMoreEqualK: if !(r[Int(i.pointee.b)] >= i.pointee.k) { at = code + Int(i.pointee.a) }
            case .ifEqualK: if r[Int(i.pointee.b)] == i.pointee.k { at = code + Int(i.pointee.a) }
            case .unlessEqualK: if r[Int(i.pointee.b)] != i.pointee.k { at = code + Int(i.pointee.a) }

            case .tick:
                left &-= 1
                if left < 0 { throw Failure.limit }
            case .call:
                left &-= 1
                let next = Int(i.pointee.b), f = table + next, up = r + Int(i.pointee.c)
                if left < 0 || depth == FastStack.depth || up + f.pointee.registers > end { throw Failure.limit }
                var slot: UnsafeMutablePointer<FastUnit.Memo>?, tag: UInt64 = 0, second: UInt64 = 0
                if let memo = f.pointee.memo, up[0] == up[0] {
                    tag = up[0].bitPattern &+ 1   // never 0, which marks an empty place
                    if f.pointee.params > 1 { second = up[1].bitPattern }
                    var h = tag ^ (tag >> 32) ^ ((second ^ (second >> 29)) &* 0xC2B2_AE3D_27D4_EB4F)
                    h = h &* 0x9E37_79B9_7F4A_7C15
                    let place = memo + Int(truncatingIfNeeded: h >> (64 - FastUnit.memoBits))
                    if place.pointee.tag == tag, place.pointee.second == second {
                        r[Int(i.pointee.a)] = place.pointee.value
                        continue
                    }
                    slot = place
                }
                (frames + depth).initialize(to: .init(back: at, base: r, into: i.pointee.a, slot: slot, tag: tag, second: second, function: here))
                depth &+= 1
                here = next
                code = f.pointee.code
                at = code
                r = up
            case .give:
                let v = r[Int(i.pointee.b)]
                if depth == 0 { return v }
                depth &-= 1
                let f = frames + depth
                if let slot = f.pointee.slot { slot.pointee = .init(tag: f.pointee.tag, second: f.pointee.second, value: v) }
                here = f.pointee.function
                code = table[here].code
                at = f.pointee.back
                r = f.pointee.base
                r[Int(f.pointee.into)] = v
            case .stop: return 0

            case .item:
                let l = lists! + Int(i.pointee.b), d = r[Int(i.pointee.c)]
                guard d >= 0, d < Double(l.pointee.count) else { throw Failure.bail }
                let n = Int(d)
                guard Double(n) == d else { throw Failure.bail }
                r[Int(i.pointee.a)] = l.pointee.items[n]
            case .setItem:
                let l = lists! + Int(i.pointee.b), d = r[Int(i.pointee.c)]
                guard d >= 0, d < Double(l.pointee.count) else { throw Failure.bail }
                let n = Int(d)
                guard Double(n) == d else { throw Failure.bail }
                l.pointee.items[n] = r[Int(i.pointee.a)]
            case .count: r[Int(i.pointee.a)] = Double(lists![Int(i.pointee.b)].count)
            case .push:
                let l = lists! + Int(i.pointee.b)
                if l.pointee.count == l.pointee.room {
                    guard l.pointee.room < 100_000 else { throw Failure.limit }
                    let more = UnsafeMutablePointer<Double>.allocate(capacity: l.pointee.room * 2)
                    more.update(from: l.pointee.items, count: l.pointee.count)
                    l.pointee.items.deallocate()
                    l.pointee.items = more
                    l.pointee.room *= 2
                }
                l.pointee.items[l.pointee.count] = r[Int(i.pointee.c)]
                l.pointee.count += 1
                r[Int(i.pointee.a)] = Double(l.pointee.count)
            }
        }
    }
}

// MARK: - The arithmetic both lanes share

@inline(__always) func jsInt32(_ d: Double) -> Int32 {
    if abs(d) < 9e18 { return Int32(truncatingIfNeeded: Int64(d)) }
    return d.isFinite ? Int32(truncatingIfNeeded: Int64(d.truncatingRemainder(dividingBy: 4_294_967_296))) : 0
}

@inline(__always) func jsRemainder(_ a: Double, _ b: Double) -> Double {
    // Whole numbers are nearly every case, and dividing them as such is several times faster.
    if a >= 0, a <= 2_147_483_647, b >= 1, b <= 2_147_483_647 {
        let m = Int32(a), n = Int32(b)
        if Double(m) == a, Double(n) == b, a != 0 { return Double(n & (n &- 1) == 0 ? m & (n &- 1) : m % n) }   // halving is most of them
    }
    // Bigger whole numbers too: a quotient rounded up is one too high at most, which the sign gives away.
    if a > 0, a < 4_503_599_627_370_496, b >= 1, b <= 2_147_483_647, a.rounded(.towardZero) == a, b.rounded(.towardZero) == b {
        let r = a - (a / b).rounded(.towardZero) * b
        return r < 0 ? r + b : r
    }
    return a.truncatingRemainder(dividingBy: b)
}

/// Whole exponents up to 1000 are multiplied out, as JavaScriptCore does, so the last digit matches Safari's.
func jsPower(_ a: Double, _ b: Double) -> Double {
    if b >= 0, b <= 1000, b == b.rounded(.down) {
        var out = 1.0, square = a, left = Int(b)
        while left > 0 {
            if left & 1 == 1 { out *= square }
            square *= square
            left >>= 1
        }
        return out
    }
    return b.isNaN || (abs(a) == 1 && b.isInfinite) ? .nan : pow(a, b)
}

/// Scaled by the largest and summed with the lost bits carried, as JavaScriptCore does it.
func jsHypot(_ values: [Double]) -> Double {
    if values.contains(where: \.isInfinite) { return .infinity }
    if values.contains(where: \.isNaN) { return .nan }
    let largest = values.reduce(0) { Swift.max($0, Swift.abs($1)) }
    if largest == 0 { return 0 }
    var sum = 0.0, lost = 0.0
    for v in values {
        let scaled = v / largest, add = scaled * scaled - lost, next = sum + add
        lost = (next - sum) - add
        sum = next
    }
    return sum.squareRoot() * largest
}

/// JavaScript puts -0 below 0, so when two numbers are equal only their signs can differ, and the bits settle it.
@inline(__always) func jsMax(_ x: Double, _ y: Double) -> Double {
    x != x || y != y ? .nan : x == y ? Double(bitPattern: x.bitPattern & y.bitPattern) : x > y ? x : y
}
@inline(__always) func jsMin(_ x: Double, _ y: Double) -> Double {
    x != x || y != y ? .nan : x == y ? Double(bitPattern: x.bitPattern | y.bitPattern) : x < y ? x : y
}

@inline(__always) func jsRound(_ x: Double) -> Double {
    let r = x.rounded(.down), n = x - r >= 0.5 ? r + 1 : r
    return n == 0 && x < 0 ? -0.0 : n
}

// MARK: - Turning a function or a loop into instructions

final class FastCompiler {
    typealias Kind = FastUnit.Kind
    typealias Ins = FastUnit.Ins
    typealias Code = FastUnit.Code
    /// Not for the fast lane.
    struct Refuse: Error {}
    /// A guess about what a function gives back or a list holds was wrong; start over with it corrected.
    private struct Again: Error {}

    static let slowMaths: [(String, (Double) -> Double)] = [
        ("sin", sin), ("cos", cos), ("tan", tan), ("asin", asin), ("acos", acos), ("atan", atan), ("exp", exp), ("log", log), ("log2", log2),
        ("log10", log10), ("cbrt", cbrt), ("sinh", sinh), ("cosh", cosh), ("tanh", tanh), ("expm1", expm1), ("log1p", log1p),
        ("sign", { $0 > 0 ? 1 : $0 < 0 ? -1 : $0 })]
    private static let quickMaths: [String: Code] = ["sqrt": .sqrt, "abs": .abs, "floor": .floor, "ceil": .ceil, "trunc": .trunc, "round": .round]
    private static let pairMaths: [String: Code] = ["max": .max, "min": .min, "atan2": .atan2, "hypot": .hypot, "pow": .pow]

    struct Outer { let home: Scope, name: Symbol, register: Int32, kind: Kind; let constant: Bool; var assigned = false }
    static let outerRoom: Int32 = 32
    static let lastRegister = outerRoom

    private let machine: Machine
    private var gives: [ObjectIdentifier: Kind] = [:], holds: [ObjectIdentifier: Kind] = [:]
    private var functions: [Obj] = [], captures: [(home: Scope, name: Symbol, value: Value)] = [], members: [(object: Obj, name: String, value: Value)] = []
    // What keeps a name meaning the same here as in the interpreter: names this function declares, names it has taken from
    // outside, and whether we are in code that may not run. Anything unclear is refused.
    private var declared: Set<ObjectIdentifier> = [], borrowed: Set<ObjectIdentifier> = [], conditional = 0, declaring: Symbol?
    private var isLoop = false, keepsLast = false

    // The function or loop being written
    private var code: [Ins] = []
    private var names: [[(name: Symbol, register: Int32, kind: Kind, constant: Bool, isVar: Bool)]] = []
    private var top: Int32 = 0, most: Int32 = 0, floor: Int32 = 0
    private var home: Scope!, current = 0, selfCalls = 0
    private var breaks: [[Int]] = [], continues: [[Int]] = []
    private(set) var outers: [Outer] = []
    private(set) var lists: [(object: Obj, kind: Kind, written: Bool)] = []

    /// Whether turning this into machine code can pay for itself.
    var compiles = true
    init(_ machine: Machine) { self.machine = machine }

    func function(_ o: Obj) -> FastUnit? {
        for _ in 0..<8 {
            functions = [o]; captures = []; members = []
            do {
                let done = try writeFunctions(from: 0)
                return FastUnit(done, kind: gives[ObjectIdentifier(o)] ?? .number, captures: captures, members: members)
            } catch is Again { continue } catch { return nil }
        }
        return nil
    }

    /// The loop is number 0 in its unit; functions it calls follow.
    func loop(test: Node?, step: Node?, body: Node, bodyFirst: Bool, in scope: Scope, keepsLast: Bool) -> FastUnit? {
        isLoop = true
        self.keepsLast = keepsLast
        for _ in 0..<8 {
            functions = []; captures = []; members = []; outers = []; lists = []
            do {
                begin(scope, top: Self.outerRoom + 1)
                current = -1
                try writeLoop(test, step, body, bodyFirst: bodyFirst)
                emit(.stop)
                let main = (code: code, registers: Int(most) + 1, params: 0, memo: false)
                isLoop = false
                defer { isLoop = true }
                let rest = try writeFunctions(from: 0, offset: 1)
                // A function that reads an outer number the loop changes would see the old one.
                for c in captures where outers.contains(where: { $0.assigned && $0.home === c.home && $0.name === c.name }) { throw Refuse() }
                return FastUnit([main] + rest, kind: .number, captures: captures, members: members, compiles: compiles)
            } catch is Again { continue } catch { return nil }
        }
        return nil
    }

    private var offset = 0
    private func writeFunctions(from first: Int, offset: Int = 0) throws -> [(code: [Ins], registers: Int, params: Int, memo: Bool)] {
        self.offset = offset
        var out: [(code: [Ins], registers: Int, params: Int, memo: Bool)] = [], n = first
        while n < functions.count {
            guard n < 32, let source = functions[n].code, let scope = functions[n].scope, source.params.count <= 16 else { throw Refuse() }
            begin(scope, top: 0)
            current = n
            for p in source.params {
                guard case .name(let name) = p, !names[0].contains(where: { $0.name === name }) else { throw Refuse() }
                names[0].append((name, try take(), .number, false, true))
            }
            for s in source.body { try statement(s) }
            guard source.body.last.map(alwaysReturns) ?? false else { throw Refuse() }
            out.append((code, Int(most) + 1, source.params.count, selfCalls > 1 && (1...2).contains(source.params.count)))
            n += 1
        }
        return out
    }

    private func begin(_ scope: Scope, top: Int32) {
        code = []; names = [[]]; self.top = top; most = top; floor = 0; home = scope; selfCalls = 0; breaks = []; continues = []
        declared = []; borrowed = []; conditional = 0; declaring = nil
    }
    private func alwaysReturns(_ n: Node) -> Bool {
        switch n {
        case .returns: true
        case .block(let b): b.last.map(alwaysReturns) ?? false
        case .branch(_, let a, let b?): alwaysReturns(a) && alwaysReturns(b)
        default: false
        }
    }

    // Writing instructions
    private func emit(_ op: Code, _ a: Int32 = 0, _ b: Int32 = 0, _ c: Int32 = 0, k: Double = 0) { code.append(.init(op: op, a: a, b: b, c: c, k: k)) }
    private func jump(_ op: Code, _ b: Int32 = 0, _ c: Int32 = 0, k: Double = 0, to list: inout [Int]) { list.append(code.count); emit(op, -1, b, c, k: k) }
    private func land(_ list: [Int]) { for n in list { code[n].a = Int32(code.count) } }
    private func take() throws -> Int32 {
        guard top < 250, code.count < 20_000 else { throw Refuse() }
        defer { top += 1; most = max(most, top) }
        return top
    }
    /// Gives back the registers `work` used for its workings.
    private func borrowing<T>(_ work: () throws -> T) rethrows -> T {
        let kept = top
        defer { top = max(kept, floor) }
        return try work()
    }

    // Names
    private enum Place { case register(Int32, Kind, constant: Bool), fixed(Double, Kind) }

    private func local(_ name: Symbol) -> (Int32, Kind, Bool)? {
        for level in names.reversed() { if let v = level.last(where: { $0.name === name }) { return (v.register, v.kind, v.constant) } }
        return nil
    }
    private func look(_ name: Symbol) throws -> Place {
        if name === declaring { throw Refuse() }   // let x = x
        if let (r, k, c) = local(name) { return .register(r, k, constant: c) }
        let (scope, slot) = try outside(name)
        let kind: Kind, value: Double
        switch slot.value {
        case .number(let n): kind = .number; value = n
        case .bool(let b): kind = .bool; value = b ? 1 : 0
        default: throw Refuse()
        }
        if !isLoop { capture(scope, name, slot.value); return .fixed(value, kind) }
        if let o = outers.first(where: { $0.home === scope && $0.name === name }) { return .register(o.register, o.kind, constant: o.constant) }
        guard outers.count < Int(Self.outerRoom) else { throw Refuse() }
        let o = Outer(home: scope, name: name, register: Int32(outers.count), kind: kind, constant: slot.constant)
        outers.append(o)
        return .register(o.register, kind, constant: o.constant)
    }
    private func outside(_ name: Symbol) throws -> (Scope, Scope.Slot) {
        guard !declared.contains(ObjectIdentifier(name)) else { throw Refuse() }
        borrowed.insert(ObjectIdentifier(name))
        var s: Scope? = home
        while let here = s { if let slot = here.vars[name] { return (here, slot) }; s = here.parent }
        throw Refuse()
    }
    private func capture(_ scope: Scope, _ name: Symbol, _ value: Value) {
        if !captures.contains(where: { $0.home === scope && $0.name === name }) { captures.append((scope, name, value)) }
    }
    private func writable(_ name: Symbol) throws -> (Int32, Kind) {
        guard case .register(let r, let k, constant: false) = try look(name) else { throw Refuse() }
        if local(name) == nil, let n = outers.firstIndex(where: { $0.register == r }) { outers[n].assigned = true }
        return (r, k)
    }
    /// The list called `node`, when it is one the loop can copy out: all numbers, or all true and false.
    private func list(_ node: Node) throws -> Int32 {
        guard isLoop, case .name(let name) = node, local(name) == nil else { throw Refuse() }
        let (scope, slot) = try outside(name)
        guard case .object(let o) = slot.value, o.kind == .array else { throw Refuse() }
        capture(scope, name, slot.value)
        if let n = lists.firstIndex(where: { $0.object === o }) { return Int32(n) }
        var kind = holds[ObjectIdentifier(o)] ?? .number
        for (n, v) in o.items.enumerated() {
            let k: Kind
            switch v { case .number: k = .number; case .bool: k = .bool; default: throw Refuse() }
            if n == 0 { kind = k } else if k != kind { throw Refuse() }
        }
        lists.append((o, kind, false))
        return Int32(lists.count - 1)
    }
    private func store(_ list: Int32, _ kind: Kind) throws {
        let l = lists[Int(list)]
        if l.kind != kind {
            guard l.object.items.isEmpty, holds[ObjectIdentifier(l.object)] == nil else { throw Refuse() }
            holds[ObjectIdentifier(l.object)] = kind
            throw Again()
        }
        lists[Int(list)].written = true
    }

    // Statements
    private func scoped(_ work: () throws -> Void) rethrows {
        names.append([])
        defer { names.removeLast() }
        try borrowing(work)
    }

    private func statement(_ node: Node) throws {
        switch node {
        case .empty: break
        case .expression(let e):
            try borrowing {
                guard keepsLast, isLoop else { return try discard(e) }
                guard try value(e, into: Self.lastRegister, fresh: true) == .number else { throw Refuse() }
            }
        case .declare(let word, let targets):
            for (target, first) in targets {
                guard case .name(let name) = target, let first else { throw Refuse() }
                if word == "var" {
                    if let old = names.joined().last(where: { $0.name === name }) {
                        guard old.isVar else { throw Refuse() }
                        try borrowing {
                            let t = try take()
                            guard try value(first, into: t, fresh: true) == old.kind else { throw Refuse() }
                            emit(.move, old.register, t)
                        }
                        continue
                    }
                    guard !isLoop else { throw Refuse() }   // it would be seen after the loop
                }
                // A var that might not be reached stays in its block, so a later read of it is refused.
                let level = word == "var" && conditional == 0 ? 0 : names.count - 1
                guard !names[level].contains(where: { $0.name === name }) else { throw Refuse() }
                let r = try take()
                if word != "var" { declaring = name }
                let kind = try borrowing { try value(first, into: r, fresh: true) }
                declaring = nil
                guard !borrowed.contains(ObjectIdentifier(name)) else { throw Refuse() }
                declared.insert(ObjectIdentifier(name))
                names[level].append((name, r, kind, word == "const", word == "var"))
                if word == "var", level == 0 { floor = max(floor, r + 1) }
            }
        case .block(let list): try scoped { for s in list { try statement(s) } }
        case .branch(let test, let yes, let no):
            var otherwise: [Int] = [], end: [Int] = []
            try branch(test, when: false, to: &otherwise)
            conditional += 1
            defer { conditional -= 1 }
            try scoped { try statement(yes) }
            if let no {
                jump(.jump, to: &end)
                land(otherwise)
                try scoped { try statement(no) }
                land(end)
            } else { land(otherwise) }
        case .loop(let first, let test, let step, let body, _):
            try scoped {
                if let first { try statement(first) }
                try writeLoop(test, step, body, bodyFirst: false)
            }
        case .repeatWhile(let body, let test, _): try writeLoop(test, nil, body, bodyFirst: true)
        case .returns(let e?):
            guard !isLoop else { throw Refuse() }
            try borrowing {
                let (r, kind) = try operand(e)
                let me = ObjectIdentifier(functions[current])
                if let known = gives[me] { guard known == kind else { throw Refuse() } }
                else if kind == .bool { gives[me] = .bool; throw Again() }
                else { gives[me] = .number }
                emit(.give, 0, r)
            }
        case .breaks: guard !breaks.isEmpty else { throw Refuse() }; jump(.jump, to: &breaks[breaks.count - 1])
        case .continues: guard !continues.isEmpty else { throw Refuse() }; jump(.jump, to: &continues[continues.count - 1])
        default: throw Refuse()
        }
    }

    private func writeLoop(_ test: Node?, _ step: Node?, _ body: Node, bodyFirst: Bool) throws {
        breaks.append([]); continues.append([])
        var out: [Int] = []
        if let test, !bodyFirst { try branch(test, when: false, to: &out) }
        let start = Int32(code.count)
        emit(.tick)
        conditional += 1
        try scoped { try statement(body) }
        conditional -= 1
        land(continues.removeLast())
        if let step { try borrowing { try discard(step) } }
        // The test is written a second time at the bottom, which saves a jump on every turn.
        var again: [Int] = []
        if let test { try branch(test, when: true, to: &again) } else { jump(.jump, to: &again) }
        for n in again { code[n].a = start }
        land(out)
        land(breaks.removeLast())
    }

    /// Jumps when `node` is true, or when it is not.
    private func branch(_ node: Node, when wanted: Bool, to list: inout [Int]) throws {
        try borrowing {
            switch node {
            case .unary("!", let e): return try branch(e, when: !wanted, to: &list)
            case .binary(let op, let a, let b) where op == .and || op == .or:
                if (op == .and) != wanted {
                    try branch(a, when: wanted, to: &list)
                    try branch(b, when: wanted, to: &list)
                } else {
                    var skip: [Int] = []
                    try branch(a, when: !wanted, to: &skip)
                    try branch(b, when: wanted, to: &list)
                    land(skip)
                }
            case .binary(var op, let a, let b) where [.less, .more, .lessEqual, .moreEqual, .equal, .notEqual, .same, .notSame].contains(op):
                var wanted = wanted
                let (left, k1) = try steady(a, before: b)
                if op == .notEqual || op == .notSame { wanted.toggle(); op = op == .notSame ? .same : .equal }
                if case .literal(.number(let k)) = b {
                    if op == .same, k1 != .number { throw Refuse() }
                    let codes: [Op: (Code, Code)] = [.less: (.ifLessK, .unlessLessK), .more: (.ifMoreK, .unlessMoreK), .lessEqual: (.ifLessEqualK, .unlessLessEqualK),
                                                     .moreEqual: (.ifMoreEqualK, .unlessMoreEqualK), .equal: (.ifEqualK, .unlessEqualK), .same: (.ifEqualK, .unlessEqualK)]
                    let c = codes[op]!
                    return jump(wanted ? c.0 : c.1, left, k: k, to: &list)
                }
                let (right, k2) = try operand(b)
                if op == .same, k1 != k2 { throw Refuse() }
                switch op {
                case .less: jump(wanted ? .ifLess : .unlessLess, left, right, to: &list)
                case .more: jump(wanted ? .ifLess : .unlessLess, right, left, to: &list)
                case .lessEqual: jump(wanted ? .ifLessEqual : .unlessLessEqual, left, right, to: &list)
                case .moreEqual: jump(wanted ? .ifLessEqual : .unlessLessEqual, right, left, to: &list)
                default: jump(wanted ? .ifEqual : .unlessEqual, left, right, to: &list)
                }
            default:
                let (r, _) = try operand(node)
                jump(wanted ? .ifTrue : .unlessTrue, r, to: &list)
            }
        }
    }

    // Expressions
    private func discard(_ e: Node) throws {
        switch e {
        case .assign: _ = try assign(e)
        case .update(let op, _, .name(let name)):
            let (r, kind) = try writable(name)
            guard kind == .number else { throw Refuse() }
            emit(.addK, r, r, k: op == "++" ? 1 : -1)
        case .sequence(let a, let b): try discard(a); try discard(b)
        default: _ = try value(e, into: try take(), fresh: true)
        }
    }

    /// Where the value is: a variable's own register, or a new one it was worked out into.
    private func operand(_ e: Node) throws -> (Int32, Kind) {
        if case .name(let name) = e, case .register(let r, let k, _) = try look(name) { return (r, k) }
        let t = try take()
        return (t, try value(e, into: t, fresh: true))
    }
    /// The same, but safe to read after `next` has run, in case `next` changes the variable (i + i++).
    private func steady(_ e: Node, before next: Node) throws -> (Int32, Kind) {
        let (r, k) = try operand(e)
        guard case .name = e, changes(next) else { return (r, k) }
        let t = try take()
        emit(.move, t, r)
        return (t, k)
    }
    private func changes(_ e: Node) -> Bool {
        switch e {
        case .literal, .name: false
        case .unary(_, let a): changes(a)
        case .binary(_, let a, let b), .member(let a, let b, _): changes(a) || changes(b)
        case .choice(let a, let b, let c): changes(a) || changes(b) || changes(c)
        case .call(let f, let args, _): changes(f) || args.contains(where: changes)
        default: true
        }
    }

    /// Writes the value into `into`. `fresh` promises the expression itself cannot read that register.
    private func value(_ e: Node, into d: Int32, fresh: Bool) throws -> Kind {
        switch e {
        case .literal(.number(let n)): emit(.load, d, k: n); return .number
        case .literal(.bool(let b)): emit(.load, d, k: b ? 1 : 0); return .bool
        case .name(let name):
            switch try look(name) {
            case .register(let r, let k, _): emit(.move, d, r); return k
            case .fixed(let v, let k): emit(.load, d, k: v); return k
            }
        case .unary(let op, let a):
            return try borrowing {
                if op == "-", case .literal(.number(let n)) = a { emit(.load, d, k: -n); return .number }
                let (r, _) = try operand(a)
                switch op {
                case "-": emit(.negate, d, r); return .number
                case "+": emit(.move, d, r); return .number
                case "~": emit(.bitNot, d, r); return .number
                case "!": emit(.not, d, r); return .bool
                default: throw Refuse()
                }
            }
        case .update(let op, let prefix, let target):
            let by = op == "++" ? 1.0 : -1.0
            if case .name(let name) = target {
                let (r, kind) = try writable(name)
                guard kind == .number else { throw Refuse() }
                if !prefix { emit(.move, d, r) }
                emit(.addK, r, r, k: by)
                if prefix { emit(.move, d, r) }
                return .number
            }
            guard case .member(let base, let key, false) = target else { throw Refuse() }
            return try borrowing {
                let l = try list(base), n = try index(key), t = try take()
                guard lists[Int(l)].kind == .number else { throw Refuse() }
                emit(.item, t, l, n)
                if !prefix { emit(.move, d, t) }
                emit(.addK, t, t, k: by)
                try store(l, .number)
                emit(.setItem, t, l, n)
                if prefix { emit(.move, d, t) }
                return .number
            }
        case .binary(let op, let a, let b):
            if op == .and || op == .or {
                guard fresh else { throw Refuse() }
                let k = try borrowing { try value(a, into: d, fresh: true) }
                var end: [Int] = []
                jump(op == .and ? .unlessTrue : .ifTrue, d, to: &end)
                guard try borrowing({ try value(b, into: d, fresh: true) }) == k else { throw Refuse() }
                land(end)
                return k
            }
            let codes: [Op: Code] = [.add: .add, .minus: .sub, .times: .mul, .over: .div, .rest: .rem, .power: .pow, .bitAnd: .bitAnd, .bitOr: .bitOr,
                                     .bitXor: .bitXor, .left: .left, .right: .right, .rightZero: .rightZero]
            guard let code = codes[op] else {
                if op == .orElse || op == .within { throw Refuse() }
                var yes: [Int] = [], end: [Int] = []
                try branch(e, when: true, to: &yes)
                emit(.load, d, k: 0)
                jump(.jump, to: &end)
                land(yes)
                emit(.load, d, k: 1)
                land(end)
                return .bool
            }
            return try borrowing {
                let (left, _) = try steady(a, before: b)
                try arithmetic(code, d, left, b)
                return .number
            }
        case .assign:
            let (r, k) = try assign(e)
            emit(.move, d, r)
            return k
        case .choice(let test, let yes, let no):
            guard fresh else { throw Refuse() }
            var otherwise: [Int] = [], end: [Int] = []
            try branch(test, when: false, to: &otherwise)
            let k = try borrowing { try value(yes, into: d, fresh: true) }
            jump(.jump, to: &end)
            land(otherwise)
            guard try borrowing({ try value(no, into: d, fresh: true) }) == k else { throw Refuse() }
            land(end)
            return k
        case .sequence(let a, let b):
            try borrowing { try discard(a) }
            return try value(b, into: d, fresh: fresh)
        case .member(let base, let key, false):
            if case .name(let name) = base, isMath(name), case .literal(.string(let word)) = key {
                guard let math = machine.math, case .number(let v)? = math[word] else { throw Refuse() }
                members.append((math, word, .number(v)))
                emit(.load, d, k: v)
                return .number
            }
            return try borrowing {
                let l = try list(base)
                if case .literal(.string("length")) = key { emit(.count, d, l); return .number }
                emit(.item, d, l, try index(key))
                return lists[Int(l)].kind
            }
        case .call(let callee, let args, false): return try borrowing { try call(callee, args, into: d) }
        default: throw Refuse()
        }
    }

    private func index(_ key: Node) throws -> Int32 {
        if case .literal(.string) = key { throw Refuse() }
        let (r, k) = try operand(key)
        guard k == .number else { throw Refuse() }
        guard case .name = key else { return r }
        let t = try take()   // a[i] = i++ must use the first i
        emit(.move, t, r)
        return t
    }

    private func arithmetic(_ op: Code, _ d: Int32, _ left: Int32, _ b: Node) throws {
        if case .literal(.number(let k)) = b, let short = [Code.add: Code.addK, .sub: .subK, .mul: .mulK, .div: .divK, .rem: .remK][op] {
            return emit(short, d, left, k: k)
        }
        emit(op, d, left, try operand(b).0)
    }

    private func assign(_ e: Node) throws -> (Int32, Kind) {
        guard case .assign(let op, let target, let from) = e else { throw Refuse() }
        let codes: [Op: Code] = [.add: .add, .minus: .sub, .times: .mul, .over: .div, .rest: .rem, .power: .pow, .bitAnd: .bitAnd, .bitOr: .bitOr,
                                 .bitXor: .bitXor, .left: .left, .right: .right, .rightZero: .rightZero]
        if case .name(let name) = target {
            let (r, kind) = try writable(name)
            try borrowing {
                if let op {
                    guard let code = codes[op], kind == .number else { throw Refuse() }
                    try arithmetic(code, r, try steady(target, before: from).0, from)
                } else if case .binary(let op, _, _) = from, codes[op] != nil {
                    guard try value(from, into: r, fresh: false) == kind else { throw Refuse() }   // it writes last, so it may read r
                } else {
                    let t = try take()
                    guard try value(from, into: t, fresh: true) == kind else { throw Refuse() }
                    emit(.move, r, t)
                }
            }
            return (r, kind)
        }
        guard case .member(let base, let key, false) = target else { throw Refuse() }
        let l = try list(base), n = try index(key), t = try take()
        if let op {
            guard let code = codes[op], lists[Int(l)].kind == .number else { throw Refuse() }
            emit(.item, t, l, n)
            try borrowing { try arithmetic(code, t, t, from) }
            try store(l, .number)
        } else { try store(l, try borrowing { try value(from, into: t, fresh: true) }) }
        emit(.setItem, t, l, n)
        return (t, lists[Int(l)].kind)
    }

    private func isMath(_ name: Symbol) -> Bool {
        guard name.text == "Math", local(name) == nil, let (scope, slot) = try? outside(name),
              case .object(let o) = slot.value, o === machine.math else { return false }
        capture(scope, name, slot.value)
        return true
    }

    private func call(_ callee: Node, _ args: [Node], into d: Int32) throws -> Kind {
        if case .member(let base, .literal(.string(let word)), false) = callee {
            if case .name(let name) = base, isMath(name) {
                // Only while it is still the function Math started with.
                guard let math = machine.math, case .object(let now)? = math[word], case .object(let built)? = machine.mathBuiltins[word], now === built else { throw Refuse() }
                members.append((math, word, .object(now)))
                if let op = Self.quickMaths[word], args.count == 1 { emit(op, d, try operand(args[0]).0); return .number }
                if let n = Self.slowMaths.firstIndex(where: { $0.0 == word }), args.count == 1 {
                    emit(.maths, d, try operand(args[0]).0, Int32(n))
                    return .number
                }
                guard let op = Self.pairMaths[word], args.count == 2 || (args.count > 2 && (op == .max || op == .min)) else { throw Refuse() }
                let t = try take()
                guard try value(args[0], into: t, fresh: true) == .number else { throw Refuse() }
                for more in args.dropFirst() { emit(op, t, t, try operand(more).0) }
                emit(.move, d, t)
                return .number
            }
            guard word == "push", args.count == 1 else { throw Refuse() }
            let l = try list(base), (r, k) = try operand(args[0])
            try store(l, k)
            emit(.push, d, l, r)
            return .number
        }
        guard case .name(let name) = callee, local(name) == nil else { throw Refuse() }
        let (scope, slot) = try outside(name)
        guard case .object(let o) = slot.value, let code = o.code, args.count >= code.params.count, args.count <= 16 else { throw Refuse() }
        capture(scope, name, slot.value)
        let n: Int
        if let known = functions.firstIndex(where: { $0 === o }) { n = known } else { n = functions.count; functions.append(o) }
        if n == current { selfCalls += 1 }
        // Arguments go in a row at the top, where the function called will find them as its first registers.
        let first = top
        for a in args {
            let r = try take()
            guard try borrowing({ try value(a, into: r, fresh: true) }) == .number else { throw Refuse() }
        }
        emit(.call, d, Int32(n + (isLoop ? 1 : offset)), first)
        return gives[ObjectIdentifier(o)] ?? .number
    }
}

// MARK: - Getting in and out of the fast lane

extension Machine {
    /// Runs a call in the fast lane, or gives nil when it has to go the ordinary way.
    func fastCall(_ o: Obj, _ code: FunctionNode, _ args: [Value]) throws -> Value? {
        guard !o.slow, args.count >= code.params.count else { return nil }
        for n in 0..<code.params.count { guard case .number = args[n] else { return nil } }
        if o.fast?.stillTrue != true {
            o.tries += 1
            o.fast = o.tries < 8 ? FastCompiler(self).function(o) : nil
            if o.fast == nil { o.slow = true; return nil }
        }
        guard let unit = o.fast else { return nil }
        for n in 0..<code.params.count { if case .number(let v) = args[n] { stack.base[n] = v } }
        do {
            let v = try stack.run(unit, fuel: &fuel, lists: nil)
            return unit.kind == .bool ? .bool(v != 0) : .number(v)
        } catch { throw Stop.limit }
    }

    /// Runs a whole loop in the fast lane. False means nothing was changed and the ordinary way should run it.
    func fastLoop(_ note: LoopNote, test: Node?, step: Node?, body: Node, bodyFirst: Bool = false, in scope: Scope) throws -> Bool {
        guard !note.slow else { return false }
        let compiler = FastCompiler(self)
        compiler.compiles = note.turns < 0 || note.turns > 1000     // a loop is written afresh each time it starts
        guard let unit = compiler.loop(test: test, step: step, body: body, bodyFirst: bodyFirst, in: scope, keepsLast: lastMatters) else {
            note.slow = true
            return false
        }
        let base = stack.base
        for o in compiler.outers {
            switch o.home.vars[o.name]?.value {
            case .number(let n)?: base[Int(o.register)] = n
            case .bool(let b)?: base[Int(o.register)] = b ? 1 : 0
            default: return false
            }
        }
        let untouched = Double(bitPattern: 0x7FF8_0000_DEAD_BEEF)
        base[Int(FastCompiler.lastRegister)] = untouched
        let count = compiler.lists.count
        let lists = UnsafeMutablePointer<FastList>.allocate(capacity: max(1, count))
        var copied = 0
        for (n, l) in compiler.lists.enumerated() {
            let room = max(16, l.object.items.count), items = UnsafeMutablePointer<Double>.allocate(capacity: room)
            for (i, v) in l.object.items.enumerated() {
                switch v { case .number(let d): items[i] = d; case .bool(let b): items[i] = b ? 1 : 0; default: items[i] = 0 }
            }
            copied += l.object.items.count
            (lists + n).initialize(to: FastList(object: l.object, kind: l.kind, written: l.written, items: items, count: l.object.items.count, room: room))
        }
        defer {
            for n in 0..<count { lists[n].items.deallocate() }
            lists.deinitialize(count: count)
            lists.deallocate()
        }
        let before = fuel
        do { _ = try stack.run(unit, fuel: &fuel, lists: lists) }
        catch FastStack.Failure.bail { note.slow = true; return false }   // it read past a list; nothing has been written back
        catch { throw Stop.limit }
        // Copying a long list in and out for a few turns is a loss. Twice, and this loop stays in the ordinary lane.
        if copied > 64, (before - fuel) * 4 < copied { note.losses += 1; if note.losses > 1 { note.slow = true } }
        note.turns = before - fuel
        if before - fuel < 8 { note.short += 1; if note.short > 40 { note.slow = true } }

        for o in compiler.outers where o.assigned {
            let v = base[Int(o.register)]
            o.home.vars[o.name]?.value = o.kind == .bool ? .bool(v != 0) : .number(v)
        }
        for n in 0..<count where lists[n].written {
            let l = lists[n]
            l.object.items = (0..<l.count).map { l.kind == .bool ? .bool(l.items[$0] != 0) : .number(l.items[$0]) }
        }
        let end = base[Int(FastCompiler.lastRegister)]
        if lastMatters, end.bitPattern != untouched.bitPattern { last = .number(end) }
        return true
    }
}
