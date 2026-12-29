import Foundation
// Prints one answer for each program in the file, which are separated by a line of ----. check.sh runs it twice. A second
// argument is the most steps a program may take.
if ProcessInfo.processInfo.environment["BLACKCOMB_NOJIT"] == nil, FastNative([(code: [FastUnit.Ins(op: .stop)], registers: 1, params: 0, memo: false)], memos: [nil]) == nil {
    FileHandle.standardError.write("the speed compiler did not start, so there is nothing to check\n".data(using: .utf8)!)
    exit(1)
}
for program in try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8).components(separatedBy: "\n----\n") {
    switch Engine.run(program, budget: CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2])! : 2_000_000_000) {
    case .value(let v): print("V " + v.replacingOccurrences(of: "\n", with: "\\n"))
    case .nothing: print("N")
    case .failure(let e): print("E \(e)")
    }
}
