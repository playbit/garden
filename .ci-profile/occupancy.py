import csv
from collections import defaultdict,Counter
from pathlib import Path
import statistics as st
root=Path("collected")
t0=int((root/"tracesplit.tests.start").read_text())/1e9
rows=[(k,int(p),int(a)/1e9,int(b)/1e9,ph,det) for k,p,a,b,ph,det in csv.reader((root/"tools-tracesplit/events").open(),delimiter="\t")]
entry={p:a for k,p,a,b,ph,det in rows if k=="entry"}
spans=[]
def span(a,b,k):
    assert b>=a
    spans.append((a,b,k))
for k,p,a,b,ph,d in rows:
    if k in ('hostcc','swift'):
        l=[(x,y) for lk,lp,x,y,lph,ld in rows if lk==('hostld' if k=='hostcc' else 'swiftld') and a<=x<y<=b and Path(ld).name==Path(d).name]
        assert len(l)==1,(k,d,l,[(lk,ld) for lk,_,x,y,_,ld in rows if lk in ('hostld','swiftld')])
        x,y=l[0];span(a,x,'hostcompile');span(x,y,'hostlink');span(y,b,'hostpost')
    if k=='guestcc':span(a,b,'guestcompile')
    if k=='guestld':span(a,b,'guestlink')
    if k=='native':span(a,entry[p],'fresh');span(entry[p],b,'body')
    if k=='lang':span(a,entry[p],'langstart');span(entry[p],b,'langrest')
end=max(r[3] for r in rows)
points=sorted({t0,end,*[v for a,b,k in spans for v in (a,b)]})
classes=defaultdict(float); separate=defaultdict(float); aggregates=defaultdict(float)
for a,b,k in spans: aggregates[k]+=b-a
changes=defaultdict(list)
for a,b,k in spans: changes[a].append((k,1));changes[b].append((k,-1))
live=Counter()
for a,b in zip(points,points[1:]):
    for k,amount in changes[a]:live[k]+=amount
    active={k for k,n in live.items() if n}
    for k in active:separate[k]+=b-a
    comp=bool({'hostcompile','guestcompile'} & active)
    link=bool({'hostlink','guestlink'} & active)
    classes[comp,link]+=b-a
print("span",end-t0,"categories",dict(classes))
print("count cum wall-with-one-active")
for k in sorted(aggregates):
    print(k,len([r for r in spans if r[2]==k]),round(aggregates[k],3),round(separate[k],3))
langs=sorted([(b-a,ph,d) for k,p,a,b,ph,d in rows if k=='lang'],reverse=True)
print("roundtrip lang process seconds by command")
q=Counter()
for t,ph,d in langs:
    if ph=='roundtrip': q[d]+=t
print(q.most_common(8))
