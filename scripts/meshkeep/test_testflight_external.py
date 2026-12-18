#!/usr/bin/env python3
"""Tests for the App Store processing wait in testflight_external.py."""
import contextlib
import io
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testflight_external as tf  # noqa: E402


class FakeClock:
    def __init__(self):
        self.now = 0
        self.sleeps = []

    def clock(self):
        return self.now

    def sleep(self, seconds):
        self.sleeps.append(seconds)
        self.now += seconds


class FakeAPI:
    def __init__(self, *responses):
        self.responses = list(responses)
        self.calls = []

    def __call__(self, method, path, body=None, query=None, ok_404=False):
        self.calls.append((method, path, query))
        if len(self.responses) > 1:
            return self.responses.pop(0)
        return self.responses[0]


def build(state, build_id="build-1", number="45"):
    if state is None:
        return {"data": []}
    return {"data": [{"id": build_id, "attributes": {
        "processingState": state, "version": number}}]}


class WaitForProcessedBuildTest(unittest.TestCase):
    def wait(self, api, timeout=tf.PROCESSING_TIMEOUT_SECONDS, interval=tf.PROCESSING_POLL_SECONDS):
        clock = FakeClock()
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            result = tf.wait_for_processed_build(
                "app-1", "1.2.3", fetch=api, clock=clock.clock, sleep=clock.sleep,
                timeout=timeout, interval=interval)
        return result, clock, out.getvalue()

    def wait_failure(self, api, timeout=tf.PROCESSING_TIMEOUT_SECONDS, interval=tf.PROCESSING_POLL_SECONDS):
        clock = FakeClock()
        out = io.StringIO()
        err = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            with self.assertRaises(SystemExit) as cm:
                tf.wait_for_processed_build(
                    "app-1", "1.2.3", fetch=api, clock=clock.clock, sleep=clock.sleep,
                    timeout=timeout, interval=interval)
        return str(cm.exception.code), clock, out.getvalue() + err.getvalue()

    def test_valid_build_returns_without_sleeping(self):
        api = FakeAPI(build("VALID"))
        result, clock, out = self.wait(api)
        self.assertEqual(result, "build-1")
        self.assertEqual(clock.sleeps, [])
        self.assertEqual(len(api.calls), 1)
        self.assertEqual(api.calls[0][1], "/v1/builds")
        self.assertEqual(api.calls[0][2]["filter[preReleaseVersion.version]"], "1.2.3")
        self.assertNotIn("filter[processingState]", api.calls[0][2])
        self.assertIn("Using build 45 of version 1.2.3.", out)

    def test_waits_through_processing_until_valid(self):
        api = FakeAPI(build("PROCESSING"), build("PROCESSING"), build("VALID", build_id="build-7"))
        result, clock, _ = self.wait(api)
        self.assertEqual(result, "build-7")
        self.assertEqual(len(api.calls), 3)
        self.assertEqual(clock.sleeps, [60, 60])
        self.assertEqual(clock.now, 120)

    def test_waits_while_build_is_not_yet_visible(self):
        api = FakeAPI(build(None), build("VALID"))
        result, clock, _ = self.wait(api)
        self.assertEqual(result, "build-1")
        self.assertEqual(clock.sleeps, [60])

    def test_failed_processing_exits_immediately(self):
        api = FakeAPI(build("FAILED"))
        message, clock, _ = self.wait_failure(api)
        self.assertEqual(clock.sleeps, [])
        self.assertEqual(len(api.calls), 1)
        self.assertIn("failed App Store processing (FAILED)", message)
        self.assertIn("version 1.2.3", message)

    def test_invalid_processing_exits_immediately(self):
        api = FakeAPI(build("INVALID"))
        message, clock, _ = self.wait_failure(api)
        self.assertEqual(clock.sleeps, [])
        self.assertIn("failed App Store processing (INVALID)", message)

    def test_timeout_fails_after_30_minutes(self):
        api = FakeAPI(build("PROCESSING"))
        message, clock, _ = self.wait_failure(api)
        self.assertEqual(clock.sleeps, [60] * 30)
        self.assertEqual(clock.now, 1800)
        self.assertEqual(len(api.calls), 31)
        self.assertIn("Timed out after 30 minutes", message)
        self.assertIn("version 1.2.3", message)
        self.assertIn("processing state: PROCESSING", message)

    def test_timeout_reports_missing_build(self):
        api = FakeAPI(build(None))
        message, clock, _ = self.wait_failure(api, timeout=180, interval=60)
        self.assertEqual(clock.sleeps, [60, 60, 60])
        self.assertIn("Timed out after 3 minutes", message)
        self.assertIn("no build found", message)

    def test_constants_are_30_minutes_and_60_seconds(self):
        self.assertEqual(tf.PROCESSING_TIMEOUT_SECONDS, 1800)
        self.assertEqual(tf.PROCESSING_POLL_SECONDS, 60)


if __name__ == "__main__":
    unittest.main()
