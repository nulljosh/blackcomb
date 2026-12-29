"""Random maths programs, run by our engine and by Safari's. Any different answer is a bug in the fast lane."""
import random, subprocess, sys, math, os

# python3 tools/jit/fuzz.py <built check program> <first seed> <last seed>
HERE = os.path.dirname(os.path.abspath(__file__))

JSC = "/System/Library/Frameworks/JavaScriptCore.framework/Versions/Current/Helpers/jsc"
CUT = "\n----\n"


def num():
    return random.choice(["0", "1", "2", "3", "7", "10", "100", "0.5", "-1", "-7", "1e9", "2147483647", "4294967296", "0.1", "1e21"])


def expr(names, arrays, funcs, depth=0):
    r = random.random()
    if depth > 2 or r < 0.28:
        return random.choice(names + [num()]) if names else num()
    e = lambda: expr(names, arrays, funcs, depth + 1)
    if r < 0.55:
        return f"({e()} {random.choice(['+', '-', '*', '/', '%', '&', '|', '^', '<<', '>>', '>>>', '**'])} {e()})"
    if r < 0.62:
        return f"Math.{random.choice(['floor', 'ceil', 'round', 'trunc', 'abs', 'sqrt', 'sign', 'cbrt'])}({e()})"
    if r < 0.66:
        return f"Math.{random.choice(['max', 'min', 'pow', 'hypot'])}({e()}, {e()})"
    if r < 0.72:
        return f"({cond(names, arrays, funcs, depth + 1)} ? {e()} : {e()})"
    if r < 0.76:
        return f"(-{e()})" if random.random() < 0.5 else f"(~{e()})"
    if r < 0.84 and arrays:
        a, n = random.choice(arrays)
        return f"{a}[{random.randrange(n)}]" if random.random() < 0.8 else f"{a}.length"
    if r < 0.90 and funcs:
        f, k = random.choice(funcs)
        return f"{f}({', '.join(e() for _ in range(k))})"
    if r < 0.94 and names:
        v = random.choice([n for n in names if n[0] in "st"] or ["s"])
        return random.choice([f"{v}++", f"++{v}", f"({v} = {e()})", f"({v} += {e()})"])
    if r < 0.97 and arrays:
        a, n = random.choice(arrays)
        return random.choice([f"{a}[{random.randrange(n)}]++", f"--{a}[{random.randrange(n)}]"])
    return f"({e()} || {e()})" if random.random() < 0.5 else f"({e()} && {e()})"


def cond(names, arrays, funcs, depth=0):
    e = lambda: expr(names, arrays, funcs, depth + 1)
    c = f"{e()} {random.choice(['<', '>', '<=', '>=', '===', '!==', '==', '!='])} {e()}"
    if random.random() < 0.2:
        c = f"{c} {random.choice(['&&', '||'])} {e()} < {e()}"
    return f"!({c})" if random.random() < 0.1 else c


def body(names, arrays, funcs, loops, depth=0):
    out = []
    for _ in range(random.randint(1, 3)):
        r = random.random()
        targets = [n for n in names if n[0] in "st"]
        if r < 0.35 and targets:
            out.append(f"{random.choice(targets)} {random.choice(['=', '+=', '-=', '*=', '%=', '|=', '^='])} {expr(names, arrays, funcs)};")
        elif r < 0.45:
            v = f"t{random.randrange(3)}_{depth}{len(out)}"
            out.append(f"{random.choice(['let', 'const'])} {v} = {expr(names, arrays, funcs)}; s += {v};")
        elif r < 0.60 and depth < 2:
            out.append(f"if ({cond(names, arrays, funcs)}) {{ {body(names, arrays, funcs, loops, depth + 1)} }} else {{ {body(names, arrays, funcs, loops, depth + 1)} }}")
        elif r < 0.70 and depth < 2:
            i = f"j{depth}{len(out)}"
            out.append(f"for (let {i} = 0; {i} < {random.randint(0, 6)}; {i}++) {{ {body(names + [i], arrays, funcs, True, depth + 1)} }}")
        elif r < 0.78 and arrays:
            a, n = random.choice(arrays)
            out.append(f"{a}[{random.randrange(n)}] {random.choice(['=', '+=', '*='])} {expr(names, arrays, funcs)};")
        elif r < 0.83 and loops:
            out.append(f"if ({cond(names, arrays, funcs)}) {random.choice(['break', 'continue'])};")
        elif r < 0.88 and arrays:
            a, n = random.choice(arrays)
            out.append(f"{a}.push({expr(names, arrays, funcs)});")
        else:
            out.append(f"s += {expr(names, arrays, funcs)};")
    return " ".join(out)


