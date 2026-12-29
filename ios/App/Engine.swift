import Foundation

/// Blackcomb's own JavaScript engine: a reader, a parser and a tree-walking interpreter, all in Swift.
/// It works out what you type in the address bar. Web pages never run on it: Apple requires WebKit's engine for those (2.5.6).
/// The core of the language is here. Classes, regular expressions, promises, generators and modules are not, and code that
/// uses something missing stops with an error instead of a wrong answer.
enum Engine {
    enum Outcome: Equatable {
        case value(String)
        case nothing            // undefined or a function: nothing worth showing
        case failure(String)
    }

    /// Runs `source` on a thread of its own, because a tree walker needs a deeper stack than an iPhone's main thread has.
    /// `budget` counts steps, so an endless loop or a runaway string ends instead of hanging the app.
    static func run(_ source: String, budget: Int = 200_000) -> Outcome {
        // A short line with no function in it cannot nest deeply, so it needs no thread of its own.
        if source.utf8.count <= 40, !source.contains("=>"), !source.contains("function"), !source.contains("{") {
            return Machine(budget: budget).run(source)
        }
        final class Box: @unchecked Sendable { var outcome = Outcome.nothing }
        let box = Box(), done = DispatchSemaphore(value: 0)
        let thread = Thread {
            autoreleasepool { box.outcome = Machine(budget: budget).run(source) }
            done.signal()
        }
        thread.stackSize = 32 << 20
        thread.qualityOfService = .userInteractive
        thread.start()
        done.wait()
        return box.outcome
    }

    /// The answer to show under the address bar, or nil when what was typed is a search or an address.
    static func answer(_ typed: String) -> String? {
        let s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        // A date or phone number (2026-12-25) has two or more dashes or slashes and nothing else: a search, not a sum.
        let numbered = s.allSatisfy { $0.isNumber || $0 == "-" || $0 == "/" || $0 == "." } && s.filter { $0 == "-" || $0 == "/" }.count > 1
        guard s.count <= 500, !s.contains("://"), !numbered, s.contains(where: { "+-*/%([<>=?`&|^.".contains($0) }),
              Double(s) == nil, case .value(let v) = run(s), v != s, !v.isEmpty else { return nil }
        return v
    }
}

// MARK: - Values

enum Value {
    case undefined, null, bool(Bool), number(Double), string(String), object(Obj)

    var isNullish: Bool { switch self { case .undefined, .null: true; default: false } }
}

final class Obj {
    enum Kind { case plain, array, function, error }
    let kind: Kind
    var items: [Value] = []
    private(set) var props: [String: Value] = [:]
    private var order: [String] = []
    var code: FunctionNode?
    var scope: Scope?
    var native: ((Value, [Value]) throws -> Value)?
    // The fast lane's version of a function (EngineFast.swift), and whether it is worth asking for one.
    var fast: FastUnit?, slow = false, tries = 0

    init(_ kind: Kind) { self.kind = kind }

    subscript(key: String) -> Value? {
        get { props[key] }
        set {
            if let newValue { if props.updateValue(newValue, forKey: key) == nil { order.append(key) } }
            else if props.removeValue(forKey: key) != nil { order.removeAll { $0 == key } }
        }
    }

    /// Room for what a literal is about to write, so it is not moved as it grows.
    func reserve(_ n: Int) { props.reserveCapacity(n); order.reserveCapacity(n) }

    /// Own keys the way JavaScript lists them: whole numbers first, in order, then the rest as they were added.
    var keys: [String] {
        if kind == .array { return items.indices.map(String.init) + order }
        let whole = order.compactMap { k in UInt32(k).flatMap { String($0) == k ? $0 : nil } }.sorted()
        return whole.isEmpty ? order : whole.map { String($0) } + order.filter { k in UInt32(k).map { String($0) != k } ?? true }
    }

    func empty() { items = []; props = [:]; order = []; code = nil; scope = nil; native = nil; fast = nil }
}

/// One name in the script. There is a single object for each, so comparing two names is comparing two addresses.
final class Symbol { let text: String; init(_ text: String) { self.text = text } }

final class Symbols {
    private var table: [String: Symbol] = [:]
    func callAsFunction(_ text: String) -> Symbol {
        if let s = table[text] { return s }
        let s = Symbol(text)
        table[text] = s
        return s
    }
    func known(_ text: String) -> Symbol? { table[text] }
}

enum Op: String {
    case add = "+", minus = "-", times = "*", over = "/", rest = "%", power = "**"
    case same = "===", notSame = "!==", equal = "==", notEqual = "!=", less = "<", more = ">", lessEqual = "<=", moreEqual = ">=", within = "in"
    case bitAnd = "&", bitOr = "|", bitXor = "^", left = "<<", right = ">>", rightZero = ">>>", and = "&&", or = "||", orElse = "??"
}

final class Scope {
    struct Slot { var value: Value; var constant = false; var lexical = false; var dead = false }   // dead: declared further down
    /// A scope holds a handful of names, so walking a short list beats hashing text.
    struct Vars {
        private var list = ContiguousArray<(name: Symbol, slot: Slot)>()
        private func place(_ name: Symbol) -> Int? {
            var i = 0
            while i < list.count { if list[i].name === name { return i }; i += 1 }
            return nil
        }
        subscript(name: Symbol) -> Slot? {
            get { place(name).map { list[$0].slot } }
            set {
                guard let newValue else { return }
                if let i = place(name) { list[i].slot = newValue } else { list.append((name, newValue)) }
            }
        }
        /// Adds to the end of a piece of text where it lies. Anything else holding the text would make Swift copy all of it.
        mutating func grow(_ name: Symbol, by more: String) -> Value? {
            guard let i = place(name), case .string(var s) = list[i].slot.value else { return nil }
            list[i].slot.value = .undefined
            s += more
            list[i].slot.value = .string(s)
            return .string(s)
        }
    }
    var vars = Vars()
    let parent: Scope?
    let isFunction: Bool
    init(_ parent: Scope?, isFunction: Bool = false) { self.parent = parent; self.isFunction = isFunction }
}

/// Why running stopped early. Only `thrown` can be caught by the script's own try and catch.
enum Stop: Error {
    case thrown(Value)
    case limit
    case unsupported(String)
    case syntax(String)
    case short      // ?. found nothing, so the rest of the chain is skipped
}

// MARK: - Reading

private enum Token: Equatable {
    case number(Double), string(String), template([String], [String]), name(String), op(String), end
}

private struct Reader {
    private let s: [Unicode.Scalar]
    private var i = 0
    private static let ops = [">>>=", "...", "===", "!==", "**=", "<<=", ">>=", ">>>", "&&=", "||=", "??=", "=>", "==", "!=", "<=", ">=",
                              "&&", "||", "??", "?.", "++", "--", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<", ">>", "**",
                              "{", "}", "(", ")", "[", "]", ";", ",", "<", ">", "+", "-", "*", "/", "%", "&", "|", "^", "!", "~", "?", ":", "=", "."]
        .map { Array($0.unicodeScalars) }

    init(_ text: String) { s = Array(text.unicodeScalars) }

    static func all(_ text: String) throws -> [(token: Token, newline: Bool)] {
        var r = Reader(text), out: [(token: Token, newline: Bool)] = []
        while true {
            let newline = try r.skipSpace()
            let t = try r.next()
            out.append((t, newline))
            if t == .end { return out }
        }
    }

    private func peek(_ n: Int = 0) -> Unicode.Scalar? { i + n < s.count ? s[i + n] : nil }
    private func isDigit(_ c: Unicode.Scalar?) -> Bool { c.map { ("0"..."9").contains($0) } ?? false }
    private func startsName(_ c: Unicode.Scalar) -> Bool { c == "_" || c == "$" || c.properties.isAlphabetic }

    private mutating func skipSpace() throws -> Bool {
        var newline = false
        while let c = peek() {
            if c == "\n" || c == "\r" || c == "\u{2028}" || c == "\u{2029}" { newline = true; i += 1 }
            else if c.properties.isWhitespace || c == "\u{FEFF}" { i += 1 }
            else if c == "/", peek(1) == "/" { while let d = peek(), d != "\n" { _ = d; i += 1 } }
            else if c == "/", peek(1) == "*" {
                i += 2
                while !(peek() == "*" && peek(1) == "/") {
                    guard let d = peek() else { throw Stop.syntax("comment is not closed") }
                    if d == "\n" { newline = true }
                    i += 1
                }
                i += 2
            } else { break }
        }
        return newline
    }

    private mutating func next() throws -> Token {
        guard let c = peek() else { return .end }
        if isDigit(c) || (c == "." && isDigit(peek(1))) { return .number(try number()) }
        if c == "\"" || c == "'" { return .string(try quoted(c)) }
        if c == "`" { i += 1; let t = try template(); return .template(t.0, t.1) }
        if startsName(c) {
            let start = i
            while let d = peek(), startsName(d) || isDigit(d) { i += 1 }
            return .name(text(start, i))
        }
        for op in Self.ops where i + op.count <= s.count && s[i..<(i + op.count)].elementsEqual(op) {
            if op.count == 2, op[0] == "?", op[1] == ".", isDigit(peek(2)) { continue }   // a?.5:1 is a choice, not a chain
            i += op.count
            return .op(String(String.UnicodeScalarView(op)))
        }
        throw Stop.syntax("unexpected \(c)")
    }

    private func text(_ a: Int, _ b: Int) -> String { String(String.UnicodeScalarView(s[a..<b])) }

    private mutating func number() throws -> Double {
        let bases: [Unicode.Scalar: Int] = ["x": 16, "X": 16, "b": 2, "B": 2, "o": 8, "O": 8]
        var value: Double
        if peek() == "0", let mark = peek(1), let base = bases[mark] {
            i += 2
            var any = false
            value = 0
            while let d = peek().flatMap({ Character($0).hexDigitValue }), d < base { value = value * Double(base) + Double(d); i += 1; any = true }
            guard any else { throw Stop.syntax("number has no digits") }
        } else {
            if peek() == "0", isDigit(peek(1)) { throw Stop.syntax("number starts with 0") }
            var digits = ""
            func take(_ r: inout Reader) { while let d = r.peek(), r.isDigit(d) || (d == "_" && r.isDigit(r.peek(1))) { if d != "_" { digits.unicodeScalars.append(d) }; r.i += 1 } }
            take(&self)
            if peek() == "." { i += 1; digits += "."; take(&self) }
            if peek() == "e" || peek() == "E" {
                let signed = peek(1) == "+" || peek(1) == "-"
                guard isDigit(peek(signed ? 2 : 1)) else { throw Stop.syntax("bad exponent") }
                digits += "e" + (peek(1) == "-" ? "-" : "")
                i += signed ? 2 : 1
                take(&self)
            }
            if digits.hasPrefix(".") { digits = "0" + digits }
            guard let d = Double(digits.replacingOccurrences(of: ".e", with: "e").trimmingSuffix(".")) else { throw Stop.syntax("bad number") }
            value = d
        }
        if let c = peek(), startsName(c) || isDigit(c) { throw Stop.syntax("a name cannot follow a number") }
        return value
    }

