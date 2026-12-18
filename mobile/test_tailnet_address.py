"""Private listener tests use invented hostnames and no external network."""

import importlib.util
import json
import pathlib
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parent


def load_server():
    spec = importlib.util.spec_from_file_location("switch_server", ROOT / "server.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


SERVER = load_server()


class TailnetNameResolutionTests(unittest.TestCase):
    def test_dns_name_strips_trailing_dot_and_lowercases(self):
        # tailscale reports a fully-qualified name with a trailing dot; the saved address must not.
        data = {"Self": {"DNSName": "Studio.Example.ts.net."}}

        def fake_run(command, **kwargs):
            class Result:
                returncode = 0
                stdout = json.dumps(data)
            return Result()

        original = SERVER.subprocess.run
        SERVER.subprocess.run = fake_run
        try:
            SERVER._TAILSCALE_NAME_CACHE["ts"] = -1e9  # force a fresh resolve
            name = SERVER.tailscale_dns_name()
        finally:
            SERVER.subprocess.run = original
        self.assertEqual(name, "studio.example.ts.net")

    def test_dns_name_falls_back_when_tailscale_unavailable(self):
        def fake_run(command, **kwargs):
            raise FileNotFoundError(command[0])

        original = SERVER.subprocess.run
        SERVER.subprocess.run = fake_run
        try:
            SERVER._TAILSCALE_NAME_CACHE["ts"] = -1e9
            name = SERVER.tailscale_dns_name()
        finally:
            SERVER.subprocess.run = original
        self.assertIsNone(name)


class AllowedHostsTests(unittest.TestCase):
    def test_configured_and_live_names_are_private_only(self):
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as tmp:
            f = pathlib.Path(tmp) / "tailnet.json"
            settings = {"host": "previous.example.ts.net", "port": 8769, "login": "owner@example.invalid"}
            f.write_text(json.dumps(settings))
            with patch.object(SERVER, "tailscale_dns_name", return_value="current.example.ts.net"), \
                 patch.object(SERVER, "Server") as server, patch.object(SERVER.threading, "Thread"):
                SERVER.start_tailnet_listener(f, "test", None, None)
                server.assert_called_once_with(("127.0.0.1", 8769), SERVER.Handler)
                listener = server.return_value
                self.assertEqual(listener.tailnet_login, settings["login"])
                for host in (settings["host"], "current.example.ts.net"):
                    for suffix in ("", ":80", ":443"):
                        self.assertIn(host + suffix, listener.allowed_hosts)
                self.assertNotIn("other.example.ts.net", listener.allowed_hosts)
                settings["login"] = ""
                f.write_text(json.dumps(settings))
                with self.assertRaises(ValueError):
                    SERVER.start_tailnet_listener(f, "test", None, None)

    def test_wifi_timeout_does_not_end_the_companion(self):
        from unittest.mock import patch
        with patch.object(SERVER.subprocess, "run", side_effect=SERVER.subprocess.TimeoutExpired("ipconfig", 3)):
            self.assertIsNone(SERVER.lan_address("en0"))


if __name__ == "__main__":
    unittest.main()
