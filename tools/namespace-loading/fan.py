import sys,re; sys.path.insert(0,'tools/namespace-loading'); from pair import VM; import struct
from pathlib import Path
def framed(d):
    o=bytearray()
    for p,t in d.items(): p=p.encode();t=t.encode();o+=struct.pack('<II',len(p),len(t))+p+t;o+=bytes(-len(o)%8)
    return bytes(o)
P={'prelude.g':Path('_build/exp/srcs/base/prelude.g').read_text()}
v={k:VM(k) for k in('base','next')}; same=[]
for n in (1,250,500,1000):
    wide={**P,'app.g':'fn main = {\n'+''.join(f'  print (z.f{i}.v ())\n' for i in range(n))+'}\n',**{f'z/f{i}.g':f'fn v -> int = {i}\n' for i in range(n)}}
    deep={**P,**{f'z/f{i}.g':(f'fn v -> int = z.f{i+1}.v ()\n' if i+1<n else 'fn v -> int = 1\n') for i in range(n)}}
    dirs={**P,'app.g':'fn main = {\n'+''.join(f'  print (z.d{i}.e.v ())\n' for i in range(n))+'}\n',**{f'z/d{i}/e.g':f'fn v -> int = {i}\n' for i in range(n)}}
    for name,t,r in (('dirs',dirs,'app.main'),('wide',wide,'app.main'),('deep',deep,'z.f0.v')):
        for _ in range(3): a=[v[k].ask('x',[r],frames=framed(t)) for k in v]
        same.append((n,name,a[0]==a[1],a[0][0][0],a[0][0][1][:60] if a[0][0][0] else '',a[1][0][0]))
print(*same,sep='\n')
for k in v: print(k,[round((int(a)+int(b))/1000,1) for a,b in re.findall(r'prepare us open (\d+) roots (\d+)',v[k].close())][2::3])