    private mutating func escape() throws -> String {
        guard let c = peek() else { throw Stop.syntax("text is not closed") }
        i += 1
        switch c {
        case "n": return "\n"
        case "t": return "\t"
        case "r": return "\r"
        case "b": return "\u{8}"
        case "f": return "\u{c}"
        case "v": return "\u{b}"
        case "\n": return ""
        case "0" where !isDigit(peek()): return "\0"
        case "0"..."9": throw Stop.syntax("octal escapes are not allowed")
        case "x": return try unit(2)
        case "u":
            if peek() == "{" {
                let start = i + 1
                while let d = peek(), d != "}" { _ = d; i += 1 }
                guard i < s.count, let v = UInt32(text(start, i), radix: 16), let u = Unicode.Scalar(v) else { throw Stop.syntax("bad escape") }
                i += 1
                return String(Character(u))
            }
            return try unit(4)
        default: return String(Character(c))
        }
    }

    private mutating func unit(_ n: Int) throws -> String {
        func read(_ at: Int) -> UInt16? { at + n <= s.count ? UInt16(text(at, at + n), radix: 16) : nil }
        guard let first = read(i) else { throw Stop.syntax("bad escape") }
        i += n
        if n == 4, (0xD800..<0xDC00).contains(first), peek() == "\\", peek(1) == "u", let second = read(i + 2) {
            i += 6
            return String(decoding: [first, second], as: UTF16.self)
        }
        return String(decoding: [first], as: UTF16.self)
    }

    private mutating func quoted(_ mark: Unicode.Scalar) throws -> String {
        i += 1
        var out = ""
        while let c = peek(), c != "\n" {
            i += 1
            if c == mark { return out }
            if c == "\\" { out += try escape() } else { out.unicodeScalars.append(c) }
        }
        throw Stop.syntax("text is not closed")
    }

    /// The fixed pieces of a template, and the source of each ${...} between them. Starts after the opening backtick.
    private mutating func template() throws -> ([String], [String]) {
        var texts = [""], holes: [String] = []
        while let c = peek() {
            i += 1
            if c == "`" { return (texts, holes) }
            if c == "\\" { texts[texts.count - 1] += try escape() }
            else if c == "$", peek() == "{" {
                i += 1
                let start = i
                var open = 1
                while open > 0 {
                    guard let d = peek() else { throw Stop.syntax("template is not closed") }
                    if d == "\"" || d == "'" { _ = try quoted(d); continue }
                    i += 1
                    if d == "`" { _ = try template() } else if d == "{" { open += 1 } else if d == "}" { open -= 1 }
                }
                holes.append(text(start, i - 1))
                texts.append("")
            } else { texts[texts.count - 1].unicodeScalars.append(c) }
        }
        throw Stop.syntax("template is not closed")
    }
}

private extension String {
    func trimmingSuffix(_ end: String) -> String { hasSuffix(end) ? String(dropLast(end.count)) : self }
}

// MARK: - Parsing

final class FunctionNode {
    let params: [Node], body: [Node], isArrow: Bool
    init(params: [Node], body: [Node], isArrow: Bool) { self.params = params; self.body = body; self.isArrow = isArrow }
    private(set) lazy var vars = Node.varNames(body)
}

/// What was learned about one loop in the script: whether the fast lane can take it.
final class LoopNote { var slow = false, losses = 0, short = 0, turns = -1 }

extension Node {
    /// The names a destructuring target declares.
    func names(into out: inout [Symbol]) {
        switch self {
        case .name(let n): out.append(n)
        case .array(let list): for n in list { n.names(into: &out) }
        case .object(let pairs): for p in pairs { p.value.names(into: &out) }
        case .assign(_, let target, _): target.names(into: &out)
        case .spread(let rest): rest.names(into: &out)
        default: break
        }
    }
    /// Every `var` in these statements, nested blocks included. JavaScript declares them all before the first line runs.
    static func varNames(_ nodes: [Node]) -> [Symbol] {
        var out: [Symbol] = []
        func walk(_ node: Node?) {
            switch node {
            case .declare(let kind, let list): if kind == "var" { for d in list { d.target.names(into: &out) } }
            case .block(let list): list.forEach(walk)
            case .branch(_, let a, let b): walk(a); walk(b)
            case .loop(let first, _, _, let body, _): walk(first); walk(body)
            case .repeatWhile(let body, _, _): walk(body)
            case .each(let kind, let target, _, let body, _): if kind == "var" { target.names(into: &out) }; walk(body)
            case .attempt(let body, _, let handler, let finally): walk(body); walk(handler); walk(finally)
            default: break
            }
        }
        nodes.forEach(walk)
        return out
    }
}

indirect enum Node {
    // Expressions. Array and object literals double as patterns, with a plain `assign` for a default.
    case literal(Value), name(Symbol), template([String], [Node]), array([Node]), object([(key: Node?, value: Node)])
    case spread(Node), function(FunctionNode), unary(String, Node), update(String, prefix: Bool, Node)
    case binary(Op, Node, Node), assign(Op?, Node, Node)   // no Op is a plain =
    case choice(Node, Node, Node), sequence(Node, Node)
    case member(Node, Node, optional: Bool), call(Node, [Node], optional: Bool), chain(Node), construct(Node, [Node])
    // Statements
    case empty, expression(Node), declare(String, [(target: Node, value: Node?)]), define(Symbol, FunctionNode), block([Node])
    case branch(Node, Node, Node?), loop(Node?, Node?, Node?, Node, LoopNote), repeatWhile(Node, Node, LoopNote), each(String, Node, Node, Node, keys: Bool)
    case returns(Node?), throwing(Node), attempt(Node, Node?, Node?, Node?), breaks, continues
}

private struct Parser {
    private let tokens: [(token: Token, newline: Bool)]
    private let symbols: Symbols
    private var i = 0, depth: Int, inFunction = false, inLoop = false

    private static let reserved: Set<String> = [
        "break", "case", "catch", "class", "const", "continue", "debugger", "default", "delete", "do", "else", "enum", "export", "extends",
        "false", "finally", "for", "function", "if", "import", "in", "instanceof", "new", "null", "return", "super", "switch", "this",
        "throw", "true", "try", "typeof", "var", "void", "while", "with", "let", "yield", "await", "async", "static"]
    private static let ranks: [String: Int] = [
        "??": 1, "||": 2, "&&": 3, "|": 4, "^": 5, "&": 6, "==": 7, "!=": 7, "===": 7, "!==": 7, "<": 8, ">": 8, "<=": 8, ">=": 8, "in": 8,
        "<<": 9, ">>": 9, ">>>": 9, "+": 10, "-": 10, "*": 11, "/": 11, "%": 11, "**": 12]
    private static let assigns: Set<String> = ["=", "+=", "-=", "*=", "/=", "%=", "**=", "<<=", ">>=", ">>>=", "&=", "|=", "^=", "&&=", "||=", "??="]

    init(_ source: String, _ symbols: Symbols, depth: Int = 0) throws {
        self.symbols = symbols
        guard source.utf8.count <= 20_000 else { throw Stop.limit }
        tokens = try Reader.all(source)
        self.depth = depth
    }

    mutating func program() throws -> [Node] {
        var out: [Node] = []
        while token != .end { out.append(try statement()) }
        return out
    }

    // Small helpers
    private var token: Token { tokens[i].token }
    private func isOp(_ s: String, _ n: Int = 0) -> Bool { i + n < tokens.count && tokens[i + n].token == .op(s) }
    private func isWord(_ s: String, _ n: Int = 0) -> Bool { i + n < tokens.count && tokens[i + n].token == .name(s) }
    private mutating func take(_ s: String) -> Bool { if isOp(s) { i += 1; return true }; return false }
    private mutating func takeWord(_ s: String) -> Bool { if isWord(s) { i += 1; return true }; return false }
    private mutating func need(_ s: String) throws { guard take(s) else { throw unexpected() } }
    private func unexpected() -> Stop {
        switch token {
        case .end: .syntax("unexpected end")
        case .op(let s), .name(let s): .syntax("unexpected \(s)")
        default: .syntax("unexpected value")
        }
    }
    private mutating func deeper<T>(_ work: (inout Parser) throws -> T) throws -> T {
        depth += 1
        defer { depth -= 1 }
        guard depth < 400 else { throw Stop.limit }
        return try work(&self)
    }
    private mutating func identifier() throws -> String {
        guard case .name(let s) = token, !Self.reserved.contains(s) else { throw unexpected() }
        i += 1
        return s
    }
    private mutating func endStatement() throws {
        if take(";") || token == .end || isOp("}") || tokens[i].newline { return }
        throw unexpected()
    }

    // Statements
    private mutating func statement() throws -> Node { try deeper { try $0.plainStatement() } }

    private mutating func plainStatement() throws -> Node {
        if isOp("{") { return .block(try block()) }
        if take(";") { return .empty }
        guard case .name(let word) = token else { return try expressionStatement() }
        switch word {
        case "let", "const", "var":
            let d = try declaration()
            try endStatement()
            return d
        case "function":
            i += 1
            let name = try identifier()
            return .define(symbols(name), try functionRest())
        case "if":
            i += 1
            let test = try parens(), yes = try statement()
            return .branch(test, yes, takeWord("else") ? try statement() : nil)
        case "while":
            i += 1
            let test = try parens()
            return .loop(nil, test, nil, try loopBody(), LoopNote())
        case "do":
            i += 1
            let body = try loopBody()
            guard takeWord("while") else { throw unexpected() }
            let test = try parens()
            _ = take(";")
            return .repeatWhile(body, test, LoopNote())
        case "for": i += 1; return try forLoop()
        case "return":
            guard inFunction else { throw unexpected() }
            i += 1
            let bare = tokens[i].newline || isOp(";") || isOp("}") || token == .end
            let value = bare ? nil : try expression()
            try endStatement()
            return .returns(value)
        case "break", "continue":
            guard inLoop else { throw unexpected() }
            i += 1
            try endStatement()
            return word == "break" ? .breaks : .continues
        case "throw":
            i += 1
            guard !tokens[i].newline else { throw unexpected() }
            let value = try expression()
            try endStatement()
            return .throwing(value)
        case "try":
            i += 1
            let body = Node.block(try block())
            var name: Node?, handler: Node?, last: Node?
            if takeWord("catch") {
                if take("(") { name = try target(); try need(")") }
                handler = .block(try block())
            }
            if takeWord("finally") { last = .block(try block()) }
            guard handler != nil || last != nil else { throw unexpected() }
            return .attempt(body, name, handler, last)
        case "class", "switch", "import", "export", "async", "with", "debugger": throw Stop.unsupported(word)
        default: return try expressionStatement()
        }
    }

    private mutating func expressionStatement() throws -> Node {
        let e = try expression()
        try endStatement()
        return .expression(e)
    }
    private mutating func block() throws -> [Node] {
        try need("{")
        var out: [Node] = []
        while !take("}") { out.append(try statement()) }
        return out
    }
    private mutating func parens() throws -> Node {
        try need("(")
        let e = try expression()
        try need(")")
        return e
    }
    private mutating func loopBody() throws -> Node {
        let was = inLoop
        inLoop = true
        defer { inLoop = was }
        return try statement()
    }
    private mutating func target() throws -> Node {
        isOp("[") || isOp("{") ? try primary() : .name(symbols(try identifier()))
    }
    private mutating func declaration() throws -> Node {
        guard case .name(let kind) = token else { throw unexpected() }
        i += 1
        var list: [(target: Node, value: Node?)] = []
        repeat {
            let t = try target()
            if isWord("of") || isWord("in") { list.append((t, nil)); break }
            let value = take("=") ? try assignment() : nil
            var plain = false
            if case .name = t { plain = true }
            if value == nil, kind == "const" || !plain { throw Stop.syntax("missing value") }
            list.append((t, value))
        } while take(",")
        return .declare(kind, list)
    }
    private mutating func forLoop() throws -> Node {
        try need("(")
        var first: Node?
        if isWord("let") || isWord("const") || isWord("var") {
            let d = try declaration()
            if isWord("of") || isWord("in") {
                guard case .declare(let kind, let list) = d, list.count == 1 else { throw unexpected() }
                let keys = isWord("in")
                i += 1
                let source = try expression()
                try need(")")
                return .each(kind, list[0].target, source, try loopBody(), keys: keys)
            }
            first = d
        } else if !isOp(";") { first = .expression(try expression()) }
        try need(";")
        let test = isOp(";") ? nil : try expression()
        try need(";")
        let step = isOp(")") ? nil : try expression()
        try need(")")
        return .loop(first, test, step, try loopBody(), LoopNote())
    }

