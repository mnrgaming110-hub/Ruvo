import email.message
import json
import os
import tempfile
import unittest
import urllib.error
from pathlib import Path
from unittest.mock import patch
import ruvo_provider_controller as controller


class FakeResponse:
    status = 200

    def __init__(self, payload):
        self.payload = payload

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False

    def read(self, limit=-1):
        return json.dumps(self.payload).encode("utf-8")


PROVIDER_ENV_KEYS = (
    "RUVO_AGENT_GEMINI_API_KEY", "GROQ_API_KEY", "RUVO_GEMINI_FREE_VERIFIED",
    "RUVO_AI_FREE_QUOTA_VERIFIED", "RUVO_GROQ_FREE_VERIFIED",
    "RUVO_LOCAL_ENABLED", "RUVO_PROVIDER_STATE_FILE",
    "RUVO_PROVIDER_DAILY_CALLS", "RUVO_GEMINI_MODEL", "RUVO_OLLAMA_TIMEOUT",
)


class ProviderTests(unittest.TestCase):

    def setUp(self):
        controller._MEMORY_STATE.clear()
        # Hermeticity: CI jobs (e.g. CEO qualification) export real provider
        # env vars; never let them leak into mock-based tests.
        saved = {k: os.environ.pop(k) for k in PROVIDER_ENV_KEYS if k in os.environ}
        self.addCleanup(os.environ.update, saved)

    def test_token_estimation(self):
        self.assertGreater(
            controller.estimate_tokens("hello"),
            5
        )

    def test_free_tier_required(self):
        with patch.dict(os.environ, {
            "RUVO_GROQ_FREE_VERIFIED": "0"
        }):
            result = controller.call_groq(
                controller.MODELS[0], "test"
            )
            self.assertFalse(result["success"])

    def test_unknown_model(self):
        result = controller.generate(
            "test", "invalid-model"
        )
        self.assertFalse(result["success"])

    def test_provider_switching(self):
        responses = [
            {"success": False, "error": "rate_limited"},
            {"success": True, "content": "OK"}
        ]
        with patch.object(
            controller, "call_groq",
            side_effect=responses
        ) as mock:
            result = controller.generate("test")
            self.assertTrue(result["success"])
            self.assertEqual(mock.call_count, 2)

    def test_local_fallback(self):
        with patch.object(
            controller, "call_groq",
            return_value={
                "success": False,
                "error": "rate_limited"
            }
        ), patch.object(
            controller, "call_ollama",
            return_value={
                "success": True,
                "content": "LOCAL"
            }
        ) as local:
            result = controller.generate("test")
            self.assertTrue(result["success"])
            local.assert_called_once()

    def test_oversized_prompt(self):
        with patch.dict(os.environ, {
            "RUVO_GROQ_FREE_VERIFIED": "1",
            "GROQ_API_KEY": "test-only"
        }), patch(
            "urllib.request.urlopen"
        ) as request:
            result = controller.call_groq(
                controller.MODELS[0], "x" * 20000
            )
            self.assertFalse(result["success"])
            self.assertEqual(result["error"], "Input exceeds token budget")
            request.assert_not_called()

    def test_gemini_requires_verified_free_tier(self):
        env = {k: v for k, v in os.environ.items()
               if k not in ("RUVO_AGENT_GEMINI_API_KEY", "RUVO_GEMINI_FREE_VERIFIED",
                            "RUVO_AI_FREE_QUOTA_VERIFIED")}
        with patch.dict(os.environ, env, clear=True), patch(
                "urllib.request.urlopen") as request:
            result = controller.call_gemini(controller.GEMINI_MODEL, "test")
            self.assertFalse(result["success"])
            request.assert_not_called()

    def test_local_disabled_by_default(self):
        with patch.dict(os.environ, {"RUVO_LOCAL_ENABLED": "0"}), patch(
                "urllib.request.urlopen") as request:
            result = controller.call_ollama("qwen3.5:9b", "test")
            self.assertFalse(result["success"])
            request.assert_not_called()

    def test_generate_no_provider_configured(self):
        env = {k: v for k, v in os.environ.items()
               if k not in ("RUVO_AGENT_GEMINI_API_KEY", "GROQ_API_KEY",
                            "RUVO_GEMINI_FREE_VERIFIED", "RUVO_AI_FREE_QUOTA_VERIFIED",
                            "RUVO_GROQ_FREE_VERIFIED", "RUVO_LOCAL_ENABLED")}
        with patch.dict(os.environ, env, clear=True):
            result = controller.generate("test")
            self.assertFalse(result["success"])
            self.assertEqual(result["error"], "no free provider available")

    def test_daily_quota_cap_persists_and_blocks_network(self):
        payload = {"choices": [{"message": {"content": "OK"}}]}
        with tempfile.TemporaryDirectory() as tmp:
            state = str(Path(tmp) / "providers.json")
            env = {"RUVO_GROQ_FREE_VERIFIED": "1", "GROQ_API_KEY": "test-only",
                   "RUVO_PROVIDER_STATE_FILE": state, "RUVO_PROVIDER_DAILY_CALLS": "1"}
            with patch.dict(os.environ, env), patch(
                    "urllib.request.urlopen",
                    return_value=FakeResponse(payload)) as request:
                first = controller.call_groq(controller.MODELS[0], "test")
                second = controller.call_groq(controller.MODELS[1], "test")
            self.assertTrue(first["success"])
            self.assertFalse(second["success"])
            self.assertEqual(second["error"], "daily quota exhausted")
            self.assertEqual(request.call_count, 1)
            saved = json.loads(Path(state).read_text(encoding="utf-8"))
            self.assertEqual(saved["groq"]["calls"], 1)

    def test_429_sets_persisted_cooldown(self):
        headers = email.message.Message()
        headers["Retry-After"] = "120"
        error = urllib.error.HTTPError(
            "https://api.groq.com/openai/v1/chat/completions", 429,
            "Too Many Requests", headers, None)
        with tempfile.TemporaryDirectory() as tmp:
            state = str(Path(tmp) / "providers.json")
            env = {"RUVO_GROQ_FREE_VERIFIED": "1", "GROQ_API_KEY": "test-only",
                   "RUVO_PROVIDER_STATE_FILE": state}
            with patch.dict(os.environ, env), patch(
                    "urllib.request.urlopen", side_effect=error) as request:
                first = controller.call_groq(controller.MODELS[0], "test")
                second = controller.call_groq(controller.MODELS[0], "test")
            self.assertEqual(first["error"], "rate_limited")
            self.assertEqual(first["retry_after"], 120)
            self.assertEqual(second["error"], "rate_limited")
            self.assertGreater(second.get("retry_after", 0), 0)
            self.assertEqual(request.call_count, 1)

    def test_corrupt_quota_state_blocks_without_network(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp) / "providers.json"
            state.write_text("not json", encoding="utf-8")
            env = {"RUVO_GROQ_FREE_VERIFIED": "1", "GROQ_API_KEY": "test-only",
                   "RUVO_PROVIDER_STATE_FILE": str(state)}
            with patch.dict(os.environ, env), patch(
                    "urllib.request.urlopen") as request:
                result = controller.call_groq(controller.MODELS[0], "test")
            self.assertFalse(result["success"])
            self.assertEqual(result["error"], "quota state unavailable")
            request.assert_not_called()

    def test_gemini_attempted_before_groq_when_configured(self):
        with patch.object(controller, "call_gemini",
                          return_value={"success": False, "error": "rate_limited"}) as gemini, \
                patch.object(controller, "call_groq",
                             return_value={"success": True, "content": "OK"}) as groq:
            result = controller.generate("test")
            self.assertTrue(result["success"])
            gemini.assert_called_once()
            groq.assert_called_once()

    def test_configured_providers_never_leak_secrets(self):
        env = {"RUVO_AGENT_GEMINI_API_KEY": "secret-key-value",
               "RUVO_GEMINI_FREE_VERIFIED": "1", "GROQ_API_KEY": "groq-secret",
               "RUVO_GROQ_FREE_VERIFIED": "1"}
        with patch.dict(os.environ, env):
            summary = controller.configured_providers()
        self.assertEqual(summary, {"gemini": True, "groq": True, "ollama_local": False})
        self.assertNotIn("secret", json.dumps(summary))


if __name__ == "__main__":
    unittest.main()
