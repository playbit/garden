"""Medians, ranges and counts of bench.py's lines, and whether each step's
answer was the same in every boot of both images."""
import sys, re, statistics as st, collections
rows=collections.OrderedDict(); shas=collections.defaultdict(set)
for line in open(sys.argv[1]):
    m=re.match(r"(tree|named) +(\S+) +(.+?) +([\d.]+) ms ?(.*)",line)
    if not m: continue
    k,p,s,ms,x=m.groups(); rows.setdefault((p,s),{}).setdefault(k,[]).append(float(ms))
    if s not in("cells","MiB held, build only"): shas[p,s].add(x)
for (p,s),r in rows.items():
    f=lambda k:(f"{st.median(r[k]):8.0f} ({min(r[k]):.0f}-{max(r[k]):.0f}, n={len(r[k])})" if k in r else "-")
    print(f"{p:17} {s:22} {f('tree'):32} {f('named'):32} {'same' if len(shas[p,s])<2 else shas[p,s]}")
