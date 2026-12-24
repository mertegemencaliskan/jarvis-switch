"""Jarvis App tests: who may act, how a chat is read, how a question is sent. No assistant and no network needed."""

import http.client
import json
import pathlib
import subprocess
import tempfile
import threading
import types
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

import assistant
import server

LOGIN = "owner@example.com"
HOST = "studio.example.ts.net"
GOOD = {"Host": HOST, "Tailscale-User-Login": LOGIN, "Origin": "https://" + HOST, "X-Jarvis-App": "1", "Content-Type": "application/json"}
HISTORY = {
    "activity": [{"items": [{"toolCallId": "a", "meta": "look at the clock"}]}],
    "sessionInfo": {"totalTokens": 900, "contextTokens": 1000},
    "messages": [
        {"role": "user", "content": "What time is it?", "timestamp": 1000},
        {"role": "assistant", "timestamp": 1500, "usage": {"output": 10}, "__openclaw": {"recordTimestampMs": 2000}, "content": [
            {"type": "thinking", "thinking": "I need the clock."}, {"type": "text", "text": "Checking."},
            {"type": "toolCall", "id": "a", "name": "exec", "arguments": {"command": "date"}}]},
        {"role": "toolResult", "toolCallId": "a", "content": [{"type": "text", "text": "12:00"}], "timestamp": 3000},
        {"role": "assistant", "timestamp": 3100, "usage": {"output": 5}, "__openclaw": {"recordTimestampMs": 4000}, "content": [{"type": "text", "text": "Noon."}]},
    ],
}


class Worker:
    def __init__(self, code=0):
        self.done, self.code = threading.Event(), code

    def poll(self):
        return self.code if self.done.is_set() else None

    def wait(self):
        self.done.wait(5)
        return self.code


class ChatTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder, self.calls, self.started = pathlib.Path(folder.name), [], []
        self.answers = {"chat.history": {"messages": []}, "sessions.list": {"sessions": []}, "chat.abort": {"ok": True}}
        self.worker = Worker()
        self.chat = self.make()

    def make(self):
        def run(command, **_):
            self.calls.append((command[3], json.loads(command[5])))
            return types.SimpleNamespace(returncode=0, stdout=json.dumps(self.answers[command[3]]))

        def start(command, **_):
            self.started.append((command, pathlib.Path(command[command.index("--message-file") + 1]).read_text()))
            return self.worker
        return assistant.Chat({"cli": "openclaw", "effort": "Medium"}, self.folder, run, start)

    def test_history_becomes_question_and_answer_with_steps(self):
        you, jarvis = assistant.turns(HISTORY)
        self.assertEqual(you["text"], "What time is it?")
        self.assertEqual((jarvis["text"], jarvis["tokens"], jarvis["at"] - jarvis["start"]), ("Noon.", 15, 2500))
        self.assertEqual([s["kind"] for s in jarvis["steps"]], ["thinking", "note", "tool"])
        tool = jarvis["steps"][2]
        self.assertEqual((tool["about"], tool["output"], tool["state"], tool["ms"]), ("look at the clock", "12:00", "done", 1000))

    def test_question_never_appears_in_the_command_line_and_effort_is_kept(self):
        self.chat.send("$(rm -rf) secret", "High")
        command, question = self.started[0]
        self.assertEqual(question, "$(rm -rf) secret")
        self.assertNotIn("secret", " ".join(command))
        self.assertEqual(command[command.index("--thinking") + 1], "high")
        self.assertEqual(self.make().saved["effort"], "High")

    def test_question_shows_at_once_and_a_busy_assistant_is_named(self):
        self.answers["sessions.list"] = {"sessions": [{"key": "agent:main:other", "status": "running"}]}
        self.chat.send("Hello", "Fast")
        view = self.chat.view()
        self.assertTrue(view["busy"])
        self.assertEqual([m["who"] for m in view["messages"]], ["you", "jarvis"])
        self.assertIn("another job", view["waiting"])
        with self.assertRaises(assistant.Refused):
            self.chat.send("Second", "Fast")

    def test_live_text_and_plan(self):
        self.answers["chat.history"] = {**HISTORY, "messages": HISTORY["messages"][:3],
                                        "inFlightRun": {"text": "No", "plan": {"steps": [{"step": "Look", "status": "completed"}]}}}
        view = self.chat.view()
        self.assertEqual((view["messages"][-1]["text"], view["plan"], view["waiting"]), ("No", [{"text": "Look", "state": "completed"}], ""))

    def test_failure_is_told_and_question_file_removed(self):
        self.worker.code = 1
        self.chat.send("Hello", "Fast")
        self.worker.done.set()
        for thread in threading.enumerate():
            if thread is not threading.current_thread() and thread.daemon:
                thread.join(2)
        self.assertIn("could not finish", self.chat.view()["problem"])
        self.assertEqual(list(self.folder.glob("question-*")), [])

    def test_stop_and_new_stay_in_the_app_session(self):
        self.chat.stop()
        name, params = self.calls[-1]
        self.assertEqual(name, "chat.abort")
        self.assertRegex(params["sessionKey"], r"^agent:main:app-[0-9-]+$")
        with self.assertRaises(assistant.Refused):
            self.chat.send("x", "Unknown effort")


