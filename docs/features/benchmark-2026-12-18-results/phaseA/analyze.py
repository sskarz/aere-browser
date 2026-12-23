#!/usr/bin/env python3
"""Phase A table: per variant, FirstVisualChange / SpeedIndex (cold, repeat; all 10 sites and the heavy 4), syncLag,
new tab -> paint, all relative to main. Uses every load (the harness's |syncLag| <= 100 validity is reported, not
applied: the lag is itself one of the things measured). Usage: analyze.py DIR [variants...]"""
import json, glob, os, sys, statistics as st, math
D = sys.argv[1]; VARS = sys.argv[2:] or ["main", "extcss", "cookies", "clip", "rebuild", "blocking"]
HEAVY = {"cnn", "amazon", "airbnb", "maps"}
data = {}   # var -> {"loads": {(site,visit,metric): [vals]}, "newtab": [], "newtabfcp": [], "lag": [], "rounds": {r: {...}}}
for path in sorted(glob.glob(os.path.join(D, "r*-*/runs.jsonl"))):
    run = os.path.basename(os.path.dirname(path)); rnd, var = run.split("-", 1)
    if var.endswith("-dialog") or var not in VARS: continue
    v = data.setdefault(var, {"loads": {}, "newtab": [], "newtabfcp": [], "lag": [], "byround": {}})
    for line in open(path):
        r = json.loads(line)
        if r.get("suite") == "loads":
            for x in r.get("loads") or []:
                for m in ("FirstVisualChange", "SpeedIndex"):
                    if x.get(m) is not None:
                        v["loads"].setdefault((x["site"], x["visit"], m), []).append(x[m])
                        v["byround"].setdefault(rnd, {}).setdefault((x["site"], x["visit"], m), x[m])
                if x.get("syncLagMs") is not None: v["lag"].append(x["syncLagMs"])
        if r.get("suite") == "tabops":
            for t in r.get("timings", []):
                if t.get("row") == "newtab" and t.get("ms") is not None: v["newtab"].append(t["ms"])
                if t.get("row") == "newtab-fcp" and t.get("ms") is not None: v["newtabfcp"].append(t["ms"])
med = lambda xs: st.median(xs) if xs else None
def gm_ratio(var, metric, visit, sites=None):
    """geometric mean over sites of median(var)/median(main), and its range over rounds"""
    a, b = data[var]["loads"], data["main"]["loads"]
    rs = []
    for (s, vis, m), xs in a.items():
        if m != metric or vis != visit or (sites and s not in sites) or (s, vis, m) not in b: continue
        if med(xs) and med(b[(s, vis, m)]): rs.append(math.log(med(xs) / med(b[(s, vis, m)])))
    return (math.exp(st.mean(rs)) - 1) * 100 if rs else None
rows = []
fmt = lambda x: "–" if x is None else f"{x:+.1f}%"
print(f"| Variant | FVC cold | FVC repeat | SI cold | SI repeat | SI cold, heavy 4 | SI repeat, heavy 4 | syncLag ms | new tab → paint ms | new tab → page FCP ms | runs |")
print("|---|---|---|---|---|---|---|---|---|---|---|")
for var in VARS:
    if var not in data: continue
    v = data[var]; nt = v["newtab"]
    base = var == "main"
    cells = [("FirstVisualChange", "first", None), ("FirstVisualChange", "repeat", None), ("SpeedIndex", "first", None),
             ("SpeedIndex", "repeat", None), ("SpeedIndex", "first", HEAVY), ("SpeedIndex", "repeat", HEAVY)]
    if base:
        def absmed(metric, visit, sites):
            xs = [med(x) for (s, vis, m), x in v["loads"].items() if m == metric and vis == visit and (not sites or s in sites)]
            return f"{med(xs):.0f} ms (site median)" if xs else "–"
        c = [absmed(*k) for k in cells]
    else:
        c = [fmt(gm_ratio(var, *k)) for k in cells]
    lag = f"{med(v['lag']):.0f}" if v["lag"] else "–"
    ntc = f"{med(nt):.0f} ({min(nt):.0f}–{max(nt):.0f}, n={len(nt)})" if nt else "–"
    nf = f"{med(v['newtabfcp']):.0f}" if v["newtabfcp"] else "–"
    print(f"| {var} | " + " | ".join(c) + f" | {lag} | {ntc} | {nf} | {len(v['byround'])} |")
print("\nNegative % = faster than main (geometric mean over sites of the per-site median ratio).")