    /// Parameters and body, after `function` and its name.
    private mutating func functionRest() throws -> FunctionNode {
        let params = try parameters()
        return FunctionNode(params: params, body: try functionBody(), isArrow: false)
    }
    private mutating func parameters() throws -> [Node] {
        try need("(")
        var out: [Node] = []
        while !take(")") {
            if take("...") { out.append(.spread(try target())); try need(")"); break }
            let t = try target()
            out.append(take("=") ? .assign(nil, t, try assignment()) : t)
            if !isOp(")") { try need(",") }
        }
        return out
    }
    private mutating func functionBody() throws -> [Node] {
        let was = (inFunction, inLoop)
        (inFunction, inLoop) = (true, false)
        defer { (inFunction, inLoop) = was }
        return try block()
    }

    // Expressions
    private mutating func expression() throws -> Node {
        var e = try assignment()
        while take(",") { e = .sequence(e, try assignment()) }
        return e
    }

    private var arrowAhead: Bool {
        if case .name(let s) = token, !Self.reserved.contains(s) { return isOp("=>", 1) }
        guard isOp("(") else { return false }
        var open = 0, n = i
        while n < tokens.count {
            if case .op(let s) = tokens[n].token {
                if s == "(" || s == "[" || s == "{" { open += 1 }
                if s == ")" || s == "]" || s == "}" { open -= 1 }
            }
            if open == 0 { return n + 1 < tokens.count && tokens[n + 1].token == .op("=>") }
            n += 1
        }
        return false
    }

    private mutating func assignment() throws -> Node { try deeper { try $0.plainAssignment() } }

    private mutating func plainAssignment() throws -> Node {
        if arrowAhead {
            let params = isOp("(") ? try parameters() : [.name(symbols(try identifier()))]
            guard !tokens[i].newline else { throw unexpected() }
            try need("=>")
            let body = isOp("{") ? try functionBody() : [.returns(try assignment())]
            return .function(FunctionNode(params: params, body: body, isArrow: true))
        }
        let left = try binary(1)
        if take("?") {
            let yes = try assignment()
            try need(":")
            return .choice(left, yes, try assignment())
        }
        guard case .op(let op) = token, Self.assigns.contains(op) else { return left }
        switch left {
        case .name, .member: break
        case .array where op == "=", .object where op == "=": break
        default: throw Stop.syntax("cannot assign to that")
        }
        i += 1
        return .assign(op == "=" ? nil : Op(rawValue: String(op.dropLast())), left, try assignment())
    }

    private mutating func binary(_ least: Int) throws -> Node {
        var left = try unary()
        while true {
            let op: String
            switch token {
            case .op(let s): op = s
            case .name("in"): op = "in"
            case .name("instanceof"): throw Stop.unsupported("instanceof")
            default: return left
            }
            guard let rank = Self.ranks[op], rank >= least, let kind = Op(rawValue: op) else { return left }
            i += 1
            left = .binary(kind, left, try binary(op == "**" ? rank : rank + 1))
        }
    }

    private mutating func unary() throws -> Node { try deeper { try $0.plainUnary() } }

    private mutating func plainUnary() throws -> Node {
        let op: String
        switch token {
        case .op(let s) where ["-", "+", "!", "~", "++", "--"].contains(s): op = s
        case .name(let s) where ["typeof", "void", "delete"].contains(s): op = s
        default:
            let e = try chain()
            if isOp("++") || isOp("--"), !tokens[i].newline {
                guard case .op(let s) = token else { return e }
                i += 1
                return .update(s, prefix: false, try assignable(e))
            }
            return e
        }
        i += 1
        let e = try unary()
        if op == "++" || op == "--" { return .update(op, prefix: true, try assignable(e)) }
        if isOp("**") { throw Stop.syntax("put brackets around the part before **") }
        return .unary(op, e)
    }

    private func assignable(_ e: Node) throws -> Node {
        switch e { case .name, .member: e; default: throw Stop.syntax("cannot change that") }
    }

    private mutating func chain() throws -> Node {
        var e = try primary(), optional = false
        while true {
            if take(".") { e = .member(e, try propertyName(), optional: false) }
            else if take("?.") {
                optional = true
                if isOp("(") { e = .call(e, try arguments(), optional: true) }
                else if take("[") { e = .member(e, try expression(), optional: true); try need("]") }
                else { e = .member(e, try propertyName(), optional: true) }
            }
            else if take("[") { e = .member(e, try expression(), optional: false); try need("]") }
            else if isOp("(") { e = .call(e, try arguments(), optional: false) }
            else if case .template = token { throw Stop.unsupported("tagged templates") }
            else { return optional ? .chain(e) : e }
        }
    }
    private mutating func propertyName() throws -> Node {
        guard case .name(let s) = token else { throw unexpected() }
        i += 1
        return .literal(.string(s))
    }
    private mutating func arguments() throws -> [Node] {
        try need("(")
        return try list(until: ")")
    }
    private mutating func list(until end: String, holes: Bool = false) throws -> [Node] {
        var out: [Node] = []
        while !take(end) {
            if holes, take(",") { out.append(.empty); continue }
            out.append(take("...") ? .spread(try assignment()) : try assignment())
            if !isOp(end) { try need(",") }
        }
        return out
    }

    private mutating func primary() throws -> Node {
        let t = token
        switch t {
        case .number(let n): i += 1; return .literal(.number(n))
        case .string(let s): i += 1; return .literal(.string(s))
        case .template(let texts, let holes):
            i += 1
            return .template(texts, try holes.map { source in
                var p = try Parser(source, symbols, depth: depth + 1)
                let e = try p.expression()
                guard p.token == .end else { throw p.unexpected() }
                return e
            })
        case .op("("): return try parens()
        case .op("["): i += 1; return .array(try list(until: "]", holes: true))
        case .op("{"): i += 1; return try object()
        case .op("/"), .op("/="): throw Stop.unsupported("regular expressions")
        case .name(let s):
            switch s {
            case "true", "false": i += 1; return .literal(.bool(s == "true"))
            case "null": i += 1; return .literal(.null)
            case "this": i += 1; return .name(symbols("this"))
            case "function":
                i += 1
                var own: String?
                if !isOp("(") { own = try identifier() }
                let f = try functionRest()
                guard let own else { return .function(f) }
                // A named function expression can call itself: give it a scope of its own holding the name.
                let wrap = FunctionNode(params: [], body: [.define(symbols(own), f), .returns(.name(symbols(own)))], isArrow: true)
                return .call(.function(wrap), [], optional: false)
            case "new":
                i += 1
                var e = try primary()
                while true {
                    if take(".") { e = .member(e, try propertyName(), optional: false) } else { break }
                }
                return .construct(e, isOp("(") ? try arguments() : [])
            case "class", "async", "await", "yield", "super", "import": throw Stop.unsupported(s)
            default: return .name(symbols(try identifier()))
            }
        default: throw unexpected()
        }
    }

    private mutating func object() throws -> Node {
        var out: [(key: Node?, value: Node)] = []
        while !take("}") {
            if take("...") { out.append((nil, try assignment())) } else {
                let t = token
                i += 1
                var key: Node, short: String?
                switch t {
                case .name(let s): key = .literal(.string(s)); short = s
                case .string(let s): key = .literal(.string(s))
                case .number(let n): key = .literal(.string(jsNumber(n)))
                case .op("["): key = try assignment(); try need("]")
                default: i -= 1; throw unexpected()
                }
                if let s = short, s == "get" || s == "set", !isOp(":"), !isOp(","), !isOp("}"), !isOp("("), !isOp("=") { throw Stop.unsupported(s) }
                if take(":") { out.append((key, try assignment())) }
                else if isOp("(") { out.append((key, .function(try functionRest()))) }
                else if let s = short, !Self.reserved.contains(s) { out.append((key, take("=") ? .assign(nil, .name(symbols(s)), try assignment()) : .name(symbols(s)))) }
                else { throw unexpected() }
            }
            if !isOp("}") { try need(",") }
        }
        return .object(out)
    }
}

// MARK: - Numbers and text

/// A number written the way JavaScript writes it: shortest digits, exponents only past 21 digits or below a millionth.
func jsNumber(_ d: Double) -> String {
    if d.isNaN { return "NaN" }
    if d.isInfinite { return d < 0 ? "-Infinity" : "Infinity" }
    if d == 0 { return "0" }
    if d < 0 { return "-" + jsNumber(-d) }
    if d < 9e15, d == d.rounded(.down) { return String(Int(d)) }        // whole numbers are most of them
    let parts = "\(d)".split(separator: "e")
    let mantissa = parts[0].split(separator: ".")
    var digits = String(mantissa[0]) + (mantissa.count > 1 && mantissa[1] != "0" ? String(mantissa[1]) : "")
    var point = mantissa[0].count + (parts.count > 1 ? Int(parts[1])! : 0)   // the value is 0.digits × 10^point
    while digits.hasPrefix("0") { digits.removeFirst(); point -= 1 }
    while digits.hasSuffix("0") { digits.removeLast() }
    let k = digits.count
    if k <= point, point <= 21 { return digits + String(repeating: "0", count: point - k) }
    if point > 0, point <= 21 { return digits.prefix(point) + "." + digits.dropFirst(point) }
    if point > -6, point <= 0 { return "0." + String(repeating: "0", count: -point) + digits }
    let e = point - 1
    return digits.prefix(1) + (k > 1 ? "." + digits.dropFirst() : "") + "e" + (e < 0 ? "-" : "+") + String(abs(e))
}

/// toFixed rounds the exact value half up, which printf does not.
private func jsFixed(_ d: Double, _ places: Int) -> String {
    if d.isNaN || abs(d) >= 1e21 { return jsNumber(d) }
    var digits = Array(String(format: "%.\(places + 25)f", abs(d)).utf8.filter { $0 != 46 })
    let up = digits[digits.count - 25] >= 53
    digits.removeLast(25)
    if up {
        var n = digits.count - 1
        while n >= 0, digits[n] == 57 { digits[n] = 48; n -= 1 }
        if n >= 0 { digits[n] += 1 } else { digits.insert(49, at: 0) }
    }
    var s = String(decoding: digits, as: UTF8.self)
    if places > 0 { s.insert(".", at: s.index(s.endIndex, offsetBy: -places)) }
    return (d < 0 ? "-" : "") + s
}

private let jsSpaces = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}\u{b}\u{c}"))

