import os
import unittest
from unittest.mock import patch
import ruvo_provider_controller as controller


class ProviderTests(unittest.TestCase):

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
                controller.MODELS[0], "x" * 10000
            )
            self.assertFalse(result["success"])
            request.assert_not_called()


if __name__ == "__main__":
    unittest.main()
