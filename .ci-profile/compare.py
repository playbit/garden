import os, subprocess,sys,time
from pathlib import Path
root=Path(__file__).resolve().parent
name=sys.argv[1]
d=root/name; d.mkdir()
env=dict(os.environ, CI="true", GITHUB_ACTIONS="true", RUNNER_ENVIRONMENT="self-hosted", PATH="/opt/homebrew/opt/make/bin:/opt/homebrew/bin:"+os.environ["PATH"])
def run(args): subprocess.run(args,cwd=d,env=env,check=True)
run(["tar","-xzf",root/"source.tgz"]); run(["git","init","-q"]); run(["git","add","."])
def timed(args,which):
    (root/(name+"."+which+".start")).write_text(str(time.clock_gettime_ns(time.CLOCK_MONOTONIC)))
    start=time.monotonic()
    with (root/(name+"."+which+".log")).open("w") as f:
        proc=subprocess.Popen(args,cwd=d,env=env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
        for s in proc.stdout:
            f.write(f"{time.monotonic()-start:.4f} "+s.decode(errors="replace"))
        if proc.wait(): raise SystemExit(proc.returncode)
    return time.monotonic()-start
make="/opt/homebrew/opt/make/bin/gmake"
if name.startswith("trace"):
    exec((root/"setup.py").read_text())
if name.startswith("cached"):
    exec((root/"extra-setup.py").read_text())
print(name,"load",os.getloadavg(),flush=True)
print(name,"lang",timed([make,"_build/lang"],"lang"),flush=True)
print(name,"format",timed(["./tools/format.sh","--dry-run"],"format"),flush=True)
if name.startswith("trace"):
    exec((root/"activate.py").read_text())
if name.startswith("cached"):
    exec((root/"extra-activate.py").read_text())
print(name,"tests",timed([make,"-j14","test-host","test-lang-docs"],"tests"),flush=True)
