"""Automatic free-provider selection with persistent quota and cooldown.

Fail-closed by design: a provider is only called when its API key is present
AND the operator has confirmed free-tier eligibility in the environment.
No retries: quota exhaustion or HTTP 429 moves to the next provider, records
a persisted cooldown, and never burns extra calls on a sick provider.
"""
import json
import math
import os
import re
import tempfile
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

MODELS = [
    "openai/gpt-oss-120b",
    "qwen/qwen3.8-27b",
    "openai/gpt-oss-20b"
]
GEMINI_MODEL = "gemini-flash-lite-latest"

MAX_INPUT_TOKENS = 4096
MAX_OUTPUT_TOKENS = 1024
TIMEOUT = 25
LOCAL_FALLBACK_MODEL = "qwen3.5:9b"
MAX_RESPONSE_BYTES = 262144
DEFAULT_DAILY_CALLS = 20
DEFAULT_COOLDOWN_SECONDS = 60
MAX_COOLDOWN_SECONDS = 3600

_SECRET_RE = re.compile(r"(?:AIza[\w-]{20,}|hlk_[\w-]+|gh[pousr]_[\w-]+|github_pat_[\w-]+)")
_MEMORY_STATE = {}


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def get_headers():
    api_key = os.getenv("GROQ_API_KEY")
    if not api_key:
        return None
    return {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json"
    }


def estimate_tokens(text):
    return math.ceil(len(text) / 4) + 16


def _redact(content, *secrets):
    for secret in secrets:
        if secret:
            content = content.replace(secret, "[redacted]")
    return _SECRET_RE.sub("[redacted]", content)


def _daily_cap():
    try:
        return min(max(int(os.getenv("RUVO_PROVIDER_DAILY_CALLS", "")), 1), 10000)
    except ValueError:
        return DEFAULT_DAILY_CALLS


def _state_path():
    return os.getenv("RUVO_PROVIDER_STATE_FILE", "")


