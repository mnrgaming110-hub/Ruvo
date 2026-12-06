import unittest

from app.api.ruvo_web import rewrite_bootstrap_js, rewrite_role_html


class RuvoWebCacheBustTests(unittest.TestCase):
    def test_role_html_injects_version_query_on_scripts_and_manifest(self) -> None:
        sample = (
            '<body>'
            '<title>RUVO</title>'
            '<meta name="apple-mobile-web-app-title" content="RUVO">'
            '<link rel="manifest" href="manifest.json">'
            '<script src="ruvo-push.js"></script>'
            '<script src="flutter_bootstrap.js" async></script>'
            '</body>'
        )
        out = rewrite_role_html(sample, "order", "abc1234567")
        self.assertIn("<title>RUVO Order</title>", out)
        self.assertIn('href="/app/order/manifest.json?v=abc1234567"', out)
        self.assertIn('src="ruvo-push.js?v=abc1234567"', out)
        self.assertIn('src="flutter_bootstrap.js?v=abc1234567"', out)
        self.assertIn("/app/version.json?t=", out)
        self.assertIn("addEventListener('online'", out)
        self.assertIn("visibilitychange", out)

    def test_bootstrap_js_versions_main_dart_js(self) -> None:
        sample = '{"builds":[{"compileTarget":"dart2js","renderer":"canvaskit","mainJsPath":"main.dart.js"},{}]}'
        out = rewrite_bootstrap_js(sample, "abc1234567")
        self.assertIn('"mainJsPath":"main.dart.js?v=abc1234567"', out)


if __name__ == "__main__":
    unittest.main()
