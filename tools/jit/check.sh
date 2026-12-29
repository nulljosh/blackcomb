#!/bin/sh
# The speed compiler (ios/App/EngineJIT.swift, EngineJITArm.swift) must never change an answer: every program runs with it and without it.
# Then random maths against Safari's engine. With "race", the speed against the other browsers' engines as well.
cd "$(dirname "$0")/../.." || exit 1
out=$(mktemp -d)
swiftc -O ios/App/Engine.swift ios/App/EngineFast.swift ios/App/EngineJIT.swift ios/App/EngineJITArm.swift tools/jit/main.swift -o "$out/check" || exit 1
"$out/check" tools/jit/cases.js > "$out/with" || exit 1
BLACKCOMB_NOJIT=1 "$out/check" tools/jit/cases.js > "$out/without" || exit 1
if grep -q '^E ' "$out/without"; then echo "a program did not finish:"; grep -n '^E ' "$out/without" | cut -c1-200; exit 1; fi
if cmp -s "$out/with" "$out/without"; then echo "$(wc -l < "$out/with" | tr -d ' ') programs, same answers with and without the compiler"
else echo "different answers on programs:"; diff "$out/with" "$out/without" | grep -E '^[0-9]' ; exit 1; fi
top=$(pwd); cd "$out" || exit 1
python3 "$top/tools/jit/fuzz.py" "$out/check" 0 "${SEEDS:-2000}" || exit 1
[ "$1" = race ] || exit 0
curl -sfLo shell.zip https://archive.mozilla.org/pub/firefox/releases/162.0.2/jsshell/jsshell-mac.zip && unzip -qo shell.zip -d firefox
python3 "$top/tools/jit/race.py" "$out/check" firefox/js
