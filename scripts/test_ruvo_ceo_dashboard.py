import unittest
from ruvo_ceo_dashboard import render

class DashboardTests(unittest.TestCase):
    def test_escapes_and_excludes_unsafe_links(self):
        task={"id":"x","title":"<script>alert(1)</script>","status":"verified","dependencies":[],"lock":None,"evidence":[{"url":"javascript:alert(1)"}]}
        result=render({"TASK_REGISTRY.json":{"tasks":[task]}})
        self.assertIn("&lt;script&gt;",result)
        self.assertNotIn("javascript:",result)
        self.assertIn("Verified registered tasks: 1 / 1",result)
