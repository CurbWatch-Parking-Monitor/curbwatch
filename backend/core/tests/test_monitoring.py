import os
from unittest.mock import Mock, patch

from django.test import SimpleTestCase

from config import monitoring


@patch("config.monitoring.sentry_sdk.init")
class MonitoringTests(SimpleTestCase):
    def test_missing_dsn_disables_monitoring(self, init):
        with patch.dict(os.environ, {"SENTRY_DSN": "  "}):
            monitoring.configure_sentry()
        init.assert_not_called()

    def test_only_explicit_production_enables_crons(self, init):
        for value in (None, "", "development", "prod", "production"):
            with self.subTest(value=value), patch.dict(os.environ, {"SENTRY_DSN": "test"}):
                if value is None:
                    os.environ.pop("SENTRY_ENVIRONMENT", None)
                else:
                    os.environ["SENTRY_ENVIRONMENT"] = value
                monitoring.configure_sentry()
                options = init.call_args.kwargs
                production = value == "production"
                self.assertEqual(
                    options["environment"], "production" if production else "development"
                )
                self.assertEqual(options["traces_sample_rate"], 0.1 if production else 1.0)
                celery = next(i for i in options["integrations"] if i.identifier == "celery")
                self.assertEqual(celery.monitor_beat_tasks, production)
                self.assertIn("^deliver$", celery.exclude_beat_tasks)
                self.assertFalse(options["data_collection"]["stack_frame_variables"])
                self.assertFalse(options["data_collection"]["http_bodies"])

    def test_builtin_exceptions_have_no_module(self, init):
        error = {"module": None, "type": "ValueError", "value": "development error"}
        event = {"environment": "development", "exception": {"values": [error]}}
        self.assertIs(monitoring._filter_error(event, {}), event)
        self.assertEqual(error["value"], "development error")

    def test_private_exception_values_are_removed(self, init):
        for context in ({"environment": "production"}, {"extra": {"celery-job": {}}}):
            error = {"type": "RuntimeError", "value": "private provider response"}
            event = {**context, "exception": {"values": [error]}}
            monitoring._filter_error(event, {})
            self.assertNotIn("private provider response", str(event))
            self.assertEqual(error["type"], "RuntimeError")

    def test_only_application_logs_pass(self, init):
        for name in ("core.tasks", "core.delivery", "core.monitoring", "httpx", "django.request"):
            record = {"attributes": {"logger.name": name}}
            self.assertEqual(
                monitoring._application_logs(record, {}),
                record if name.startswith("core.") else None,
            )

    def test_metrics_exclude_url_and_health_probes(self, init):
        response = Mock(status_code=503)
        middleware = monitoring.request_metrics(lambda request: response)
        with (
            patch("config.monitoring.sentry_sdk.is_initialized", return_value=True),
            patch("config.monitoring.sentry_sdk.metrics.count") as count,
        ):
            middleware(Mock(path="/health/"))
            count.assert_not_called()
            self.assertIs(middleware(Mock(path="/private/")), response)
            count.assert_called_once_with("curbwatch.http.responses", 1, attributes={"status": 503})
