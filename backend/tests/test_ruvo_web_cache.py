import unittest

from app.api.ruvo_web import rewrite_bootstrap_js, rewrite_role_html
from app.config import settings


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
        self.assertIn(f'property="og:image" content="{settings.public_base_url}/app/icons/ruvo-order-512.png"', out)
        self.assertIn('property="og:image:width" content="512"', out)

    def test_role_html_customizes_og_tags_for_driver_id_and_escapes_html(self) -> None:
        sample = '<title>RUVO</title><meta name="description" content="Order food or manage deliveries with RUVO."></body>'
        out = rewrite_role_html(
            sample,
            "order",
            "abc1234567",
            driver_id=13,
            driver_name='Husny <"Fast">',
            dish_count=24,
        )
        self.assertIn(f'property="og:url" content="{settings.public_base_url}/app/order/?driver_id=13"', out)
        self.assertIn("Husny &lt;&quot;Fast&quot;&gt; — Live Menu | RUVO Order", out)
        self.assertIn("Browse 24 available dishes from Husny &lt;&quot;Fast&quot;&gt;", out)
        self.assertIn(f'property="og:image" content="{settings.public_base_url}/app/icons/ruvo-order-512.png"', out)

    def test_bootstrap_js_versions_main_dart_js(self) -> None:
        sample = '{"builds":[{"compileTarget":"dart2js","renderer":"canvaskit","mainJsPath":"main.dart.js"},{}]}'
        out = rewrite_bootstrap_js(sample, "abc1234567")
        self.assertIn('"mainJsPath":"main.dart.js?v=abc1234567"', out)


if __name__ == "__main__":
    unittest.main()
