import urllib.request
import urllib.error
import json
import os
import time

MODELS = [
    "openai/gpt-oss-120b",
    "qwen/qwen3.8-27b",
    "openai/gpt-oss-20b"
]

MAX_INPUT_TOKENS = 4096
MAX_OUTPUT_TOKENS = 1024
TIMEOUT = 10
LOCAL_FALLBACK_MODEL = "qwen3.5:9b"

def get_headers():
    api_key = os.getenv("GROQ_API_KEY")
    if not api_key:
        return None
    return {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json"
    }

def estimate_tokens(text):
    return len(text.encode("utf-8")) + 256

def call_ollama(model, prompt):
    url = "http://localhost:11434/api/generate"
    data = json.dumps({
        "model": model,
        "prompt": prompt,
        "stream": False,
        "options": {"num_predict": MAX_OUTPUT_TOKENS}
    }).encode('utf-8')
    
    req = urllib.request.Request(url, data=data, headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=300 if "localhost" in req.full_url else TIMEOUT) as response:
            res = json.loads(response.read().decode('utf-8'))
            return {"success": True, "model": model, "content": res.get("response", "")}
    except Exception:
        return {"success": False, "model": model, "error": "Local Ollama request failed"}

def call_groq(model, prompt):
    if os.getenv("RUVO_GROQ_FREE_VERIFIED") != "1":
        return {"success": False, "model": model, "error": "Free tier verification missing"}
        
    headers = get_headers()
    if not headers:
        return {"success": False, "model": model, "error": "Missing API key"}

    input_tokens = estimate_tokens(prompt)
    if input_tokens > MAX_INPUT_TOKENS:
        return {"success": False, "model": model, "error": "Input exceeds token budget"}

    url = "https://api.groq.com/openai/v1/chat/completions"
    payload = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "max_completion_tokens": 768 if model == "qwen/qwen3.8-27b" else MAX_OUTPUT_TOKENS
    }
    
    data = json.dumps(payload).encode('utf-8')
    req = urllib.request.Request(url, data=data, headers=headers)
    
    try:
        with urllib.request.urlopen(req, timeout=300 if "localhost" in req.full_url else TIMEOUT) as response:
            res = json.loads(response.read().decode('utf-8'))
            content = res.get("choices", [{}])[0].get("message", {}).get("content", "")
            return {"success": True, "model": model, "content": content}
    except urllib.error.HTTPError as e:
        if e.code == 429:
            return {"success": False, "model": model, "error": "rate_limited"}
        return {"success": False, "model": model, "error": f"HTTP {e.code}"}
    except Exception:
        return {"success": False, "model": model, "error": "Request failed"}

def generate(prompt, model=None):
    if model:
        if model.startswith("ollama/"):
            return call_ollama(model.replace("ollama/", ""), prompt)
        if model in MODELS:
            return call_groq(model, prompt)
        return {"success": False, "model": model, "error": "Unknown model"}

    for m in MODELS:
        res = call_groq(m, prompt)
        if res["success"]:
            return res
        if res.get("error") == "Input exceeds token budget":
            return res

    return call_ollama(LOCAL_FALLBACK_MODEL, prompt)

if __name__ == "__main__":
    result = generate("Hello world")
    print(json.dumps(result, indent=2))

