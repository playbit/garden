"""full.py IMAGE... : one batch of every program of srcs/base per image, in turn; compare results."""
import subprocess,sys,time,hashlib,re,resource,os
from pathlib import Path
E=Path('_build/exp'); R=subprocess.run(['_build/lang','mains',E/'srcs/base'],capture_output=True,text=True,check=True).stdout.split(); jobs=os.environ.get('J','6'); tree=os.environ.get('TREE',E/'srcs/base'); roots=os.environ.get('ROOTS','').split() or R; n=int(os.environ.get('N','1'))
def run(name,i):
    out=E/f'full/{name}-{i}'
    t=time.monotonic(); p=subprocess.run([sys.executable,'tools/native-build.py','--tree',tree,'--image',E/name/'image.cpio','--jobs',jobs,'--memory',str(int(jobs)*2048),'--out',out,'--log',f'{out}.log',*roots],capture_output=True,text=True); t=time.monotonic()-t
    res={f.name:hashlib.sha256(f.read_bytes()).hexdigest() for f in out.iterdir() if f.name.split('.')[-1] in('bin','err')}
    log=Path(f'{out}.log').read_text(errors='replace')
    print(name,i,f'{t:.2f}s status {p.returncode}',len(res),'results',sum(k.endswith('.err') for k in res),'refused',*[l.strip() for l in log.splitlines() if l.startswith('source ')],p.stderr[-300:] if p.returncode==2 else '',flush=True)
    return t,res
(E/'full').mkdir(exist_ok=True); names=sys.argv[1:]; got={k:[] for k in names}
for i in range(n):
    for k in (names if i%2==0 else names[::-1]): got[k].append(run(k,i))
a=got[names[0]][0][1]
for k in names[1:]:
    b=got[k][0][1]; d=[x for x in sorted(set(a)|set(b)) if a.get(x)!=b.get(x)]; print(names[0],k,len(a),'same' if not d else f'{len(d)} DIFFER {d[:8]}')
if n>1:
    for k in names: print(k,' '.join(f'{t:.2f}' for t,_ in got[k]),'median',f'{sorted(t for t,_ in got[k])[n//2]:.2f}')
