"""Races our engine against Safari's (jsc), Chrome's (V8, through node) and Firefox's (its js shell), each started fresh.

python3 tools/jit/race.py <built check program> [firefox js shell]
"start" is what each costs before doing anything: take it off to compare the work alone."""
import subprocess, time, shutil, os, sys

JSC = "/System/Library/Frameworks/JavaScriptCore.framework/Versions/Current/Helpers/jsc"
NODE = shutil.which("node") or os.path.expanduser("~/.local/bin/node")

PROGRAMS = {
    "start": "0",   # what each engine costs before it has done anything
    "objects": "let s=0; for(let i=0;i<200000;i++){const o={a:i,b:i*2}; s+=o.a+o.b} s",
    "strings": "let t=''; for(let i=0;i<100000;i++){t+=String(i%10)} t.length",
    "arrays": "const a=[]; for(let i=0;i<100000;i++)a.push(i); a.map(x=>x*2).filter(x=>x%3===0).reduce((p,x)=>p+x,0)",
    "sum": "1+2*3",
    "fib25": "function fib(n){return n<2?n:fib(n-1)+fib(n-2)} fib(25)",
    "fib32": "function fib(n){return n<2?n:fib(n-1)+fib(n-2)} fib(32)",
    "fib80": "function fib(n){return n<2?n:fib(n-1)+fib(n-2)} fib(80)",
    "loop100k": "let s=0; for(let i=0;i<100000;i++){s=(s+i*i)%1000003} s",
    "loop10m": "let s=0; for(let i=0;i<10000000;i++){s=(s+i*i)%1000003} s",
    "primes": "let c=0; for(let n=2;n<200000;n++){let p=true; for(let d=2;d*d<=n;d++){if(n%d===0){p=false;break}} if(p)c++} c",
    "sieve": "const p=[]; for(let i=0;i<=99999;i++)p.push(true); let c=0; for(let i=2;i<=99999;i++){if(p[i]){c++; for(let j=i*i;j<=99999;j+=i)p[j]=false}} c",
    "mandel": "function it(x,y){let a=0,b=0,n=0; while(n<200&&a*a+b*b<4){const t=a*a-b*b+x; b=2*a*b+y; a=t; n++} return n} let s=0; for(let i=0;i<120;i++){for(let j=0;j<120;j++){s+=it(-2+i/48,-1.2+j/50)}} s",
    "mandel big": "function it(x,y){let a=0,b=0,n=0; while(n<200&&a*a+b*b<4){const t=a*a-b*b+x; b=2*a*b+y; a=t; n++} return n} let s=0; for(let i=0;i<1200;i++){for(let j=0;j<1200;j++){s+=it(-2+i/480,-1.2+j/500)}} s",
    "sieve x50": "const p=[]; for(let i=0;i<=99999;i++)p.push(true); let c=0; for(let k=0;k<50;k++){ for(let i=2;i<=99999;i++)p[i]=true; for(let i=2;i<=99999;i++){if(p[i]){c++; for(let j=i*i;j<=99999;j+=i)p[j]=false}} } c",
    "collatz": "function len(n){let c=1; while(n!==1){n=n%2===0?n/2:3*n+1; c++} return c} let best=0,at=0; for(let i=1;i<300000;i++){const l=len(i); if(l>best){best=l;at=i}} at",
    "trig": "let s=0; for(let i=1;i<=1000000;i++){s+=Math.sin(i)*Math.cos(i)/Math.sqrt(i)} Math.round(s*1e6)",
}
OURS = os.path.abspath(sys.argv[1])
open("jscrun.js", "w").write("print(eval(readFile(arguments[0])))")
open("noderun.js", "w").write("console.log((0,eval)(require('fs').readFileSync(process.argv[2],'utf8')))")   # not in a vm context, which slows V8 many times over
SM = os.path.abspath(sys.argv[2]) if len(sys.argv) > 2 else ""
open("smrun.js", "w").write("print(eval(os.file.readFile(scriptArgs[0])))")


def once(cmd):
    t = time.perf_counter()
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=300)
    return (time.perf_counter() - t) * 1000, r.stdout.strip()


for name, source in PROGRAMS.items():
    open("h.js", "w").write(source)
    runs = {"ours": [OURS, "h.js"], "jsc": [JSC, "jscrun.js", "--", "h.js"]}
    if os.path.exists(NODE):
        runs["node"] = [NODE, "noderun.js", "h.js"]
    if os.path.exists(SM):
        runs["firefox"] = [SM, "smrun.js", "h.js"]
    if name == "fib80":   # the others would need thousands of years
        runs = {"ours": runs["ours"]}
    line, answers = [], set()
    for who, cmd in runs.items():
        got = [once(cmd) for _ in range(9)]
        ms = min(g[0] for g in got)   # the quietest run
        out = got[0][1].split("  SLOW")[0]
        answers.add(out[2:] if out.startswith("V ") else out)
        line.append(f"{who} {ms:8.1f} ms")
    print(f"{name:10}", "  ".join(line), "" if len(answers) == 1 else f"  ANSWERS DIFFER {answers}")
