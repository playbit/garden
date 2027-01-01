"""Run a check, unless an equal one has passed in another tree of this person.

python3 tools/check-once.py BUILD PROGRAM ARGUMENT...

BUILD is the process id of the build that wants the check. The check ends with
it, also when only the build is killed: make tells its shells at most.

Equal is the same bytes of PROGRAM and the same arguments in the same order,
where one that names a file also stands for its bytes. So PROGRAM must decide
by these alone, and its build must give the same bytes in every tree. An equal
check that runs already is waited for. If it fails, this one runs, so each tree
sees the failure itself. A check that differs in anything does not wait.

Passes are kept with the shared programs (tools/program_cache.py), where the
ones unused for longest make room. Set GARDEN_PROGRAM_CACHE to nothing to run
every check, as CI does.
"""
from fcntl import LOCK_EX, LOCK_NB, lockf
from hashlib import sha256
import os
import select
import signal
import subprocess
import sys
import threading
import time

from program_cache import Cache, warn


def key(command):
    """Names the check. The program's own path is no part of it."""
    digest = sha256(b"check\0")
    for i, text in enumerate(command):
        data = None
        if i == 0 or os.path.isfile(text):
            with open(text, "rb") as file:
                data = sha256(file.read()).hexdigest()
        digest.update(repr((text if i else "", data)).encode())
    return digest.hexdigest()


ended = 0  # the signal that ended this process
starting = False  # a program that may run already and has no name here yet


def end(number, _):
    """Once, so that another signal does not end the killing of the program."""
    global ended
    if not ended:
        ended = number
        if not starting:
            sys.exit(128 + number)


def run(command):
    """The command's status. It gets the keyboard's interrupt itself."""
    global starting
    starting = True
    program = subprocess.Popen(command)
    try:
        starting = False
        if ended:
            sys.exit(128 + ended)
        status = program.wait()
    except SystemExit:
        program.kill()
        program.wait()
        raise
    return status if status >= 0 else 128 - status


def end_with(build):
    """Ends this process as SIGTERM does once the build is gone."""
    if build != 1:  # as the shell says of a make that was gone before it
        # This waits. For one that is gone already it gives an error's event at once.
        select.kqueue().control([select.kevent(build, select.KQ_FILTER_PROC, select.KQ_EV_ADD, select.KQ_NOTE_EXIT)], 1)
    while True:  # one may come just before a call that blocks
        signal.pthread_kill(threading.main_thread().ident, signal.SIGTERM)
        time.sleep(1)


def main(command):
    cache = Cache.open()
    if not cache.path:
        return run(command)
    name = key(command)

    lock = None
    try:
        # One byte of the file for each check, far past its end. The kernel
        # lets go of it with this process.
        lock = os.open(cache.path / "checks", os.O_RDWR | os.O_CREAT, 0o600)
        byte = int(name[:15], 16)
        try:
            lockf(lock, LOCK_EX | LOCK_NB, 1, byte)
        except BlockingIOError:
            print(f"{command[0]} waits for the same check, which runs already", file=sys.stderr, flush=True)
            lockf(lock, LOCK_EX, 1, byte)
    except OSError as error:
        warn(error)
    try:
        where = cache.get(name)
        # A file may have been edited while this one waited.
        if where is not None and key(command) == name:
            print(f"{' '.join(command)[:60]}: passed in {where.decode()}", file=sys.stderr, flush=True)
            return 0
        status = run(command)
        # A build in this tree may have replaced a file since.
        if status == 0 and key(command) == name:
            cache.put({name: os.getcwd().encode()})
        return status
    finally:
        if lock is not None:
            os.close(lock)


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        if signal.getsignal(number) != signal.SIG_IGN:  # as under nohup
            signal.signal(number, signal.SIG_DFL if number == signal.SIGINT else end)
    threading.Thread(target=end_with, args=(int(sys.argv[1]),), daemon=True).start()
    sys.exit(main(sys.argv[2:]))