def load_state():
    path = _state_path()
    if not path:
        return _MEMORY_STATE
    target = Path(path)
    if not target.exists():
        return {}
    if target.stat().st_size > 65536:
        raise ValueError("provider state too large")
    data = json.loads(target.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError("invalid provider state")
    for entry in data.values():
        if not isinstance(entry, dict) or not isinstance(entry.get("day"), str) \
                or not isinstance(entry.get("calls"), int) \
                or not isinstance(entry.get("cooldown_until"), (int, float)):
            raise ValueError("invalid provider state entry")
    return data


def save_state(state):
    path = _state_path()
    if not path:
        return
    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix=".ruvo-provider-", dir=str(target.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            json.dump(state, stream, sort_keys=True)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, target)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def _reserve(provider):
    """Consume one daily call slot; return an error dict or None."""
    try:
        state = load_state()
    except (OSError, ValueError):
        return {"success": False, "model": None, "error": "quota state unavailable"}
    today = datetime.now(timezone.utc).date().isoformat()
    entry = state.get(provider)
    if entry is None or entry.get("day") != today:
        entry = {"day": today, "calls": 0, "cooldown_until": 0}
        state[provider] = entry
    now = time.time()
    if entry["cooldown_until"] > now:
        return {"success": False, "model": None, "error": "rate_limited",
                "retry_after": int(entry["cooldown_until"] - now) + 1}
    if entry["calls"] >= _daily_cap():
        return {"success": False, "model": None, "error": "daily quota exhausted"}
    entry["calls"] += 1
    try:
        save_state(state)
    except OSError:
        entry["calls"] -= 1
        return {"success": False, "model": None, "error": "quota state unavailable"}
    return None


def _set_cooldown(provider, seconds):
    try:
        state = load_state()
    except (OSError, ValueError):
        return
    today = datetime.now(timezone.utc).date().isoformat()
    entry = state.get(provider) or {"day": today, "calls": 0, "cooldown_until": 0}
    if entry.get("day") != today:
        entry = {"day": today, "calls": 0, "cooldown_until": 0}
    entry["cooldown_until"] = time.time() + min(max(int(seconds), 1), MAX_COOLDOWN_SECONDS)
    state[provider] = entry
    try:
        save_state(state)
    except OSError:
        pass


def _retry_after(exc):
    headers = getattr(exc, "headers", None) or getattr(exc, "hdrs", None)
    value = headers.get("Retry-After") if headers is not None else None
    try:
        return min(max(int(value), 1), MAX_COOLDOWN_SECONDS)
    except (TypeError, ValueError):
        return DEFAULT_COOLDOWN_SECONDS


def _read_capped(response):
    raw = response.read(MAX_RESPONSE_BYTES + 1)
    if len(raw) > MAX_RESPONSE_BYTES:
        return None
    return json.loads(raw.decode("utf-8"))


def _opener():
    return urllib.request.build_opener(_NoRedirect()).open


def gemini_verified():
    return os.getenv("RUVO_GEMINI_FREE_VERIFIED") == "1" or \
        os.getenv("RUVO_AI_FREE_QUOTA_VERIFIED") == "true"


def groq_verified():
    return os.getenv("RUVO_GROQ_FREE_VERIFIED") == "1"


def local_enabled():
    return os.getenv("RUVO_LOCAL_ENABLED") == "1"


def configured_providers():
    return {
        "gemini": bool(os.getenv("RUVO_AGENT_GEMINI_API_KEY")) and gemini_verified(),
        "groq": bool(os.getenv("GROQ_API_KEY")) and groq_verified(),
        "ollama_local": local_enabled(),
    }


def call_ollama(model, prompt):
    if not local_enabled():
        return {"success": False, "model": model, "error": "Local provider not enabled"}
    blocked = _reserve("ollama")
    if blocked:
        blocked["model"] = model
        return blocked
    try:
        timeout = min(max(int(os.getenv("RUVO_OLLAMA_TIMEOUT", "120")), 1), 300)
    except ValueError:
        timeout = 120
    data = json.dumps({
        "model": model,
        "prompt": prompt,
        "stream": False,
        "options": {"num_predict": MAX_OUTPUT_TOKENS}
    }).encode("utf-8")
    req = urllib.request.Request("http://127.0.0.1:11434/api/generate", data=data,
                                 headers={"Content-Type": "application/json"})
    try:
        with _opener()(req, timeout=timeout) as response:
            res = _read_capped(response)
            if res is None:
                return {"success": False, "model": model, "error": "response limit"}
            return {"success": True, "model": model, "content": _redact(res.get("response", ""))}
    except Exception:
        return {"success": False, "model": model, "error": "Local Ollama request failed"}


def call_gemini(model, prompt):
    if not gemini_verified():
        return {"success": False, "model": model, "error": "Free tier verification missing"}
    key = os.getenv("RUVO_AGENT_GEMINI_API_KEY", "")
    if not key:
        return {"success": False, "model": model, "error": "Missing API key"}
    if estimate_tokens(prompt) > MAX_INPUT_TOKENS:
        return {"success": False, "model": model, "error": "Input exceeds token budget"}
    blocked = _reserve("gemini")
    if blocked:
        blocked["model"] = model
        return blocked
    body = {"contents": [{"parts": [{"text": prompt}]}],
            "generationConfig": {"maxOutputTokens": MAX_OUTPUT_TOKENS, "temperature": 0.3}}
    req = urllib.request.Request(
        "https://generativelanguage.googleapis.com/v1beta/models/" + model + ":generateContent",
        data=json.dumps(body).encode("utf-8"), method="POST",
        headers={"x-goog-api-key": key, "Content-Type": "application/json"})
    try:
        with _opener()(req, timeout=TIMEOUT) as response:
            data = _read_capped(response)
            if data is None:
                return {"success": False, "model": model, "error": "response limit"}
        parts = data["candidates"][0]["content"]["parts"]
        content = " ".join(x.get("text", "") for x in parts if isinstance(x, dict))
        return {"success": True, "model": model, "content": _redact(content, key)}
    except urllib.error.HTTPError as exc:
        if exc.code == 429:
            delay = _retry_after(exc)
            _set_cooldown("gemini", delay)
            return {"success": False, "model": model, "error": "rate_limited", "retry_after": delay}
        return {"success": False, "model": model, "error": f"HTTP {exc.code}"}
    except Exception:
        return {"success": False, "model": model, "error": "Request failed"}


def call_groq(model, prompt):
    if not groq_verified():
        return {"success": False, "model": model, "error": "Free tier verification missing"}

    headers = get_headers()
    if not headers:
        return {"success": False, "model": model, "error": "Missing API key"}

    if estimate_tokens(prompt) > MAX_INPUT_TOKENS:
        return {"success": False, "model": model, "error": "Input exceeds token budget"}

    blocked = _reserve("groq")
    if blocked:
        blocked["model"] = model
        return blocked

    payload = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "max_completion_tokens": MAX_OUTPUT_TOKENS
    }
    data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request("https://api.groq.com/openai/v1/chat/completions",
                                 data=data, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT) as response:
            res = _read_capped(response)
            if res is None:
                return {"success": False, "model": model, "error": "response limit"}
            content = res.get("choices", [{}])[0].get("message", {}).get("content", "")
            return {"success": True, "model": model,
                    "content": _redact(content, os.getenv("GROQ_API_KEY", ""))}
    except urllib.error.HTTPError as e:
        if e.code == 429:
            delay = _retry_after(e)
            _set_cooldown("groq", delay)
            return {"success": False, "model": model, "error": "rate_limited", "retry_after": delay}
        return {"success": False, "model": model, "error": f"HTTP {e.code}"}
    except Exception:
        return {"success": False, "model": model, "error": "Request failed"}


def generate(prompt, model=None):
    if estimate_tokens(prompt) > MAX_INPUT_TOKENS:
        return {"success": False, "model": model, "error": "Input exceeds token budget"}
    if model:
        if model.startswith("ollama/"):
            return call_ollama(model.replace("ollama/", "", 1), prompt)
        if model.startswith("gemini/"):
            return call_gemini(model.replace("gemini/", "", 1) or GEMINI_MODEL, prompt)
        if model == GEMINI_MODEL:
            return call_gemini(model, prompt)
        if model in MODELS:
            return call_groq(model, prompt)
        return {"success": False, "model": model, "error": "Unknown model"}

    def attempts():
        yield call_gemini(os.getenv("RUVO_GEMINI_MODEL", GEMINI_MODEL), prompt)
        for m in MODELS:
            yield call_groq(m, prompt)

    last = None
    for res in attempts():
        if res["success"]:
            return res
        if res.get("error") == "Input exceeds token budget":
            return res
        last = res
    local = call_ollama(LOCAL_FALLBACK_MODEL, prompt)
    if local["success"]:
        return local
    if local.get("error") not in (None, "Local provider not enabled"):
        last = local
    if last is not None and last.get("error") not in (
            "Missing API key", "Free tier verification missing"):
        return last
    return {"success": False, "model": None, "error": "no free provider available"}


if __name__ == "__main__":
    print(json.dumps(generate("Hello world"), indent=2))
