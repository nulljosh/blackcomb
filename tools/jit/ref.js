const __show = (v, top = true) => Array.isArray(v) ? "[" + Array.from(v, x => __show(x, false)).join(", ") + "]"
  : v instanceof Error ? String(v)
  : (v && typeof v === "object") ? "{" + Object.keys(v).map(k => k + ": " + __show(v[k], false)).join(", ") + "}"
  : typeof v === "string" && !top ? JSON.stringify(v) : typeof v === "function" ? "function" : String(v);
function __go(__c) { return eval(__c); }
for (const c of readFile(arguments[0]).split("\n----\n")) {
  let out;
  try { const v = __go(c); out = v === undefined || typeof v === "function" ? "N" : "V " + __show(v); } catch (e) { out = "E " + e; }
  print(out.replaceAll("\n", "\\n"));
}
