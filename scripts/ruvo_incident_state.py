"""Local incident transition tracking. No cloud writes or paid notifications."""
from pathlib import Path
import json
import os
import tempfile

def transitions(previous, results):
    state = dict(previous)
    events = []
    for name, ok, _ in results:
        current = "healthy" if ok else "unverified"
        before = previous.get(name)
        if current == "unverified" and before != current:
            events.append((name, "outage"))
        elif current == "healthy" and before == "unverified":
            events.append((name, "recovery"))
        state[name] = current
    return state, events

def load(path):
    path = Path(path)
    if not path.exists():
        return {}
    if path.stat().st_size > 65536:
        raise ValueError("Incident state too large")
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict) or any(not isinstance(k, str) or v not in ("healthy", "unverified") for k, v in data.items()):
        raise ValueError("Invalid incident state")
    return data

def save(path, state):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix=".ruvo-incident-", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            json.dump(state, stream, sort_keys=True)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)

def deliver(previous, results, send):
    """Keep a transition pending if delivery fails; no repeated sends after confirmed delivery."""
    desired, events = transitions(previous, results)
    if not events:
        return desired, True
    text = "\n".join("RUVO " + kind + ": " + name for name, kind in events)
    if send(text):
        return desired, True
    for name, _ in events:
        if name in previous:
            desired[name] = previous[name]
        else:
            desired.pop(name, None)
    return desired, False
