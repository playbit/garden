"""Home's account entry, for the tests that sign in and out.

Home names the account only in a window's + menu, in its last entry:
the name when signed in, "Sign in" when not. That entry opens the
sign-in dialog (tests/desktop/recovery.py select_window). `garden` is
the test's CLI, called garden(op, *words) for one instance's output."""
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tests"))
from desktop.recovery import select_window, wait, window_menu

# What the dialog shows while it is up: Cancel, or what it is waiting for.
DIALOG = ('"Cancel"', '"Signing in..."', '"Signing out..."')


def closed(garden, timeout=30):
    """Wait until the sign-in dialog, which covers the + button, is gone."""
    drawn = ""
    def gone():
        nonlocal drawn
        drawn = garden("tree")  # one frame for all three words
        return not any(word in drawn for word in DIALOG)
    try:
        wait(gone, "the sign-in dialog to close", timeout)
    except RuntimeError as error:
        if not str(error).startswith("timed out waiting for "):
            raise  # the CLI or the key check failed, not the wait
        # The dialog says what it waits for, or why it stopped. An address on
        # screen can be a real account's and stays out of the output.
        read = [word for word in re.findall(chr(34) + "(.*)" + chr(34), drawn) if "@" not in word]
        raise RuntimeError(f"{error}; the screen reads {read}") from None


def account(garden, text, timeout=30):
    """Wait until the account entry reads `text`."""
    closed(garden, timeout)
    window_menu(garden)
    # Only the menu's surface: a caption can have the same name.
    entry = re.compile(r' glyph-run at [^\n]* visible [^\n]*"' + re.escape(text) + '"')
    menu = ""
    def reads():
        nonlocal menu
        menu = garden("tree").partition(" surface at ")[2]
        return entry.search(menu)
    try:
        wait(reads, f"the + menu to read {text!r}", timeout)
    except RuntimeError as error:
        if not str(error).startswith("timed out waiting for "):
            raise  # the CLI or the key check failed, not the wait
        drawn = re.findall(r'"(.*)"', menu)
        raise RuntimeError(f"{error}; it reads {drawn}") from None
    garden("input", "key 1 down", "key 1 up")  # Escape
    wait(lambda: " surface at " not in garden("tree"), "the + menu to close")
