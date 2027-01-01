"""pair.py: run baseline and prototype preparers side by side on trees.
build NAME      compile tests.compiler.prepare.main of this tree into _build/exp/NAME/cell.cpio
run NAME TREE ROOT...  print status, size and console of one
cmp TREE ROOT...       base against next, one boot each
"""
import sys,os,struct,subprocess,tempfile,time,re,hashlib
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0,'tests/compiler'); sys.path.insert(0,'tools')
import importlib.util
spec=importlib.util.spec_from_file_location('driver','tools/native-build.py'); driver=importlib.util.module_from_spec(spec); spec.loader.exec_module(driver)
E=Path('_build/exp')
def image(path,first):
    l=(E/'base/image.list').read_text(); l=re.sub(r' \S*/batch\.bin ',f' {first} ',l)
    path.with_suffix('.list').write_text(l)
    with path.open('wb') as o: subprocess.run(['_build/linux/gen_init_cpio','-t','0',path.with_suffix('.list')],check=True,stdout=o)
def build(name,tree='src',compiler='base'):
    out=E/name; out.mkdir(exist_ok=True)
    subprocess.run([sys.executable,'tools/native-build.py','--tree',tree,'--image',E/compiler/'image.cpio','--jobs','1','--out',out/'cell','tests.compiler.prepare.main'],check=True)
    image(out/'cell.cpio',out/'cell/tests.compiler.prepare.main.bin')
class VM:
    def __init__(s,name,mem=4096):
        s.tmp=tempfile.TemporaryDirectory(dir='/tmp',prefix='gexp-'); s.log=tempfile.TemporaryFile()
        disk=Path(s.tmp.name)/'store'
        with disk.open('wb') as f: f.truncate(driver.STORE_BYTES)
        path=s.tmp.name+'/peer'
        s.vm=subprocess.Popen([driver.SEED/'vzrun',driver.KERNEL,E/name/'cell.cpio',driver.LINE,str(mem),'2',f'disk={disk}',f'peer={path}','timeout=3600'],stdin=subprocess.DEVNULL,stdout=s.log,stderr=subprocess.STDOUT,env=os.environ|{'GARDEN_BOOT_PARENT':str(os.getpid())})
        s.peer=driver.connect(path,s.vm); s.peer.settimeout(float(os.environ.get("T","40"))); assert driver.receive(s.peer,1)==b'R'
    def ask(s,tree,roots,hashes=False,frames=None,base=None):
        lp=lambda b: struct.pack('<I',len(b))+b
        fr=driver.frames(Path(tree)) if frames is None else frames
        body=bytes([hashes])+lp((base or str(tree)).encode()+b'/')+lp(fr)+b''.join(lp(r.encode()) for r in roots)
        t=time.monotonic(); s.peer.sendall(struct.pack('<I',len(body))+body); out=[]
        while len(out)<len(roots):
            st,n=struct.unpack('<II',driver.receive(s.peer,8)); out.append((st,driver.receive(s.peer,n)))
            if st==2: break
        s.took=time.monotonic()-t
        return out
    def console(s):
        s.log.seek(0); return s.log.read().decode(errors='replace')
    def close(s):
        try: s.peer.sendall(bytes(4)); s.vm.wait(timeout=30)
        except Exception: pass
        if s.vm.poll() is None: s.vm.kill(); s.vm.wait()
        s.peer.close(); c=s.console(); s.tmp.cleanup(); return c
def one(name,tree,roots,**k):
    v=VM(name)
    try: return v.ask(tree,roots,**k),v.close()
    except Exception as e:
        return repr(e),v.close()
def stats(c): return [l for l in c.splitlines() if l.startswith(('prepare','source','count'))]
def cmp(tree,roots,**k):
    with ThreadPoolExecutor() as p: a,b=p.map(lambda n: one(n,tree,roots,**k),('base','next'))
    return a,b
if __name__=='__main__':
    op,*a=sys.argv[1:]
    if op=='build': build(*a)
    elif op=='run':
        r,c=one(a[0],a[1],a[2:]); print(r if isinstance(r,str) else [(s,len(d),d[:300] if s else hashlib.sha256(d).hexdigest()[:12]) for s,d in r]); print('\n'.join(stats(c)) if not isinstance(r,str) else c[-3500:])
    elif op=='cmp':
        (x,cx),(y,cy)=cmp(a[0],a[1:])
        for r,p,q in zip(a[1:],x,y): print('same' if p==q else 'DIFFERENT',r,p[0],len(p[1]),q[0],len(q[1]),'' if p==q else (p[1][:300],q[1][:300]))
        print('base  ',*stats(cx)); print('next',*stats(cy))
        if isinstance(y,str): print(y,cy[-3000:])
