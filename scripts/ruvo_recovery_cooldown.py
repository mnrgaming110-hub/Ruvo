"""Persistent recovery cooldown and duplicate attempt protection."""
import os
import time
from pathlib import Path

COOLDOWN_SECONDS = 3600
STATE = Path.home() / ".ruvo-recovery" / "last_attempt"


def reserve_attempt(path=STATE, now=None):
    now = time.time() if now is None else now
    path.parent.mkdir(parents=True, exist_ok=True)
    lock = path.with_suffix(".lock")

    try:
        fd = os.open(lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    except FileExistsError:
        return False

    os.close(fd)

    try:
        if path.exists():
            try:
                last = float(path.read_text().strip())
                if not (0 <= last <= now):
                    return False
                if now - last < COOLDOWN_SECONDS:
                    return False
            except (ValueError, OSError):
                return False

        temp = path.with_suffix(".tmp")
        temp.write_text(str(now))
        os.replace(temp, path)
        return True
    finally:
        lock.unlink(missing_ok=True)