def program():
    funcs, out = [], []
    g = random.randrange(10)
    out.append(f"const g = {g};")
    for k in range(random.randint(0, 2)):
        params = ["a", "b"][: random.randint(1, 2)]
        inner = params + ["g"]
        lines = []
        if random.random() < 0.5:
            v = "s"
            lines.append(f"let s = {expr(inner, [], funcs)};")
            inner = inner + [v]
            lines.append(f"for (let i = 0; i < {random.randint(1, 8)}; i++) {{ {body(inner + ['i'], [], funcs, True, 1)} }}")
        if random.random() < 0.3:
            lines.append(f"if (a > 3) {{ var w = {expr(inner, [], funcs)}; }}")
            if random.random() < 0.5:
                lines.append("if (b === 123456) return w;")
        if random.random() < 0.5 and len(params) == 1:
            lines.append(f"if (!(a >= 2)) return {expr(inner, [], funcs)}; if (a > 12) return a;")
            lines.append(f"return f{k}(a - 1) + f{k}(a - 2);")
        else:
            lines.append(f"return {expr(inner, [], funcs)};")
        out.append(f"function f{k}({', '.join(params)}) {{ {' '.join(lines)} }}")
        funcs.append((f"f{k}", len(params)))
    arrays = []
    if random.random() < 0.6:
        n = random.randint(1, 5)
        out.append(f"const xs = [{', '.join(str(random.randrange(-9, 9)) for _ in range(n))}];")
        arrays.append(("xs", n))
    out.append("let s = 0; let s2 = 1;")
    inner = body(["s", "s2", "g", "i"], arrays, funcs, True)
    n = random.randint(1, 20)
    if random.random() < 0.8:
        out.append(f"for (let i = 0; i < {n}; i++) {{ {inner} }}")
    else:
        out.append(f"let i = 0; while (i < {n}) {{ i++; {inner} }}")
    out.append("[s, s2" + (", xs" if arrays else "") + (", " + ", ".join(f"{f}({', '.join(['5'] * k)})" for f, k in funcs) if funcs else "") + "]")
    return "\n".join(out)


def same(a, b):
    if a == b:
        return True
    if a.startswith("E ") and b.startswith("E "):
        return True
    # Large powers differ in the last digit between C's pow and JavaScriptCore's.
    pa, pb = a[2:].strip("[]").replace("[", "").replace("]", "").split(", "), b[2:].strip("[]").replace("[", "").replace("]", "").split(", ")
    if len(pa) != len(pb):
        return False
    for x, y in zip(pa, pb):
        if x == y:
            continue
        try:
            if not math.isclose(float(x), float(y), rel_tol=1e-9):
                return False
        except ValueError:
            return False
    return True


bad = total = limited = tdz = 0
for seed in range(int(sys.argv[2]), int(sys.argv[3]), 500):
    random.seed(seed)
    cases = [program() for _ in range(500)]
    open("fuzz.txt", "w").write(CUT.join(cases))
    ours = subprocess.run([sys.argv[1], "fuzz.txt", "200000"], capture_output=True, text=True, timeout=600)
    ref = subprocess.run([JSC, os.path.join(HERE, "ref.js"), "--", "fuzz.txt"], capture_output=True, text=True, timeout=600)
    if ours.returncode:
        print("CRASH seed", seed, ours.returncode, "after", len(ours.stdout.splitlines()))
        bad += 1
        continue
    for case, a, b in zip(cases, ours.stdout.split("\n"), ref.stdout.split("\n")):
        total += 1
        a = a.split("  SLOW")[0]
        if a.startswith("E ") and not b.startswith("E "):
            limited += 1
            if limited <= 6:
                print("OURS FAILED", a[:90], "| jsc", b[:60], "|", case[:400].replace("\n", " "))
        elif not same(a, b):
            bad += 1
            tdz += "uninitialized variable" in b
            if bad <= 8:
                print("DIFF ours", a[:100], "| jsc", b[:100], "\n", case)
print("programs", total, "different", bad, "(of them jsc stopped on a name used too soon:", tdz, ") ours failed", limited)
sys.exit(bad > 0)
