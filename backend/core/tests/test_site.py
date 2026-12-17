import os
from unittest.mock import patch
from urllib.parse import urljoin

from django.test import SimpleTestCase, override_settings


class PublicSiteTests(SimpleTestCase):
    def test_in_app_policies_are_public_text_without_link_targets(self):
        docs = self.client.get("/api/v1/legal/").json()
        self.assertEqual(docs, self.client.get("/api/v1/web/legal/").json())
        self.assertEqual(set(docs), {"terms", "privacy"})
        for blocks in docs.values():
            self.assertTrue(blocks[0]["text"].startswith("Last updated"))
            self.assertIn("h2", {block["kind"] for block in blocks})
            text = " ".join(block["text"] for block in blocks)
            self.assertIn("hello@curbwatch.io", text)
            self.assertIn("Monitoring notifications", text)
            self.assertNotRegex(text, r"https?://|mailto:|<a |Back to home")
        self.assertIn("li", {block["kind"] for block in docs["privacy"]})

    def test_pages_without_an_account(self):
        for path, heading in [
            ("/", "Know the block"),
            ("/privacy/", "Privacy Policy"),
            ("/terms/", "Terms and Conditions"),
            ("/support/", "iPhone support"),
        ]:
            with self.subTest(path=path):
                response = self.client.get(path)
                self.assertEqual(response.status_code, 200)
                self.assertEqual(response["Content-Type"].split(";")[0], "text/html")
                html = b"".join(response.streaming_content).decode()
                self.assertIn(f"<h1>{heading}", html)
                self.assertIn("monitoring.js", html)
                self.assertIn("privacy/index.html", html)
                self.assertIn("terms/index.html", html)
                self.assertIn("contact/index.html", html)
                if path != "/":
                    self.assertIn("mailto:hello@curbwatch.io", html)
                else:
                    self.assertIn('href="app/login/"', html)
                    self.assertIn('href="app/signup/"', html)
                    invite = 'href="https://testflight.apple.com/join/2WeyqEsX"'
                    self.assertEqual(html.count(invite), 2)
                    self.assertIn("Join iOS beta", html)

    @override_settings(WEB_ORIGIN="https://app.example.org")
    def test_account_links_use_app_origin(self):
        for mode in ("login", "signup"):
            response = self.client.get(f"/app/{mode}/?next=https://other.invalid")
            self.assertEqual(response.status_code, 302)
            self.assertEqual(response["Location"], f"https://app.example.org/#{mode}")
            self.assertIn("no-store", response["Cache-Control"])
        self.assertEqual(self.client.get("/app/other/").status_code, 404)

    @override_settings(WEB_ORIGIN="https://app.curbwatch.io", WEB_PORT=4180)
    def test_default_and_local_account_links(self):
        login = self.client.get("/app/login/")
        self.assertEqual(login["Location"], "https://app.curbwatch.io/#login")
        response = self.client.get("/app/signup/", HTTP_HOST="localhost:8086")
        self.assertEqual(response["Location"], "http://localhost:4180/#signup")

    def test_static_links_and_assets(self):
        # The same relative links work on disk and through WhiteNoise.
        for page in ("", "privacy/", "terms/", "support/", "contact/"):
            with self.subTest(page=page):
                url = f"/{page}index.html"
                response = self.client.get(url)
                self.assertIn(response.status_code, (301, 302))
                self.assertEqual(urljoin(url, response["Location"]), f"/{page}")
        for asset in (
            "contact/form.js",
            "contact/form.css",
            "style.css",
            "theme.js",
            "demo.js",
            "monitoring.js",
            "logo.svg",
            "fonts/inter.woff2",
        ):
            with self.subTest(asset=asset):
                self.assertEqual(self.client.head(f"/{asset}").status_code, 200)

    def test_contact_page_omits_analytics(self):
        response = self.client.get("/contact/")
        self.assertEqual(response.status_code, 200)
        html = b"".join(response.streaming_content).decode()
        self.assertIn("<h1>Contact us</h1>", html)
        self.assertIn("Report abuse", html)
        self.assertNotIn("monitoring.js", html)

    @patch.dict(os.environ, {"SENTRY_DSN": "server-only", "SENTRY_AUTH_TOKEN": "private"})
    def test_browser_monitoring_only_exposes_public_settings(self):
        for invalid in ("", "invalid", "https://public:secret@example.invalid/1"):
            with patch.dict(os.environ, SENTRY_LANDING_DSN=invalid):
                self.assertEqual(self.client.get("/site-config.json").json(), {})

        dsn = "https://public@example.invalid/1"
        with patch.dict(
            os.environ,
            SENTRY_LANDING_DSN=dsn,
            SENTRY_ENVIRONMENT="development",
            SENTRY_LANDING_RELEASE="",
        ):
            response = self.client.get("/site-config.json")
            self.assertIn("no-store", response["Cache-Control"])
            self.assertEqual(
                response.json(),
                {
                    "dsn": dsn,
                    "environment": "development",
                },
            )
            with patch.dict(
                os.environ, SENTRY_ENVIRONMENT="production", SENTRY_LANDING_RELEASE="web@1"
            ):
                self.assertEqual(
                    self.client.get("/site-config.json").json(),
                    {
                        "dsn": dsn,
                        "environment": "production",
                        "release": "web@1",
                    },
                )

    def test_web_monitoring_is_public_uncached_and_separate(self):
        web = "https://client@o1.ingest.us.sentry.io/1"
        landing = "https://landing@example.invalid/2"
        with patch.dict(
            os.environ,
            SENTRY_DSN="https://backend@o1.ingest.us.sentry.io/3",
            SENTRY_LANDING_DSN=landing,
            SENTRY_WEB_DSN=web,
            SENTRY_ENVIRONMENT="production",
            SENTRY_WEB_RELEASE="curbwatch-web@1",
        ):
            response = self.client.get("/web-config.json")
            self.assertIn("no-store", response["Cache-Control"])
            self.assertEqual(
                response.json(),
                {"dsn": web, "environment": "production", "release": "curbwatch-web@1"},
            )
            self.assertEqual(self.client.get("/site-config.json").json()["dsn"], landing)
            for invalid in ("", "invalid", web.replace("client", "client:secret"), landing):
                with self.subTest(dsn=invalid), patch.dict(os.environ, SENTRY_WEB_DSN=invalid):
                    self.assertEqual(self.client.get("/web-config.json").json(), {})

    def test_missing_page_links_work_from_nested_paths(self):
        response = self.client.get("/missing/parking/spot/")
        self.assertContains(response, "You’ve been<br><span>curbstopped.</span>", status_code=404)
        self.assertContains(response, "We’ll let you off with a warning.", status_code=404)
        self.assertContains(response, "<strong>404</strong>", status_code=404)
        for link in (
            'href="/"',
            'href="/style.css"',
            'src="/theme.js"',
            'href="/privacy/"',
            'href="/terms/"',
        ):
            self.assertContains(response, link, status_code=404)

    def test_non_html_request_skips_the_website(self):
        response = self.client.get("/missing/", HTTP_ACCEPT="application/json")
        self.assertNotContains(response, "curbstopped", status_code=404)

    def test_site_does_not_replace_api_routes(self):
        for url in ("/api/v1/unknown/", "/api/v1/web/unknown/", "/api/public/v1/unknown/"):
            self.assertNotContains(self.client.get(url), "curbstopped", status_code=404)
        self.assertEqual(self.client.get("/backend/config/settings.py").status_code, 404)
        self.assertEqual(self.client.get("/admin/").status_code, 302)