private func jsParse(_ text: String) -> Double {
    let s = text.trimmingCharacters(in: jsSpaces)
    if s.isEmpty { return 0 }
    for (mark, base) in [("0x", 16), ("0b", 2), ("0o", 8)] where s.lowercased().hasPrefix(mark) {
        let rest = s.dropFirst(2)
        guard !rest.isEmpty else { return .nan }
        var v = 0.0
        for c in rest { guard let d = c.hexDigitValue, d < base else { return .nan }; v = v * Double(base) + Double(d) }
        return v
    }
    let p = floatPrefix(s)
    return p.length == s.count ? p.value : .nan
}

/// The number at the front of `s`, and how many characters it took. Zero characters means there is none.
private func floatPrefix(_ s: String) -> (value: Double, length: Int) {
    let c = Array(s)
    var i = 0, digits = 0
    func digit(_ n: Int) -> Bool { n < c.count && c[n].isASCII && c[n].isNumber }
    if i < c.count, c[i] == "+" || c[i] == "-" { i += 1 }
    if String(c[i...]).hasPrefix("Infinity") { return (c.first == "-" ? -.infinity : .infinity, i + 8) }
    while digit(i) { i += 1; digits += 1 }
    if i < c.count, c[i] == ".", digits > 0 || digit(i + 1) { i += 1; while digit(i) { i += 1; digits += 1 } }
    guard digits > 0 else { return (.nan, 0) }
    if i < c.count, c[i] == "e" || c[i] == "E" {
        let j = i + 1 < c.count && (c[i + 1] == "+" || c[i + 1] == "-") ? i + 2 : i + 1
        if digit(j) { i = j; while digit(i) { i += 1 } }
    }
    return (strtod(String(c[0..<i]), nil), i)
}

private func same(_ a: String, _ b: String) -> Bool { a.utf16.elementsEqual(b.utf16) }


// MARK: - Running

final class Machine {
    private enum Flow { case normal, returned(Value), broke, continued }

    private var budget: Int, depth = 0
    var last = Value.undefined
    /// Whether anyone will see `last` after the statement running now.
    var lastMatters = true
    /// Turns and calls the fast lane may make. They cost far less than a step here.
    var fuel: Int
    private(set) lazy var stack = FastStack()
    private(set) var math: Obj?, mathBuiltins: [String: Value] = [:]   // Math as it started, to notice a replaced function
    private var scopes: [Scope] = [], objects: [Obj] = []
    private var root: Scope!
    private let symbols = Symbols()
    private lazy var this = symbols("this")
    private static let longest = 100_000

    init(budget: Int) { self.budget = budget; fuel = budget.multipliedReportingOverflow(by: 100).overflow ? .max : budget * 100 }

    func run(_ source: String) -> Engine.Outcome {
        // Closures and the scopes they capture hold each other, so everything made during a run is emptied by hand after it.
        defer { for s in scopes { s.vars = .init() }; for o in objects { o.empty() }; last = .undefined }
        do {
            var parser = try Parser(source, symbols)
            let program = try parser.program()
            root = scope(nil, isFunction: true)
            addGlobals()
            let top = scope(root, isFunction: true)
            hoist(program, top)
            for n in Node.varNames(program) where top.vars[n] == nil { top.vars[n] = .init(value: .undefined) }
            var value = program.count   // statements before the last expression cannot set the answer
            while value > 0 { if case .expression = program[value - 1] { break }; value -= 1 }
            for (n, node) in program.enumerated() {
                lastMatters = n >= value - 1
                _ = try exec(node, top)
            }
            switch last {
            case .undefined: return .nothing
            case .object(let o) where o.kind == .function: return .nothing
            default: return .value(try show(last))
            }
        } catch Stop.thrown(let v) {
            return .failure((try? text(v)) ?? "error")
        } catch Stop.syntax(let s) {
            return .failure("SyntaxError: " + s)
        } catch Stop.unsupported(let s) {
            return .failure("not supported yet: " + s)
        } catch {
            return .failure("stopped: too much work")
        }
    }

    // Bookkeeping
    private func spend(_ n: Int = 1) throws { budget -= n; if budget < 0 { throw Stop.limit } }
    private func scope(_ parent: Scope?, isFunction: Bool = false) -> Scope {
        let s = Scope(parent, isFunction: isFunction)
        scopes.append(s)
        return s
    }
    private func make(_ kind: Obj.Kind) -> Obj { let o = Obj(kind); objects.append(o); return o }
    private func list(_ items: [Value]) throws -> Value {
        try spend(1 + items.count / 4)
        let o = make(.array)
        o.items = items
        return .object(o)
    }
    private func native(_ f: @escaping (Value, [Value]) throws -> Value) -> Obj { let o = make(.function); o.native = f; return o }
    private func string(_ s: String) throws -> Value { try spend(1 + s.utf8.count / 8); return .string(s) }
    private func fail(_ name: String, _ message: String) -> Stop {
        let o = make(.error)
        o["name"] = .string(name)
        o["message"] = .string(message)
        return .thrown(.object(o))
    }
    private func room(_ n: Double) throws -> Int {
        guard n >= 0, n <= Double(Self.longest) else { throw Stop.limit }
        try spend(Int(n) / 8)
        return Int(n)
    }

    // Conversions
    private func truthy(_ v: Value) -> Bool {
        switch v {
        case .undefined, .null: false
        case .bool(let b): b
        case .number(let n): !(n == 0 || n.isNaN)
        case .string(let s): !s.isEmpty
        case .object: true
        }
    }
    private func primitive(_ v: Value, number: Bool = true) throws -> Value {
        guard case .object(let o) = v else { return v }
        var own = 0
        for name in number ? ["valueOf", "toString"] : ["toString", "valueOf"] {
            if case .object(let f)? = o[name], f.kind == .function {
                own += 1
                let r = try call(.object(f), this: v, [])
                if case .object = r { continue }
                return r
            }
        }
        // Its own toString handed back an object: JavaScript refuses, it does not fall back to the usual text.
        if o["toString"] != nil, own > 0 { throw fail("TypeError", "cannot turn that into a value") }
        switch o.kind {
        case .array: return try string(join(o, ","))
        case .plain: return .string("[object Object]")
        case .error:
            let name = try text(o["name"] ?? .string("Error")), message = try text(o["message"] ?? .string(""))
            return .string(message.isEmpty ? name : name + ": " + message)
        case .function: throw Stop.unsupported("a function as text")
        }
    }
    private func number(_ v: Value) throws -> Double {
        switch v {
        case .undefined: .nan
        case .null: 0
        case .bool(let b): b ? 1 : 0
        case .number(let n): n
        case .string(let s): jsParse(s)
        case .object: try number(primitive(v))
        }
    }
    private func text(_ v: Value) throws -> String {
        switch v {
        case .undefined: "undefined"
        case .null: "null"
        case .bool(let b): b ? "true" : "false"
        case .number(let n): jsNumber(n)
        case .string(let s): s
        case .object: try text(primitive(v, number: false))
        }
    }
    private func join(_ o: Obj, _ gap: String) throws -> String {
        depth += 1
        defer { depth -= 1 }
        guard depth < 1200 else { throw Stop.limit }
        var out = ""
        for (n, v) in o.items.enumerated() {
            if n > 0 { out += gap }
            if !v.isNullish { out += try text(v) }
            try spend(1 + gap.utf8.count / 8)
            guard out.utf8.count <= Self.longest * 3 else { throw Stop.limit }
        }
        try spend(out.utf8.count / 8)
        return out
    }
    private func integer(_ v: Value?, _ fallback: Double = 0) throws -> Double {
        guard let v, case let n = try number(v), !isUndefined(v) else { return fallback }
        return n.isNaN ? 0 : n.rounded(.towardZero)
    }
    private func isUndefined(_ v: Value) -> Bool { if case .undefined = v { return true }; return false }