class OperatorTests(unittest.TestCase):
    def test_public_operator_plan_confirm_and_stop(self):
        got = []

        class Fake(BaseHTTPRequestHandler):
            def do_POST(self):
                got.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
                body = json.dumps({"status": "pending", "ticket": "t1", "reason": "Confirm or deny within 30 seconds"}).encode()
                self.send_response(200)
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass
        fake = HTTPServer(("127.0.0.1", 0), Fake)
        threading.Thread(target=fake.serve_forever, daemon=True).start()
        self.addCleanup(fake.server_close)
        self.addCleanup(fake.shutdown)
        operator = assistant.Operator({"url": "http://127.0.0.1:%d" % fake.server_port})
        answer = operator.post("command", {}, json.dumps({"text": "open app Safari --mode=drive", "target": "mac"}).encode(), "")
        self.assertEqual(answer["pending_confirmation"], "t1")
        operator.post("confirm", {}, b'{"id": "t1", "approve": "yes"}', "")
        operator.post("abort", {}, b"{}", "")
        self.assertEqual(got, [{"command": "open app Safari --mode=dry_run", "target": "mac"}, {"deny": "t1"}, {"command": "stop"}])

    def test_only_this_mac(self):
        with self.assertRaises(ValueError):
            assistant.Operator({"url": "http://example.com"})


class AccessTests(unittest.TestCase):
    def serve(self, login=LOGIN):
        self.asked = []
        web = server.Server(("127.0.0.1", 0), server.Handler)
        web.verify_request = lambda request, address: True
        web.allowed_hosts, web.tailnet_login, web.token = {HOST}, login, "k" * 43
        web.assets, web.monitor = pathlib.Path(server.__file__).parent / "web", None
        web.assistant = types.SimpleNamespace(handle=lambda *a: self.asked.append(a) or {"ok": True})
        threading.Thread(target=web.serve_forever, daemon=True).start()
        self.addCleanup(web.server_close)
        self.addCleanup(web.shutdown)
        return web.server_port

    def ask(self, port, headers, method="POST", path="/api/chat/send"):
        c = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        c.request(method, path, b"{}" if method == "POST" else None, headers)
        status = c.getresponse().status
        c.close()
        return status

    def test_only_the_owner_from_our_own_page_may_act(self):
        port = self.serve()
        self.assertEqual(self.ask(port, GOOD), 200)
        wrong = [("Tailscale-User-Login", "guest@example.com"), ("Tailscale-User-Login", None), ("Host", "evil.example"),
                 ("Origin", "https://evil.example"), ("Origin", None), ("X-Jarvis-App", None), ("Sec-Fetch-Site", "same-site"), ("Sec-Fetch-Site", "cross-site")]
        for name, value in wrong:
            headers = {k: v for k, v in {**GOOD, name: value}.items() if v is not None}
            for path in ("/api/chat/send", "/api/operator/command"):
                self.assertEqual(self.ask(port, headers, path=path), 403, (name, value))
        self.assertEqual(len(self.asked), 1)

    def test_wifi_visitors_cannot_chat_even_with_the_viewing_key(self):
        port = self.serve(login=None)
        headers = {**GOOD, "Authorization": "Bearer " + "k" * 43}
        for method, path in (("GET", "/api/chat"), ("POST", "/api/chat/send"), ("GET", "/api/operator/screen"), ("POST", "/api/operator/command")):
            self.assertEqual(self.ask(port, headers, method, path), 403)
        self.assertEqual(self.asked, [])

    def test_every_page_file_is_served(self):
        port = self.serve()
        for path in server.ASSETS:
            if path != "/icon.png":
                self.assertEqual(self.ask(port, GOOD, "GET", path), 200, path)


if __name__ == "__main__":
    unittest.main()
