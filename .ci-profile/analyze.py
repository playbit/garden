import sys,csv,statistics as st
from pathlib import Path
from collections import Counter,defaultdict
root=Path('collected')
name=sys.argv[1]
def union(spans):
    t=0; end=0
    for a,b in sorted(spans):
        t+=max(0,b-max(a,end))
        end=max(end,b)
    return t
rows=[]
for k,p,a,b,ph,det in csv.reader((root/('tools-'+name)/'events').open(),delimiter='\t'):
    rows.append((k,int(p),int(a)/1e9,int(b)/1e9,ph,det))
startfile=root/(name+'.tests.start')
start=int(startfile.read_text())/1e9 if startfile.exists() else min(r[2] for r in rows)-.05
log=root/(name+'.tests.log')
entry={p:a for k,p,a,b,ph,det in rows if k=='entry'}
for k in ('hostcc','swift','swiftld','guestcc','guestld','native','fresh','lang','phase','stamp'):
    jobs=[r for r in rows if r[0]==k]
    spans=[(a,b) for _,_,a,b,_,_ in jobs]
    if not jobs: continue
    print(k,len(jobs),'summed',round(sum(b-a for a,b in spans),3),'union',round(union(spans),3),'first,last',round(min(a for a,b in spans)-start,3),round(max(b for a,b in spans)-start,3))
    if k in ('native','fresh','lang'):
        starts=[entry[p]-a for _,p,a,b,_,_ in jobs]
        print(' startup',len(starts),round(sum(starts),4),'median-ms',round(st.median(starts)*1e3,3),'minmax',round(min(starts)*1000,3),round(max(starts)*1000,3),'union',round(union([(a,entry[p]) for _,p,a,b,_,_ in jobs]),4))
    if k in ('stamp','phase','native','fresh','hostcc'):
        for _,p,a,b,_,det in sorted(jobs,key=lambda r:r[2]):
            print('  ',det,round(a-start,2),round(b-start,2),'startup-ms',round((entry[p]-a)*1e3,2) if p in entry else '-')
    if k in ('lang','guestcc','guestld'):
        for ph in sorted(set(r[4] for r in jobs)):
            sel=[r for r in jobs if r[4]==ph]
            print('  ',ph,len(sel),round(sum(r[3]-r[2] for r in sel),2),round(union([(r[2],r[3]) for r in sel]),2),round(sum(entry[r[1]]-r[2] for r in sel),3) if k=='lang' else '')
stats=list(csv.reader((root/('tools-'+name)/'host.csv').open()))
for k in sorted(set(x[0] for x in stats)):
    ii=[r for r in stats if r[0]==k]; print('driver',k,len(ii),'cpu_total',round(sum(int(x[2]) for x in ii)/1e6,4),'cpu_user',round(sum(int(x[3]) for x in ii)/1e6,4))
print('duration with any native/guest build driver active',union([(a,b) for k,p,a,b,ph,d in rows if k in ('hostcc','swift','guestcc','guestld')]))
print('duration with guest compile and link',union([(a,b) for k,p,a,b,ph,d in rows if k in ('guestcc','guestld')]))
for line in log.read_text().splitlines():
    if any(q in line for q in ('lang/test.sh: the app index fixture','lang/test.sh: 924 passed','link the programs','round trip of src','lang/test.sh: 19 passed','definitions,','test _build/lang')):
        print(line[:130])