    /// The value as the address bar shows it.
    private func show(_ v: Value, nested: Bool = false, level: Int = 0) throws -> String {
        try spend()
        switch v {
        case .string(let s): return nested ? quote(s) : s
        case .object(let o):
            guard level < 20 else { throw Stop.limit }
            switch o.kind {
            case .array: return "[" + (try o.items.map { try show($0, nested: true, level: level + 1) }).joined(separator: ", ") + "]"
            case .plain: return "{" + (try o.keys.map { $0 + ": " + (try show(o[$0]!, nested: true, level: level + 1)) }).joined(separator: ", ") + "}"
            case .function: return "function"
            case .error: return try text(v)
            }
        default: return try text(v)
        }
    }
    private func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{8}": out += "\\b"
            case "\u{c}": out += "\\f"
            default: if u.value < 32 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }
    private func json(_ v: Value, _ indent: String, _ pad: String = "", level: Int = 0) throws -> String? {
        try spend()
        guard level < 100 else { throw fail("TypeError", "too deep, or it contains itself") }
        switch v {
        case .undefined: return nil
        case .number(let n): return n.isFinite ? jsNumber(n) : "null"
        case .string(let s): try spend(s.utf8.count / 8); return quote(s)
        case .object(let o):
            if o.kind == .function { return nil }
            if case .object(let f)? = o["toJSON"], f.kind == .function { throw Stop.unsupported("toJSON") }
            let inner = pad + indent
            var parts: [String] = []
            if o.kind == .array { parts = try o.items.map { try json($0, indent, inner, level: level + 1) ?? "null" } }
            else if o.kind == .plain {
                for k in o.keys { if let s = try json(o[k]!, indent, inner, level: level + 1) { parts.append(quote(k) + (indent.isEmpty ? ":" : ": ") + s) } }
            }
            let (open, close) = o.kind == .array ? ("[", "]") : ("{", "}")
            if parts.isEmpty { return open + close }
            return indent.isEmpty ? open + parts.joined(separator: ",") + close
                : open + "\n" + inner + parts.joined(separator: ",\n" + inner) + "\n" + pad + close
        default: return try text(v)
        }
    }

    // Names
    @inline(__always) private func find(_ name: Symbol, _ from: Scope) -> Scope? {
        var s: Scope? = from
        while let here = s { if here.vars[name] != nil { return here }; s = here.parent }
        return nil
    }
    private func declare(_ name: Symbol, _ value: Value, _ kind: String, _ scope: Scope) throws {
        var home = scope
        if kind == "var" { while !home.isFunction, let up = home.parent { home = up } }
        let lexical = kind == "let" || kind == "const"
        if let old = home.vars[name], !(old.dead && lexical), old.lexical || lexical {
            throw Stop.syntax("\(name.text) is already declared")
        }
        home.vars[name] = .init(value: value, constant: kind == "const", lexical: kind == "let" || kind == "const")
    }

    /// Puts `value` where `target` says. `kind` nil assigns; otherwise it declares new names.
    private func bind(_ target: Node, _ value: Value, _ kind: String?, _ scope: Scope) throws {
        try spend()
        switch target {
        case .name(let name):
            if let kind { return try declare(name, value, kind, scope) }
            guard let home = find(name, scope) else { root.vars[name] = .init(value: value); return }
            if home.vars[name]?.dead == true { throw tooSoon(name) }
            guard home.vars[name]?.constant == false else { throw fail("TypeError", "\(name.text) is a constant") }
            home.vars[name]?.value = value
        case .member(let base, let key, _):
            let b = try eval(base, scope)
            try set(b, try eval(key, scope), value)
        case .assign(.none, let inner, let fallback):
            try bind(inner, isUndefined(value) ? try eval(fallback, scope) : value, kind, scope)
        case .array(let targets):
            let items = try iterate(value)
            for (n, t) in targets.enumerated() {
                switch t {
                case .empty: continue
                case .spread(let rest): try bind(rest, try list(Array(items.dropFirst(n))), kind, scope)
                default: try bind(t, n < items.count ? items[n] : .undefined, kind, scope)
                }
            }
        case .object(let pairs):
            if value.isNullish { throw fail("TypeError", "cannot take apart \(try text(value))") }
            var taken: Set<String> = []
            for (key, t) in pairs {
                if let key {
                    let k = try text(eval(key, scope))
                    taken.insert(k)
                    try bind(t, try get(value, .string(k)), kind, scope)
                } else {
                    let rest = make(.plain)
                    if case .object(let o) = value { for k in o.keys where !taken.contains(k) { rest[k] = try get(value, .string(k)) } }
                    try bind(t, .object(rest), kind, scope)
                }
            }
        default: throw Stop.syntax("cannot assign to that")
        }
    }
    private func iterate(_ v: Value) throws -> [Value] {
        switch v {
        case .object(let o) where o.kind == .array: try spend(o.items.count / 4); return o.items
        case .string(let s): try spend(s.utf8.count / 4); return s.unicodeScalars.map { .string(String(Character($0))) }
        default: throw fail("TypeError", "\(try show(v)) is not iterable")
        }
    }

    // Properties
    private func index(_ key: Value) throws -> Int? {
        switch key {
        case .number(let n): return n >= 0 && n < 4_294_967_295 && n == n.rounded() ? Int(n) : nil
        case .string(let s): return UInt32(s).flatMap { String($0) == s ? Int($0) : nil }
        default: return nil
        }
    }
    private static let arrayMethods: Set<String> = [
        "push", "pop", "shift", "unshift", "slice", "splice", "concat", "join", "reverse", "indexOf", "lastIndexOf", "includes", "map", "filter",
        "reduce", "reduceRight", "forEach", "find", "findIndex", "findLast", "some", "every", "sort", "flat", "flatMap", "fill", "at", "toString"]
    private static let stringMethods: Set<String> = [
        "charAt", "charCodeAt", "codePointAt", "indexOf", "lastIndexOf", "includes", "startsWith", "endsWith", "slice", "substring", "toUpperCase",
        "toLowerCase", "trim", "trimStart", "trimEnd", "split", "repeat", "padStart", "padEnd", "replace", "replaceAll", "at", "concat", "toString"]
    /// Real JavaScript that is not written yet. Asking for one is an error, never a silent undefined.
    private static let missing: Set<String> = [
        "copyWithin", "entries", "keys", "values", "toSorted", "toReversed", "toSpliced", "with", "findLastIndex", "match", "matchAll", "search",
        "normalize", "localeCompare", "substr", "toLocaleString", "toPrecision", "toExponential", "isWellFormed", "constructor", "prototype",
        "__proto__", "call", "apply", "bind", "name", "length", "isPrototypeOf", "propertyIsEnumerable", "toLocaleUpperCase", "toLocaleLowerCase", "stack"]

    private func hasMethod(_ base: Value, _ name: String) -> Bool {
        switch base {
        case .string: Self.stringMethods.contains(name)
        case .number: name == "toFixed" || name == "toString"
        case .bool: name == "toString"
        case .object(let o): o.kind == .array && Self.arrayMethods.contains(name) || ["hasOwnProperty", "toString", "valueOf"].contains(name)
        default: false
        }
    }

    private func get(_ base: Value, _ key: Value) throws -> Value {
        switch base {
        case .undefined, .null: throw fail("TypeError", "\(try text(base)) has no \(try text(key))")
        case .string(let s):
            if let n = try index(key) {
                try spend(s.utf8.count / 64)
                let u = s.utf16
                guard n < u.count else { return .undefined }
                return .string(String(decoding: [u[u.index(u.startIndex, offsetBy: n)]], as: UTF16.self))
            }
            if case .string("length") = key { try spend(s.utf8.count / 64); return .number(Double(s.utf16.count)) }
        case .object(let o):
            if o.kind == .array {
                if let n = try index(key) { return n < o.items.count ? o.items[n] : .undefined }
                if case .string("length") = key { return .number(Double(o.items.count)) }
            }
            if let v = o[try text(key)] { return v }
        default: break
        }
        let name = try text(key)
        if hasMethod(base, name) {
            return .object(native { [unowned self] this, args in try self.method(this, name, args) })
        }
        var plain = false
        if case .object(let o) = base, o.kind == .plain || o.kind == .error { plain = true }
        // On a plain object only the inherited names are missing; "name" or "length" there is simply not set.
        if Self.missing.contains(name), !plain || ["constructor", "__proto__", "isPrototypeOf", "propertyIsEnumerable", "toLocaleString"].contains(name) {
            throw Stop.unsupported(name)
        }
        return .undefined
    }

    private func set(_ base: Value, _ key: Value, _ value: Value) throws {
        guard case .object(let o) = base else {
            if base.isNullish { throw fail("TypeError", "\(try text(base)) has no \(try text(key))") }
            return
        }
        if o.kind == .array {
            if let n = try index(key) {
                if n >= o.items.count {
                    _ = try room(Double(n))
                    o.items += Array(repeating: .undefined, count: n - o.items.count + 1)
                }
                o.items[n] = value
                return
            }
            if case .string("length") = key {
                let n = try room(try number(value))
                if n < o.items.count { o.items.removeLast(o.items.count - n) } else { o.items += Array(repeating: .undefined, count: n - o.items.count) }
                return
            }
        }
        o[try text(key)] = value
    }

    // Expressions
    private func eval(_ node: Node, _ scope: Scope) throws -> Value {
        try spend()
        depth += 1
        defer { depth -= 1 }
        guard depth < 1200 else { throw Stop.limit }
        switch node {
        case .literal(let v): return v
        case .name(let name):
            guard let home = find(name, scope), let slot = home.vars[name] else {
                if name === this { return .undefined }
                throw fail("ReferenceError", "\(name.text) is not defined")
            }
            if slot.dead { throw tooSoon(name) }
            return slot.value
        case .template(let texts, let holes):
            var out = texts[0]
            for (n, hole) in holes.enumerated() {
                out += try text(eval(hole, scope)) + texts[n + 1]
                guard out.utf8.count <= Self.longest * 3 else { throw Stop.limit }
            }
            return try string(out)
        case .array(let nodes): return try list(try values(nodes, scope))
        case .object(let pairs):
            let o = make(.plain)
            o.reserve(pairs.count)
            for (key, value) in pairs {
                if let key {
                    let k = try text(eval(key, scope))
                    o[k] = try eval(value, scope)
                } else {
                    let from = try eval(value, scope)
                    if case .object(let src) = from { for k in src.keys { try spend(); o[k] = try get(from, .string(k)) } }
                    else if case .string = from { throw Stop.unsupported("spreading text into an object") }
                }
            }
            return .object(o)
        case .function(let f): return function(f, scope)
        case .unary(let op, let e): return try unary(op, e, scope)
        case .update(let op, let prefix, let target):
            let place = try settle(target, scope)
            let old = try number(eval(place, scope)), new = op == "++" ? old + 1 : old - 1
            try bind(place, .number(new), nil, scope)
            return .number(prefix ? new : old)
        case .binary(let op, let a, let b):
            let left = try eval(a, scope)
            switch op {
            case .and: return truthy(left) ? try eval(b, scope) : left
            case .or: return truthy(left) ? left : try eval(b, scope)
            case .orElse: return left.isNullish ? try eval(b, scope) : left
            default: return try operate(op, left, try eval(b, scope))
            }
        case .assign(.none, let target, let e):
            let place = try settle(target, scope), v = try eval(e, scope)
            try bind(place, v, nil, scope)
            return v
        case .assign(.some(let op), let target, let e):
            let place = try settle(target, scope), old = try eval(place, scope), new: Value
            switch op {
            case .and: if !truthy(old) { return old }; new = try eval(e, scope)
            case .or: if truthy(old) { return old }; new = try eval(e, scope)
            case .orElse: if !old.isNullish { return old }; new = try eval(e, scope)
            default: new = try operate(op, old, try eval(e, scope))
            }
            try bind(place, new, nil, scope)
            return new
        case .choice(let test, let yes, let no): return try eval(truthy(try eval(test, scope)) ? yes : no, scope)
        case .sequence(let a, let b): _ = try eval(a, scope); return try eval(b, scope)
        case .chain(let e): do { return try eval(e, scope) } catch Stop.short { return .undefined }
        case .member(let base, let key, let optional):
            let b = try eval(base, scope)
            if optional, b.isNullish { throw Stop.short }
            return try get(b, try eval(key, scope))
        case .call(let callee, let args, let optional):
            if case .member(let base, let key, let maybe) = callee {
                let this = try eval(base, scope)
                if maybe, this.isNullish { throw Stop.short }
                let k = try eval(key, scope)
                // A built-in method is called directly, without making a function object for it first.
                if case .string(let name) = k, hasMethod(this, name), !owns(this, name) { return try method(this, name, try values(args, scope)) }
                let f = try get(this, k)
                if optional, f.isNullish { throw Stop.short }
                return try call(f, this: this, try values(args, scope), name: try text(k))
            }
            let f = try eval(callee, scope)
            if optional, f.isNullish { throw Stop.short }
            var name = "that"
            if case .name(let n) = callee { name = n.text }
            return try call(f, this: .undefined, try values(args, scope), name: name)
        case .construct(let callee, let args):
            let f = try eval(callee, scope), given = try values(args, scope)
            guard case .object(let o) = f, o.kind == .function, o.code?.isArrow != true else { throw fail("TypeError", "that is not a constructor") }
            if o.code == nil {
                guard o["constructs"] != nil else { throw Stop.unsupported("new on that") }
                return try call(f, this: .undefined, given)
            }
            let this = Value.object(make(.plain)), made = try call(f, this: this, given)
            if case .object = made { return made }
            return this
        default: throw Stop.syntax("unexpected ...")
        }
    }

    private func owns(_ v: Value, _ name: String) -> Bool { if case .object(let o) = v { return o[name] != nil }; return false }

    /// Works out the object and key of `a.b[c]` once, so `a[i++] += 1` does not run `i++` twice.
    private func settle(_ target: Node, _ scope: Scope) throws -> Node {
        guard case .member(let base, let key, _) = target else { return target }
        let b = try eval(base, scope), k = try eval(key, scope)
        if case .object = k { return .member(.literal(b), .literal(.string(try text(k))), optional: false) }
        return .member(.literal(b), .literal(k), optional: false)
    }
    private func values(_ nodes: [Node], _ scope: Scope) throws -> [Value] {
        var out: [Value] = []
        for n in nodes {
            switch n {
            case .empty: out.append(.undefined)
            case .spread(let e): out += try iterate(eval(e, scope))
            default: out.append(try eval(n, scope))
            }
        }
        return out
    }
    private func function(_ code: FunctionNode, _ scope: Scope) -> Value {
        let o = make(.function)
        o.code = code
        o.scope = scope
        return .object(o)
    }

    private func unary(_ op: String, _ e: Node, _ scope: Scope) throws -> Value {
        if op == "typeof" {
            if case .name(let n) = e, find(n, scope) == nil { return .string("undefined") }
            switch try eval(e, scope) {
            case .undefined: return .string("undefined")
            case .null: return .string("object")
            case .bool: return .string("boolean")
            case .number: return .string("number")
            case .string: return .string("string")
            case .object(let o): return .string(o.kind == .function ? "function" : "object")
            }
        }
        if op == "delete" {
            guard case .member(let base, let key, _) = e else { throw Stop.unsupported("delete on a name") }
            guard case .object(let o) = try eval(base, scope) else { return .bool(true) }
            let k = try eval(key, scope)
            if o.kind == .array { throw Stop.unsupported("delete on a list") }
            o[try text(k)] = nil
            return .bool(true)
        }
        let v = try eval(e, scope)
        switch op {
        case "-": return .number(-(try number(v)))
        case "+": return .number(try number(v))
        case "!": return .bool(!truthy(v))
        case "~": return .number(Double(~jsInt32(try number(v))))
        default: return .undefined   // void
        }
    }

    /// `text += more` as a statement: what to add and where, so that it can be done without copying the text there already.
    /// Nil when it is anything else, with nothing done.
    private func growth(_ e: Node, _ scope: Scope) throws -> (Symbol, Scope, String)? {
        guard case .assign(.some(.add), .name(let name), let added) = e, let home = find(name, scope), let slot = home.vars[name],
              !slot.dead, !slot.constant, case .string(let before) = slot.value else { return nil }
        let more = try text(primitive(eval(added, scope)))
        try spend(2 + more.utf8.count / 8)
        guard before.utf8.count + more.utf8.count <= Self.longest * 3 else { throw Stop.limit }
        if case .string(let now)? = home.vars[name]?.value, now == before {} else { home.vars[name]?.value = .string(before) }   // working out what to add changed it
        return (name, home, more)
    }

    private func operate(_ op: Op, _ a: Value, _ b: Value) throws -> Value {
        if case .number(let m) = a, case .number(let n) = b {   // nearly always, so it goes first
            switch op {
            case .add: return .number(m + n)
            case .minus: return .number(m - n)
            case .times: return .number(m * n)
            case .over: return .number(m / n)
            case .less: return .bool(m < n)
            case .more: return .bool(m > n)
            case .lessEqual: return .bool(m <= n)
            case .moreEqual: return .bool(m >= n)
            case .same, .equal: return .bool(m == n)
            case .notSame, .notEqual: return .bool(m != n)
            default: break
            }
        }
        switch op {
        case .add:
            let x = try primitive(a), y = try primitive(b)
            if case .number(let m) = x, case .number(let n) = y { return .number(m + n) }
            var joins = false
            if case .string = x { joins = true }
            if case .string = y { joins = true }
            guard joins else { return .number(try number(x) + number(y)) }
            let s = try text(x), t = try text(y)
            guard s.utf8.count + t.utf8.count <= Self.longest * 3 else { throw Stop.limit }
            return try string(s + t)
        case .same: return .bool(strict(a, b))
        case .notSame: return .bool(!strict(a, b))
        case .equal: return .bool(try loose(a, b))
        case .notEqual: return .bool(!(try loose(a, b)))
        case .less, .more, .lessEqual, .moreEqual:
            let x = try primitive(a), y = try primitive(b)
            if case .string(let s) = x, case .string(let t) = y {
                try spend(min(s.utf8.count, t.utf8.count) / 16)
                switch op {
                case .less: return .bool(s.utf16.lexicographicallyPrecedes(t.utf16))
                case .more: return .bool(t.utf16.lexicographicallyPrecedes(s.utf16))
                case .lessEqual: return .bool(!t.utf16.lexicographicallyPrecedes(s.utf16))
                default: return .bool(!s.utf16.lexicographicallyPrecedes(t.utf16))
                }
            }
            let m = try number(x), n = try number(y)
            return .bool(op == .less ? m < n : op == .more ? m > n : op == .lessEqual ? m <= n : m >= n)
        case .within:
            guard case .object(let o) = b else { throw fail("TypeError", "in needs an object") }
            if o.kind == .array, let n = try index(a) { return .bool(n < o.items.count) }
            return .bool(o[try text(a)] != nil)
        default: break
        }
        let m = try number(a), n = try number(b)
        switch op {
        case .minus: return .number(m - n)
        case .times: return .number(m * n)
        case .over: return .number(m / n)
        case .rest: return .number(jsRemainder(m, n))
        case .power: return .number(jsPower(m, n))
        case .bitAnd: return .number(Double(jsInt32(m) & jsInt32(n)))
        case .bitOr: return .number(Double(jsInt32(m) | jsInt32(n)))
        case .bitXor: return .number(Double(jsInt32(m) ^ jsInt32(n)))
        case .left: return .number(Double(jsInt32(m) << (jsInt32(n) & 31)))
        case .right: return .number(Double(jsInt32(m) >> (jsInt32(n) & 31)))
        case .rightZero: return .number(Double(UInt32(bitPattern: jsInt32(m)) >> UInt32(jsInt32(n) & 31)))
        default: throw Stop.syntax("unexpected \(op.rawValue)")
        }
    }

    private func strict(_ a: Value, _ b: Value) -> Bool {
        switch (a, b) {
        case (.undefined, .undefined), (.null, .null): true
        case (.bool(let x), .bool(let y)): x == y
        case (.number(let x), .number(let y)): x == y
        case (.string(let x), .string(let y)): same(x, y)
        case (.object(let x), .object(let y)): x === y
        default: false
        }
    }
    private func loose(_ a: Value, _ b: Value) throws -> Bool {
        if a.isNullish || b.isNullish { return a.isNullish && b.isNullish }
        switch (a, b) {
        case (.object, .object), (.string, .string): return strict(a, b)
        case (.object, _): return try loose(primitive(a), b)
        case (_, .object): return try loose(a, primitive(b))
        default: return try number(a) == number(b)
        }
    }

    private func call(_ f: Value, this: Value, _ args: [Value], name: String = "that") throws -> Value {
        guard case .object(let o) = f, o.kind == .function else { throw fail("TypeError", "\(name) is not a function") }
        try spend()
        if let run = o.native { return try run(this, args) }
        guard let code = o.code else { return .undefined }
        if let v = try fastCall(o, code, args) { return v }
        depth += 1
        let kept = last, mattered = lastMatters
        lastMatters = false
        defer { depth -= 1; last = kept; lastMatters = mattered }
        let inner = scope(o.scope, isFunction: true)
        if !code.isArrow { inner.vars[self.this] = .init(value: this) }
        for (n, p) in code.params.enumerated() {
            if case .spread(let rest) = p { try bind(rest, try list(Array(args.dropFirst(n))), "param", inner) }
            else { try bind(p, n < args.count ? args[n] : .undefined, "param", inner) }
        }
        for n in code.vars where inner.vars[n] == nil { inner.vars[n] = .init(value: .undefined) }
        if case .returned(let v) = try block(code.body, inner) { return v }
        return .undefined
    }

    // Statements
    /// Functions work from the first line of their block; let and const exist there too but cannot be touched yet.
    private func hoist(_ nodes: [Node], _ scope: Scope) {
        for node in nodes {
            switch node {
            case .define(let name, let f): scope.vars[name] = .init(value: function(f, scope))
            case .declare(let kind, let list) where kind != "var":
                var names: [Symbol] = []
                for d in list { d.target.names(into: &names) }
                for n in names where scope.vars[n] == nil { scope.vars[n] = .init(value: .undefined, constant: kind == "const", lexical: true, dead: true) }
            default: break
            }
        }
    }
    private func tooSoon(_ name: Symbol) -> Error { fail("ReferenceError", "\(name.text) is used before it is declared") }
    private func block(_ nodes: [Node], _ scope: Scope) throws -> Flow {
        hoist(nodes, scope)
        for n in nodes {
            let flow = try exec(n, scope)
            if case .normal = flow { continue }
            return flow
        }
        return .normal
    }

    private func exec(_ node: Node, _ scope: Scope) throws -> Flow {
        try spend()
        depth += 1
        defer { depth -= 1 }
        guard depth < 1200 else { throw Stop.limit }
        switch node {
        case .empty, .define: break
        case .expression(let e):
            if let (name, home, more) = try growth(e, scope) {
                last = .undefined      // it is holding the text from last time, and is about to be replaced
                last = home.vars.grow(name, by: more) ?? .undefined
            } else { last = try eval(e, scope) }
        case .declare(let kind, let list):
            for (target, value) in list {
                if value == nil, kind == "var", case .name(let n) = target, let home = find(n, scope), home !== root { continue }
                try bind(target, try value.map { try eval($0, scope) } ?? .undefined, kind, scope)
            }
        case .block(let nodes): return try block(nodes, self.scope(scope))
        case .branch(let test, let yes, let no):
            if truthy(try eval(test, scope)) { return try exec(yes, scope) }
            if let no { return try exec(no, scope) }
        case .loop(let first, let test, let step, let body, let note):
            var here = self.scope(scope), fresh = false
            if let first {
                _ = try exec(first, here)
                if case .declare("let", _) = first { fresh = true }
            }
            if try fastLoop(note, test: test, step: step, body: body, in: here) { return .normal }
            while try test.map({ truthy(try eval($0, here)) }) ?? true {
                let flow = try exec(body, here)
                if case .broke = flow { break }
                if case .returned = flow { return flow }
                // Each turn gets its own copy of the loop's names, so a function made inside keeps the value it saw.
                if fresh { let next = self.scope(scope); next.vars = here.vars; here = next }
                if let step { _ = try eval(step, here) }
            }
        case .repeatWhile(let body, let test, let note):
            if try fastLoop(note, test: test, step: nil, body: body, bodyFirst: true, in: scope) { return .normal }
            repeat {
                let flow = try exec(body, scope)
                if case .broke = flow { return .normal }
                if case .returned = flow { return flow }
            } while truthy(try eval(test, scope))
        case .each(let kind, let target, let source, let body, let keys):
            let from = try eval(source, scope), items: [Value]
            if !keys { items = try iterate(from) }
            else if case .object(let o) = from { items = o.keys.map { .string($0) } }
            else if from.isNullish { items = [] }
            else { throw Stop.unsupported("for in over that") }
            for v in items {
                let here = self.scope(scope)
                if kind == "var", case .name(let n) = target, let home = find(n, scope), home !== root { home.vars[n]?.value = v }
                else { try bind(target, v, kind, here) }
                let flow = try exec(body, here)
                if case .broke = flow { break }
                if case .returned = flow { return flow }
            }
        case .returns(let e): return .returned(try e.map { try eval($0, scope) } ?? .undefined)
        case .throwing(let e): throw Stop.thrown(try eval(e, scope))
        case .attempt(let body, let name, let handler, let finally):
            var flow = Flow.normal, pending: Error?
            do { flow = try exec(body, scope) } catch Stop.thrown(let v) {
                pending = Stop.thrown(v)
                if let handler {
                    pending = nil
                    do {
                        let here = self.scope(scope)
                        if let name { try bind(name, v, "let", here) }
                        flow = try exec(handler, here)
                    } catch let again as Stop {
                        guard case .thrown = again else { throw again }
                        pending = again
                    }
                }
            }
            if let finally {
                let kept = last
                let end = try exec(finally, scope)
                if case .normal = end { last = kept } else { return end }
            }
            if let pending { throw pending }
            return flow
        case .breaks: return .broke
        case .continues: return .continued
        default: last = try eval(node, scope)
        }
        return .normal
    }

    // MARK: Built-in methods

    private func range(_ args: [Value], _ count: Int) throws -> Range<Int> {
        func place(_ v: Value?, _ fallback: Double) throws -> Int {
            let n = try integer(v, fallback)
            return Int(n < 0 ? max(0, Double(count) + n) : min(n, Double(count)))
        }
        let a = try place(args.first, 0), b = try place(args.count > 1 ? args[1] : nil, Double(count))
        return a..<max(a, b)
    }

    private func method(_ this: Value, _ name: String, _ args: [Value]) throws -> Value {
        switch this {
        case .string(let s): return try stringMethod(s, name, args)
        case .number(let n):
            if name == "toFixed" {
                let places = try integer(args.first)
                guard (0...100).contains(places) else { throw fail("RangeError", "toFixed takes 0 to 100") }
                return .string(jsFixed(n, Int(places)))
            }
            let base = try integer(args.first, 10)
            guard (2...36).contains(base) else { throw fail("RangeError", "toString takes 2 to 36") }
            if base == 10 || !n.isFinite { return .string(jsNumber(n)) }
            guard n == n.rounded(), abs(n) <= 9_007_199_254_740_992 else { throw Stop.unsupported("fractions in base \(Int(base))") }
            return .string(String(Int64(n), radix: Int(base)))
        case .object(let o):
            if name == "hasOwnProperty" {
                let k = args.first ?? .undefined
                if o.kind == .array, let n = try index(k) { return .bool(n < o.items.count) }
                return .bool(o[try text(k)] != nil)
            }
            if name == "valueOf" { return this }
            if name == "toString" { return .string(try text(o.kind == .array ? .string(try join(o, ",")) : this)) }
            return try arrayMethod(o, name, args)
        default: return .string(try text(this))
        }
    }

    private func arrayMethod(_ o: Obj, _ name: String, _ args: [Value]) throws -> Value {
        let items = o.items, me = Value.object(o)
        try spend(1 + items.count / 4)
        let f = args.first ?? .undefined
        func ask(_ n: Int) throws -> Value { try call(f, this: .undefined, [items[n], .number(Double(n)), me]) }
        func check() throws { guard case .object(let g) = f, g.kind == .function else { throw fail("TypeError", "\(name) needs a function") } }
        switch name {
        case "push": o.items += args; _ = try room(Double(o.items.count) / 8); return .number(Double(o.items.count))
        case "pop": return o.items.popLast() ?? .undefined
        case "shift": return o.items.isEmpty ? .undefined : o.items.removeFirst()
        case "unshift": o.items = args + items; return .number(Double(o.items.count))
        case "slice": return try list(Array(items[try range(args, items.count)]))
        case "splice":
            let start = try range([f], items.count).lowerBound
            let count = args.isEmpty ? 0 : args.count == 1 ? items.count - start : Int(max(0, min(try integer(args[1]), Double(items.count - start))))
            o.items.replaceSubrange(start..<(start + count), with: args.dropFirst(2))
            return try list(Array(items[start..<(start + count)]))
        case "concat":
            var out = items
            for a in args { if case .object(let b) = a, b.kind == .array { out += b.items } else { out.append(a) } }
            return try list(out)
        case "join": return try string(try join(o, isUndefined(f) ? "," : try text(f)))
        case "reverse": o.items.reverse(); return me
        case "indexOf", "lastIndexOf":
            guard args.count < 2 else { throw Stop.unsupported("a start for \(name)") }
            let n = name == "indexOf" ? items.firstIndex { strict($0, f) } : items.lastIndex { strict($0, f) }
            return .number(Double(n ?? -1))
        case "includes":
            guard args.count < 2 else { throw Stop.unsupported("a start for includes") }
            if case .number(let n) = f, n.isNaN { return .bool(items.contains { if case .number(let m) = $0 { return m.isNaN }; return false }) }
            return .bool(items.contains { strict($0, f) })
        case "at":
            let n = try integer(f), k = n < 0 ? n + Double(items.count) : n
            return k >= 0 && k < Double(items.count) ? items[Int(k)] : .undefined
        case "fill":
            for n in try range(Array(args.dropFirst()), items.count) { o.items[n] = f }
            return me
        case "map": try check(); return try list(try items.indices.map(ask))
        case "filter": try check(); return try list(try items.indices.filter { truthy(try ask($0)) }.map { items[$0] })
        case "forEach": try check(); for n in items.indices { _ = try ask(n) }; return .undefined
        case "find", "findLast":
            try check()
            for n in name == "find" ? Array(items.indices) : items.indices.reversed() where truthy(try ask(n)) { return items[n] }
            return .undefined
        case "findIndex": try check(); for n in items.indices where truthy(try ask(n)) { return .number(Double(n)) }; return .number(-1)
        case "some": try check(); for n in items.indices where truthy(try ask(n)) { return .bool(true) }; return .bool(false)
        case "every": try check(); for n in items.indices where !truthy(try ask(n)) { return .bool(false) }; return .bool(true)
        case "reduce", "reduceRight":
            try check()
            var order = name == "reduce" ? Array(items.indices) : items.indices.reversed()
            if args.count < 2, order.isEmpty { throw fail("TypeError", "\(name) of an empty list needs a first value") }
            var sum = args.count > 1 ? args[1] : items[order.removeFirst()]
            for n in order { sum = try call(f, this: .undefined, [sum, items[n], .number(Double(n)), me]) }
            return sum
        case "sort":
            let real = items.filter { !isUndefined($0) }
            var sorted: [Value]
            if isUndefined(f) {
                let keyed = try real.map { (try text($0), $0) }
                try spend(keyed.count * 4)
                sorted = keyed.sorted { $0.0.utf16.lexicographicallyPrecedes($1.0.utf16) }.map(\.1)
            } else {
                try check()
                sorted = try real.sorted { try number(call(f, this: .undefined, [$0, $1])) < 0 }
            }
            sorted += Array(repeating: .undefined, count: items.count - real.count)
            o.items = sorted
            return me
        case "flat", "flatMap":
            func flatten(_ list: [Value], _ level: Double) throws -> [Value] {
                try spend(list.count)
                return try list.flatMap { v -> [Value] in
                    if level >= 1, case .object(let b) = v, b.kind == .array { return try flatten(b.items, level - 1) }
                    return [v]
                }
            }
            if name == "flat" { return try list(try flatten(items, min(50, try integer(args.first, 1)))) }
            try check()
            return try list(try flatten(try items.indices.map(ask), 1))
        default: throw Stop.unsupported(name)
        }
    }

    private func stringMethod(_ s: String, _ name: String, _ args: [Value]) throws -> Value {
        try spend(1 + s.utf8.count / 8)
        let u = Array(s.utf16), first = args.first ?? .undefined
        func cut(_ r: Range<Int>) throws -> Value { try string(String(decoding: u[r], as: UTF16.self)) }
        func seek(_ what: [UInt16], from: Int = 0) throws -> Int? {
            guard from + what.count <= u.count else { return nil }
            try spend((u.count - from) / 8 + what.count / 8)
            return (from...(u.count - what.count)).first { u[$0..<($0 + what.count)].elementsEqual(what) }
        }
        func clamp(_ v: Value?, _ fallback: Double) throws -> Int { Int(max(0, min(try integer(v, fallback), Double(u.count)))) }
        switch name {
        case "toString": return .string(s)
        case "charAt": let n = try integer(first); return n >= 0 && n < Double(u.count) ? try cut(Int(n)..<(Int(n) + 1)) : .string("")
        case "at":
            let n = try integer(first), k = n < 0 ? n + Double(u.count) : n
            return k >= 0 && k < Double(u.count) ? try cut(Int(k)..<(Int(k) + 1)) : .undefined
        case "charCodeAt": let n = try integer(first); return .number(n >= 0 && n < Double(u.count) ? Double(u[Int(n)]) : .nan)
        case "codePointAt":
            let n = try integer(first)
            guard n >= 0, n < Double(u.count) else { return .undefined }
            let k = Int(n)
            if UTF16.isLeadSurrogate(u[k]), k + 1 < u.count, UTF16.isTrailSurrogate(u[k + 1]) {
                return .number(Double(0x10000 + (Int(u[k]) - 0xD800) << 10 + Int(u[k + 1]) - 0xDC00))
            }
            return .number(Double(u[k]))
        case "indexOf": return .number(Double(try seek(Array(try text(first).utf16), from: try clamp(args.count > 1 ? args[1] : nil, 0)) ?? -1))
        case "lastIndexOf":
            guard args.count < 2 else { throw Stop.unsupported("a start for lastIndexOf") }
            let w = Array(try text(first).utf16)
            guard w.count <= u.count else { return .number(-1) }
            return .number(Double((0...(u.count - w.count)).last { u[$0..<($0 + w.count)].elementsEqual(w) } ?? -1))
        case "includes": return .bool(try seek(Array(try text(first).utf16), from: try clamp(args.count > 1 ? args[1] : nil, 0)) != nil)
        case "startsWith": return .bool(u[try clamp(args.count > 1 ? args[1] : nil, 0)...].starts(with: Array(try text(first).utf16)))
        case "endsWith":
            let end = try clamp(args.count > 1 ? args[1] : nil, Double(u.count)), w = Array(try text(first).utf16)
            return .bool(w.count <= end && u[(end - w.count)..<end].elementsEqual(w))
        case "slice": return try cut(try range(args, u.count))
        case "substring":
            let a = try clamp(first, 0), b = try clamp(args.count > 1 ? args[1] : nil, Double(u.count))
            return try cut(min(a, b)..<max(a, b))
        case "toUpperCase": return try string(s.uppercased())
        case "toLowerCase": return try string(s.lowercased())
        case "trim", "trimStart", "trimEnd":
            var v = Substring(s).unicodeScalars
            if name != "trimEnd" { while let c = v.first, jsSpaces.contains(c) { v.removeFirst() } }
            if name != "trimStart" { while let c = v.last, jsSpaces.contains(c) { v.removeLast() } }
            return try string(String(v))
        case "split":
            var most = Int.max
            if args.count > 1, !isUndefined(args[1]) { most = Int(UInt32(bitPattern: jsInt32(try number(args[1])))) }
            if isUndefined(first) { return try list(most > 0 ? [.string(s)] : []) }
            let gap = Array(try text(first).utf16)
            var out: [Value] = [], start = 0
            if gap.isEmpty { try spend(u.count); out = u.map { .string(String(decoding: [$0], as: UTF16.self)) } } else {
                while let n = try seek(gap, from: start) { out.append(try cut(start..<n)); start = n + gap.count }
                out.append(try cut(start..<u.count))
            }
            return try list(Array(out.prefix(most)))
        case "repeat":
            let n = try integer(first)
            guard n >= 0, n.isFinite else { throw fail("RangeError", "repeat takes a count of 0 or more") }
            _ = try room(n * Double(max(1, u.count)))
            return .string(String(repeating: s, count: Int(n)))
        case "padStart", "padEnd":
            let width = try integer(first), fill = args.count > 1 && !isUndefined(args[1]) ? Array(try text(args[1]).utf16) : [32]
            guard width > Double(u.count), !fill.isEmpty else { return .string(s) }
            let pad = (0..<(try room(width) - u.count)).map { fill[$0 % fill.count] }
            return .string(String(decoding: name == "padStart" ? pad + u : u + pad, as: UTF16.self))
        case "replace", "replaceAll":
            let from = Array(try text(first).utf16), with = args.count > 1 ? args[1] : .undefined
            if case .object(let f) = with, f.kind == .function {} else if try text(with).contains("$") { throw Stop.unsupported("$ in a replacement") }
            guard !from.isEmpty || name == "replace" else { throw Stop.unsupported("replacing nothing everywhere") }
            var out: [UInt16] = [], start = 0
            while let n = try seek(from, from: start) {
                var new = with
                if case .object(let f) = with, f.kind == .function { new = try call(with, this: .undefined, [try cut(n..<(n + from.count)), .number(Double(n)), .string(s)]) }
                out += u[start..<n] + Array(try text(new).utf16)
                guard out.count <= Self.longest else { throw Stop.limit }
                start = n + from.count
                if name == "replace" { break }
            }
            return try string(String(decoding: out + u[start...], as: UTF16.self))
        case "concat": return try string(s + (try args.map { try text($0) }).joined())
        default: throw Stop.unsupported(name)
        }
    }

    // MARK: Globals

    /// Makes only the built-ins the script mentions, so a plain sum starts with none.
    private func addGlobals() {
        func global(_ name: String, _ v: Value) { if let s = symbols.known(name) { root.vars[s] = .init(value: v) } }
        func wants(_ names: String...) -> Bool { names.contains { symbols.known($0) != nil } }
        func add(_ o: Obj, _ name: String, _ f: @escaping ([Value]) throws -> Value) { o[name] = .object(native { _, args in try f(args) }) }
        func number(_ args: [Value], _ n: Int = 0) throws -> Double { n < args.count ? try self.number(args[n]) : .nan }

        global("undefined", .undefined); global("NaN", .number(.nan)); global("Infinity", .number(.infinity))

        if wants("Math") {
            let math = make(.plain)
            self.math = math
            for (name, v) in [("PI", Double.pi), ("E", M_E), ("LN2", M_LN2), ("LN10", M_LN10), ("LOG2E", M_LOG2E), ("LOG10E", M_LOG10E),
                              ("SQRT2", 2.0.squareRoot()), ("SQRT1_2", 0.5.squareRoot())] { math[name] = .number(v) }
            let single: [(String, (Double) -> Double)] = [
                ("abs", { abs($0) }), ("floor", { $0.rounded(.down) }), ("ceil", { $0.rounded(.up) }), ("trunc", { $0.rounded(.towardZero) }),
                ("sqrt", { $0.squareRoot() }), ("cbrt", cbrt), ("exp", exp), ("expm1", expm1), ("log", log), ("log2", log2), ("log10", log10),
                ("log1p", log1p), ("sin", sin), ("cos", cos), ("tan", tan), ("asin", asin), ("acos", acos), ("atan", atan), ("sinh", sinh),
                ("cosh", cosh), ("tanh", tanh), ("asinh", asinh), ("acosh", acosh), ("atanh", atanh), ("fround", { Double(Float($0)) }),
                ("sign", { $0 > 0 ? 1 : $0 < 0 ? -1 : $0 }), ("clz32", { Double(UInt32(bitPattern: jsInt32($0)).leadingZeroBitCount) }),
                ("round", jsRound)]
            for (name, f) in single { add(math, name) { .number(f(try number($0))) } }
            add(math, "pow") { a in .number(jsPower(try number(a), try number(a, 1))) }
            add(math, "atan2") { .number(atan2(try number($0), try number($0, 1))) }
            add(math, "hypot") { a in
                let n = try a.indices.map { try number(a, $0) }
                return .number(jsHypot(n))
            }
            add(math, "random") { _ in .number(.random(in: 0..<1)) }
            for (name, start) in [("max", -Double.infinity), ("min", Double.infinity)] {
                add(math, name) { [unowned self] a in
                    try self.spend(a.count)
                    var best = start
                    for n in a.indices {
                        let v = try number(a, n)
                        best = name == "max" ? jsMax(best, v) : jsMin(best, v)
                    }
                    return .number(best)
                }
            }
            for name in ["abs", "floor", "ceil", "trunc", "sqrt", "round", "max", "min", "atan2", "hypot", "pow", "sin", "cos", "tan", "asin", "acos", "atan", "exp", "log", "log2", "log10", "cbrt", "sinh", "cosh", "tanh", "expm1", "log1p", "sign"] { mathBuiltins[name] = math[name] }
            global("Math", .object(math))
        }

        if wants("Number", "parseFloat", "parseInt", "isNaN", "isFinite") {
            let num = native { [unowned self] _, a in .number(a.isEmpty ? 0 : try self.number(a[0])) }
            for (name, v) in [("MAX_SAFE_INTEGER", 9_007_199_254_740_991.0), ("MIN_SAFE_INTEGER", -9_007_199_254_740_991.0), ("EPSILON", Double.ulpOfOne),
                              ("MAX_VALUE", Double.greatestFiniteMagnitude), ("MIN_VALUE", Double.leastNonzeroMagnitude),
                              ("POSITIVE_INFINITY", Double.infinity), ("NEGATIVE_INFINITY", -Double.infinity), ("NaN", Double.nan)] { num[name] = .number(v) }
            let tests: [(String, (Double) -> Bool)] = [
                ("isInteger", { $0.isFinite && $0 == $0.rounded() }), ("isFinite", \.isFinite), ("isNaN", \.isNaN),
                ("isSafeInteger", { $0 == $0.rounded() && abs($0) <= 9_007_199_254_740_991 })]
            for (name, f) in tests { add(num, name) { if case .number(let n)? = $0.first { return .bool(f(n)) }; return .bool(false) } }
            global("isNaN", .object(native { _, a in .bool(try number(a).isNaN) }))
            global("isFinite", .object(native { _, a in .bool(try number(a).isFinite) }))

            let parseFloat = native { [unowned self] _, a in
                .number(floatPrefix(try self.text(a.first ?? .undefined).trimmingCharacters(in: jsSpaces)).value)
            }
            let parseInt = native { [unowned self] _, a in
                var s = Substring(try self.text(a.first ?? .undefined).trimmingCharacters(in: jsSpaces)), sign = 1.0
                if s.hasPrefix("-") { sign = -1; s = s.dropFirst() } else if s.hasPrefix("+") { s = s.dropFirst() }
                var base = a.count > 1 ? Int(jsInt32(try number(a, 1))) : 0
                guard base == 0 || (2...36).contains(base) else { return .number(.nan) }
                if base == 0 || base == 16, s.lowercased().hasPrefix("0x") { s = s.dropFirst(2); base = 16 }
                if base == 0 { base = 10 }
                let digits = s.prefix { c in c.isASCII && Int(String(c), radix: 36).map { $0 < base } ?? false }
                guard !digits.isEmpty else { return .number(.nan) }
                if base == 10 { return .number(sign * (Double(String(digits)) ?? .nan)) }
                return .number(sign * digits.reduce(0) { $0 * Double(base) + Double(Int(String($1), radix: 36)!) })
            }
            num["parseFloat"] = .object(parseFloat); num["parseInt"] = .object(parseInt)
            global("parseFloat", .object(parseFloat)); global("parseInt", .object(parseInt)); global("Number", .object(num))
        }

        if wants("String") {
            let str = native { [unowned self] _, a in .string(a.isEmpty ? "" : try self.text(a[0])) }
            add(str, "fromCharCode") { a in
                .string(String(decoding: try a.indices.map { UInt16(truncatingIfNeeded: jsInt32(try number(a, $0))) }, as: UTF16.self))
            }
            global("String", .object(str))
        }
        global("Boolean", .object(native { [unowned self] _, a in .bool(a.first.map(self.truthy) ?? false) }))

        if wants("Array") {
            let array = native { [unowned self] _, a in
                if a.count == 1, case .number(let n) = a[0] {
                    guard n >= 0, n == n.rounded() else { throw self.fail("RangeError", "bad list length") }
                    return try self.list(Array(repeating: .undefined, count: try self.room(n)))
                }
                return try self.list(a)
            }
            array["constructs"] = .bool(true)
            add(array, "isArray") { if case .object(let o)? = $0.first { return .bool(o.kind == .array) }; return .bool(false) }
            add(array, "of") { [unowned self] in try self.list($0) }
            add(array, "from") { [unowned self] a in
                var items: [Value]
                let source = a.first ?? .undefined
                if case .object(let o) = source, o.kind != .array {
                    let n = try self.room(max(0, try self.integer(o["length"])))
                    items = (0..<n).map { o[String($0)] ?? .undefined }
                } else if case .number = source { items = [] } else { items = try self.iterate(source) }
                if a.count > 1, !self.isUndefined(a[1]) {
                    items = try items.enumerated().map { try self.call(a[1], this: .undefined, [$1, .number(Double($0))]) }
                }
                return try self.list(items)
            }
            global("Array", .object(array))
        }

        if wants("Object") {
            let object = native { [unowned self] _, a in
                if case .object? = a.first { return a[0] }
                guard a.first?.isNullish ?? true else { throw Stop.unsupported("Object() on that") }
                return .object(self.make(.plain))
            }
            object["constructs"] = .bool(true)
            func own(_ a: [Value]) throws -> Obj {
                if case .object(let o)? = a.first { try self.spend(o.keys.count); return o }
                guard let v = a.first, !v.isNullish else { throw self.fail("TypeError", "that is not an object") }
                throw Stop.unsupported("Object functions on that")
            }
            add(object, "keys") { [unowned self] a in try self.list(try own(a).keys.map { .string($0) }) }
            add(object, "values") { [unowned self] a in try self.list(try own(a).keys.map { try self.get(a[0], .string($0)) }) }
            add(object, "entries") { [unowned self] a in
                try self.list(try own(a).keys.map { try self.list([.string($0), try self.get(a[0], .string($0))]) })
            }
            add(object, "assign") { [unowned self] a in
                _ = try own(a)
                for from in a.dropFirst() { if case .object(let o) = from { for k in o.keys { try self.set(a[0], .string(k), try self.get(from, .string(k))) } } }
                return a[0]
            }
            add(object, "fromEntries") { [unowned self] a in
                let o = self.make(.plain)
                for pair in try self.iterate(a.first ?? .undefined) {
                    o[try self.text(self.get(pair, .number(0)))] = try self.get(pair, .number(1))
                }
                return .object(o)
            }
            global("Object", .object(object))
        }

        if wants("JSON") {
            let json = make(.plain)
            add(json, "stringify") { [unowned self] a in
                if a.count > 1, !a[1].isNullish { throw Stop.unsupported("a filter for stringify") }
                var indent = ""
                if a.count > 2 {
                    if case .number(let n) = a[2] { indent = String(repeating: " ", count: Int(max(0, min(10, n.isNaN ? 0 : n)))) }
                    if case .string(let s) = a[2] { indent = String(s.prefix(10)) }
                }
                return try self.json(a.first ?? .undefined, indent).map { .string($0) } ?? .undefined
            }
            global("JSON", .object(json))
        }

        for name in ["Error", "TypeError", "RangeError", "SyntaxError", "ReferenceError"] where wants(name) {
            let make = native { [unowned self] _, a in
                let e = self.make(.error)
                e["name"] = .string(name)
                e["message"] = .string(try a.first.map { self.isUndefined($0) ? "" : try self.text($0) } ?? "")
                return .object(e)
            }
            make["constructs"] = .bool(true)
            global(name, .object(make))
        }
    }
}
