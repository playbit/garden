"""Run from a built Garden checkout with python3. Uses only disposable graph stores.
Exercises the existing Source merger, not the installed Home settings reader.
"""
import tempfile,subprocess
colors=dict(window='1E1E1E',text='F0F0F0',accent='2F6FD0',desktop='101418',title='C8CDD2',sky='26323C',highlight='00C8FF')
def make(record,changes):
 d=colors|changes
 if record: return 'type Palette = rec '+', '.join(k+' u32' for k in d)+'\nconst PALETTE Palette = Palette { '+', '.join('0x'+v for v in d.values())+' }\n'
 return ''.join('const '+k.upper()+' u32 = 0x'+v+'\n' for k,v in d.items())
for record,second in [(False,'desktop'),(True,'desktop'),(False,'accent'),(False,'window')]:
 with tempfile.TemporaryDirectory() as folder:
  def graph(*args,s="",ok=(0,)):
   r=subprocess.run(['_build/lang','graph',folder+'/store',*args],input=s,capture_output=True,text=True)
   assert r.returncode in ok,(args,r.returncode,r.stderr,r.stdout,s)
   return r.stdout.strip()
  graph('open','main','draft')
  graph('put','draft','appearance',s=make(record,{}))
  graph('put','draft','clock',s='const OFFSET_MINUTES int = -8 * 60\n')
  graph('check','draft')
  graph('commit','draft','seed')
  edits=[('anna',{'accent':'CC0000'}),('ben',{second:'00BB00'})]
  if second=='window':
   edits=[('anna',{'text':'777777'}),('ben',{'window':'777777'})]
  for b,edit in edits:
   graph('merge',b,'main')
   graph('open',b,'edit-'+b)
   graph('put','edit-'+b,'appearance',s=make(record,edit))
   graph('commit','edit-'+b,'change')
  graph('merge','main','anna')
  print(record,second,graph('merge','main','ben','proposal',ok=(0,3))[:115])
  if second=='window':
   graph('check','main')
   import struct
   def luminance(branch,k):
    h=graph('show',branch,'appearance.'+k).split('0x')[-1]
    assert len(h)==6 and h[:2]*3==h
    v=int(h[:2],16)/255
    linear=v/12.92 if v<=0.04045 else ((v+0.055)/1.055)**2.4
    return struct.unpack('e',struct.pack('e',linear))[0]+0.05
   for branch in ['anna','ben','main']:
    l=[luminance(branch,k) for k in ['TEXT','WINDOW']]
    ratio=max(l)/min(l)
    print(branch,'text/background ratio',round(ratio,2))
    assert ratio==1 if branch=='main' else ratio>=3
  elif not record and second=='desktop':
   graph('check','main')
   assert '0xCC0000' in graph('show','main','appearance.ACCENT')
   assert '0x00BB00' in graph('show','main','appearance.DESKTOP')
   print(graph('show','main','appearance.ACCENT'),graph('show','main','appearance.DESKTOP'))
   print(graph('diff','anna','main'))
  else:
   conflict=graph('conflicts','proposal')
   assert conflict.startswith('both appearance.'+('PALETTE' if record else 'ACCENT')+' ')
   print(conflict[:50])
