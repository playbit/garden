"""meas.py prep|e2e|mem [N]: base against next, turn and turn about. Times are ms, minimum and median."""
import sys,time,re,subprocess,statistics as st,os,hashlib
sys.path.insert(0,'tools/namespace-loading'); import pair
from pair import VM,driver
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
B=Path('_build/exp/srcs/base'); IM=('base','next')
ROOTS={'hello':['tests.hello.main'],'sketch':['sketch.main'],'home':['sys.home.main'],'compiler':['sys.compiler.guest.compile_job']}
def fmt(v): return f'{min(v):7.1f} {st.median(v):7.1f} {max(v):7.1f}'
def prep(n):
    fr=driver.frames(B); edit=fr
    i=fr.index(b'-- The palette') if b'-- The palette' in fr else None
    # one edit: a byte of the program's own file, same length
    def edited(root):
        path={'hello':b'tests/hello.g','sketch':b'sketch.g','home':b'sys/home.g','compiler':b'sys/compiler/guest.g'}[root]
        at=fr.index(path)+len(path); j=fr.index(b'-- ',at); return fr[:j+3]+(b'Z' if fr[j+3:j+4]!=b'Z' else b'Y')+fr[j+4:]
    cases={k:fr for k in ROOTS}; cases.update({k+' edit':edited(k) for k in ROOTS})
    vms={k:VM(k) for k in IM}; order={k:[] for k in IM}; t={}
    for r in range(n+1):
        for c,frames in cases.items():
            for k in (IM if r%2 else IM[::-1]):
                v=vms[k]; out=v.ask(B,ROOTS[c.split()[0]],frames=frames); assert not out[0][0],(c,out[0][1][:200])
                order[k].append((c,r)); d=t.setdefault((c,k),{'open':[],'roots':[],'sum':[],'wall':[],'hash':set()}); d['hash'].add(hashlib.sha256(out[0][1]).hexdigest()[:8])
                if r: d['wall'].append(v.took*1000)
    logs={k:vms[k].close() for k in IM}
    for k in IM:
        got=re.findall(r'prepare us open (\d+) roots (\d+)',logs[k]); assert len(got)==len(order[k]),(len(got),len(order[k]))
        for (c,r),(o,ro) in zip(order[k],got):
            d=t[c,k]; o,ro=int(o)/1000,int(ro)/1000
            if r==0: d['first']=o+ro
            else: d['open'].append(o); d['roots'].append(ro); d['sum'].append(o+ro)
    for c in cases:
        for k in IM:
            d=t[c,k]; print(f"{c:14} {k:7} first {d['first']:7.1f} | open+roots min med max {fmt(d['sum'])} | open med {st.median(d['open']):7.1f} roots med {st.median(d['roots']):7.1f} | round trip med {st.median(d['wall']):7.1f} {d['hash']}")
    print('\n'.join(dict.fromkeys(l for l in logs['next'].splitlines() if l.startswith('counts'))))
def zoo(size):
    """At least size bytes of Garden's own system files, copied to names nothing uses."""
    import struct
    files=[(p.relative_to(B/'src/sys' if (B/'src').is_dir() else B/'sys'),p.read_bytes()) for p in sorted((B/'src/sys' if (B/'src').is_dir() else B/'sys').rglob('*.g'))]; out=bytearray(); i=0
    while len(out)<size:
        for p,b in files:
            q=f'zoo{i}/{p}'.encode(); out+=struct.pack('<II',len(q),len(b))+q+b; out+=bytes(-len(out)%8)
            if len(out)>=size: break
        i+=1
    return bytes(out)
def bulk(n):
    """Hello and Home with files added that neither consults."""
    fr=driver.frames(B); trees={'src':fr}|{f'+{m} MB':fr+zoo(m*1000000) for m in (2,4,6,8,12)}
    vms={k:VM(k) for k in IM}; order={k:[] for k in IM}; t={}; why={}
    for r in range(n+1):
        for c,f in trees.items():
            for root in ('hello','home'):
                for k in (IM if r%2 else IM[::-1]):
                    out=vms[k].ask(B,ROOTS[root],frames=f); order[k].append((c,root,r)) if out[0][0]!=2 else None
                    if out[0][0]: why[c,root,k]=out[0][1][:120]
                    if r: t.setdefault((c,root,k),{'wall':[],'in':[]})['wall'].append(vms[k].took*1000)
    for k in IM:
        got=re.findall(r'prepare us open (\d+) roots (\d+)',vms[k].close()); assert len(got)==len(order[k])
        for (c,root,r),(o,ro) in zip(order[k],got):
            if r: t[c,root,k]['in'].append((int(o)+int(ro))/1000)
    for (c,root,k),d in t.items(): print(f"{c:9} {len(trees[c]):9} {root:6} {k:7} in guest med {st.median(d['in']) if d['in'] else 0:7.1f} min {min(d['in'] or [0]):7.1f} | round trip med {st.median(d['wall']):7.1f} {why.get((c,root,k),'')}")
def e2e(n,roots=('hello','sketch','compiler','home')):
    t={}
    for r in range(n):
        for root in roots:
            for k in (IM if r%2 else IM[::-1]):
                out=Path(f'_build/exp/e2e/{k}'); s=time.monotonic()
                p=subprocess.run([sys.executable,'tools/native-build.py','--tree',B,'--image',f'_build/exp/{k}/image.cpio','--jobs','1','--out',out,'--log','_build/exp/e2e/'+k+'.log',*ROOTS[root]],capture_output=True,text=True); s=time.monotonic()-s
                assert p.returncode==0,p.stderr; t.setdefault((root,k),[]).append(s*1000); h=hashlib.sha256((out/(ROOTS[root][0]+'.bin')).read_bytes()).hexdigest()[:10]; t.setdefault((root,'h'),set()).add(h)
    for root in roots:
        print(root,*[f"| {k} {fmt(t[root,k])}" for k in IM],'pairs won',sum(b>d for b,d in zip(t[root,'base'],t[root,'next'])),'/',n,t[root,'h'])
def mem(_):
    """The least VM, in steps of 16 MiB, in which one cell prepares the roots."""
    import struct
    cases={'trivial':['app.main'],**ROOTS,'all four':sum(ROOTS.values(),[])}; fr=driver.frames(B)
    o=bytearray()
    for q,x in (('prelude.g',(B/'prelude.g').read_bytes()),('app.g',b'fn main = {}\n')): o+=struct.pack('<II',len(q),len(x))+q.encode()+x; o+=bytes(-len(o)%8)
    tiny=bytes(o)
    def fits(k,roots,m):
        try: v=VM(k,m)
        except Exception: return False
        try: return all(s==0 for s,_ in v.ask(B,roots,frames=tiny if roots==['app.main'] else fr))
        except Exception: return False
        finally: v.close()
    def least(a):
        k,c=a; lo,hi=8,64
        assert fits(k,cases[c],hi*16)
        while hi-lo>1:
            m=(lo+hi)//2
            if fits(k,cases[c],m*16): hi=m
            else: lo=m
        return k,c,hi*16
    with ThreadPoolExecutor(4) as ex:
        for k,c,m in ex.map(least,[(k,c) for c in cases for k in IM]): print(f'{c:10} {k:7} {m} MiB',flush=True)
if __name__=='__main__':
    os.makedirs('_build/exp/e2e',exist_ok=True); globals()[sys.argv[1]](int(sys.argv[2]) if len(sys.argv)>2 else 7)
