"""What a boot directory of run.py says of its boot, for whoever did not start it."""
import fcntl
import json
import subprocess


def running(run):
    """run.py holds its lock for as long as it lives."""
    try:
        with open(run / "lock") as lock:
            fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
        return False
    except FileNotFoundError:
        return False
    except BlockingIOError:
        return True


def state(run):
    try:
        return json.loads((run / "state.json").read_text())
    except (OSError, ValueError):
        return {}


def orphan(run):
    """The VM of a runner that was killed. It keeps its memory and its store.
    Its command line names this boot, also when nobody wrote its number down.
    Who just reads the configuration is none."""
    if running(run) or not (run / "config.json").exists():
        return None
    ps = subprocess.run(["ps", "-axww", "-o", "pid=,command="], capture_output=True, text=True, check=True)
    vm = f"--config-file {run.resolve() / 'config.json'}"
    return next((int(line.split()[0]) for line in ps.stdout.splitlines() if line.endswith(vm)), None)
