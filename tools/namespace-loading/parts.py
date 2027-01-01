"""parts.py PART...: one part of tests/compiler/prepare.py each, at once, on the next cell."""
import sys,tempfile
sys.path.insert(0,'tests/compiler')
import prepare as P, batch, test
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
import os; img=Path('_build/exp/'+os.environ.get('CELL','next')+'/cell.cpio'); B=Path('_build/exp/srcs/base')
files=sorted(p for top in ("lang/test","tests/compiler") for p in Path(top).rglob("*.g") if not p.name.endswith(".binary.g"))
with tempfile.TemporaryDirectory(dir=test.BUILD) as t:
    t=Path(t)
    C={'roots':lambda p:P.compare(p,B,["tests.hello.main","sys.home.main","nothing.main"]),'src':lambda p:P.identities(p,B),
       'seed':lambda p:P.identities(p,batch.SEED/"src"),'small':lambda p:P.small(p,t),'orders':lambda p:P.orders(p,B),'room':lambda p:P.room(p,B),'wide':lambda p:P.wide(p,t),'demand':lambda p:P.demand(p,t)}
    for i in range(3): C[f't{i}']=lambda p,i=i:P.texts(p,t,files[i::3])
    names=sys.argv[1:] or list(C)
    def go(n):
        try: return P.session(img,C[n])
        except Exception as e: return repr(e)
    with ThreadPoolExecutor() as ex: print(dict(zip(names,ex.map(go,names))))
