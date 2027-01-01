import sys,re; sys.path.insert(0,'tools/namespace-loading'); sys.path.insert(0,'tests/compiler'); from pair import VM; import prepare as P
from pathlib import Path
pre=Path('_build/exp/srcs/base/prelude.g').read_text(); L=P.LONG
for k in sys.argv[1:]:
    v=VM(k)
    for n in (1000,2000,4000,8000):
        f={'prelude.g':pre,'app.g':f"fn main = {{\n  use {L.replace('/','.')}\n"+"  z.value ()\n"*n+"}\n",L+'.g':'fn value = {}\n'}
        r=v.ask('x',['app.main'],frames=P.framed(f)); print(k,n,r[0][0],len(r[0][1]),round(v.took,2),flush=True)
    print([l for l in v.close().splitlines() if l.startswith('counts')])
