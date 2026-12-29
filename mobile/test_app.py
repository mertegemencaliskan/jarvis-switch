"""Jarvis App tests: who may act, how a chat is read, how a question is sent. No assistant and no network needed."""

import http.client
import json
import pathlib
import subprocess
import tempfile
import threading
import time
import types
import unittest
import unittest.mock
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

    def wait(self, timeout=5):
        self.done.wait(timeout or 5)
        return self.code


class ChatTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder, self.calls, self.started = pathlib.Path(folder.name), [], []
        self.answers = {"chat.history": {"messages": []}, "sessions.list": {"sessions": []}, "chat.abort": {"ok": True}, "chat.send": {"status": "started"},
                        "sessions.describe": {"session": None}, "sessions.patch": {"ok": True}}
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
        self.assertTrue(question.startswith("$(rm -rf) secret\n\n[To give files back"))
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

    def settle(self, ready):
        for _ in range(60):
            if ready():
                return
            time.sleep(0.05)
        self.fail("it never happened")

    def test_a_message_during_the_answer_steers_it(self):
        self.chat.send("Hello", "Fast")
        self.chat.send("Shorter please", "Fast")
        name, params = [c for c in self.calls if c[0] == "chat.send"][0]
        self.assertEqual((params["message"], params["queueMode"]), ("Shorter please", "steer"))
        last = self.chat.view()["messages"][-1]
        self.assertEqual((last["text"], last["waiting"]), ("Shorter please", True))
        self.assertEqual(len(self.started), 1)

    def test_another_effort_waits_for_the_running_step_and_then_carries_on(self):
        self.worker.code = 1
        self.answers["chat.history"] = {"messages": HISTORY["messages"][:2]}
        self.chat.send("Hello", "Fast")
        self.chat.send("", "High")
        self.assertIn("High effort", self.chat.view()["waiting"])
        time.sleep(0.3)
        self.assertNotIn("chat.abort", [c[0] for c in self.calls])   # the clock is still being read
        self.answers["chat.history"] = {"messages": HISTORY["messages"][:3]}
        self.settle(lambda: "chat.abort" in [c[0] for c in self.calls])
        first, self.worker = self.worker, Worker()
        first.done.set()
        self.settle(lambda: len(self.started) == 2)
        command, text = self.started[1]
        self.assertEqual(command[command.index("--thinking") + 1], "high")
        carried = assistant.turns({"messages": HISTORY["messages"][:3] + [{"role": "user", "content": text, "timestamp": 5000}] + HISTORY["messages"][3:]})
        self.assertEqual([m["who"] for m in carried], ["you", "jarvis"])   # one answer, not two
        self.assertEqual((carried[1]["steps"][-1]["text"], carried[1]["text"]), ("Effort: High", "Noon."))

    def test_another_effort_with_a_message_and_a_finished_answer(self):
        self.answers["chat.history"] = {"messages": HISTORY["messages"][:2]}
        self.chat.send("Hello", "Fast")
        self.chat.send("Use the other clock", "High")
        self.chat.send("", "Medium")   # the newest effort wins, the words stay
        first, self.worker = self.worker, Worker()
        first.done.set()
        self.settle(lambda: len(self.started) == 2)
        command, text = self.started[1]
        self.assertEqual((command[command.index("--thinking") + 1], assistant.asked(text)["text"]), ("medium", "Use the other clock"))

    def test_effort_alone_while_idle_is_only_remembered(self):
        self.chat.send("", "High")
        self.assertEqual((self.started, self.make().saved["effort"]), ([], "High"))

    def test_files_arrive_in_pieces_whatever_their_type_and_name(self):
        send = lambda at, body, number="abcdef12", name="../öz et.xyz", size=6: self.chat.files.upload(
            self.chat.saved["session"], {"id": number, "name": name, "at": str(at), "size": str(size)}, body)
        self.assertEqual(send(0, b"abc"), {"have": 3})
        self.assertEqual(send(0, b"abc"), {"have": 3})     # sent twice after a broken connection: nothing is doubled
        done = send(3, b"def")
        self.assertEqual(done, send(3, b"def"))
        self.assertNotIn("/", done["file"])
        self.assertEqual(self.chat.files.find(self.chat.saved["session"], "in", done["file"]).read_bytes(), b"abcdef")
        self.assertNotEqual(send(0, b"abcdef", "abcdef34")["file"], done["file"])   # same name, both are kept
        self.assertEqual(send(0, b"", "abcdef56", "README", 0)["file"], "README")
        self.chat.send("", "Medium", [done["file"]])
        sent = assistant.asked(self.started[0][1])
        self.assertEqual((sent["text"], [(f["name"], f["size"]) for f in sent["files"]]), ("", [(done["file"], 6)]))
        with self.assertRaises(assistant.Refused):
            self.chat.send("x", "Medium", ["../../chat.json"])

    def test_a_file_from_jarvis_hangs_on_his_answer_and_nothing_else_can_be_reached(self):
        self.answers["chat.history"] = HISTORY
        session = self.chat.saved["session"]
        out = self.chat.files.folder(session, "out")
        (out / "plan.pdf").write_bytes(b"x" * 2000)
        (out / "trick").symlink_to("/etc/hosts")
        self.assertEqual([f["name"] for f in self.chat.view()["messages"][-1]["files"]], ["plan.pdf"])
        for wrong in ("trick", "../in", "..", ".", "", None, "/etc/hosts", ".looks"):
            with self.assertRaises(assistant.Refused):
                self.chat.files.find(session, "out", wrong)
        with self.assertRaises(assistant.Refused):
            self.chat.files.find("../state", "out", "plan.pdf")

    def test_a_full_disk_is_told(self):
        with unittest.mock.patch.object(assistant, "KEEP_FREE", 10**18), self.assertRaises(assistant.Refused):
            self.chat.files.upload(self.chat.saved["session"], {"id": "abcdef12", "name": "a", "at": "0", "size": "3"}, b"abc")

    def test_empty_or_oversized_upload_piece_is_rejected_not_retried_forever(self):
        session = self.chat.saved["session"]
        with self.assertRaises(ValueError):
            self.chat.files.upload(session, {"id": "abcdef12", "name": "a.bin", "at": "0", "size": "6"}, b"")
        with self.assertRaises(ValueError):
            self.chat.files.upload(session, {"id": "abcdef12", "name": "a.bin", "at": "0", "size": "6"}, b"1234567")

    def test_truncated_post_body_is_rejected_before_acting(self):
        import io
        called = []
        handler = object.__new__(server.Handler)
        handler.path = "/api/chat/upload?id=abcdef12&name=a.bin&at=0&size=6"
        handler.headers = {"Content-Length": "6"}
        handler.rfile = io.BytesIO(b"ab")
        handler.known = lambda: True
        handler.same_page = lambda: True
        handler.act = lambda *a: called.append(a)
        statuses = []
        handler.send_body = lambda status, *a, **kw: statuses.append(status)
        handler.do_POST()
        self.assertEqual(called, [])
        self.assertEqual(statuses, [server.HTTPStatus.BAD_REQUEST])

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

    def test_an_archived_chat_is_reopened_and_asked_again_once(self):
        self.answers["sessions.describe"] = {"session": {"archived": True, "sessionId": "s1"}}
        self.worker.code = 1
        self.worker.done.set()
        self.chat.send("Hello", "Fast")
        for thread in threading.enumerate():
            if thread is not threading.current_thread() and thread.daemon:
                thread.join(2)
        self.assertEqual([(p["archived"], p["expectedSessionId"]) for name, p in self.calls if name == "sessions.patch"], [(False, "s1")])
        self.assertEqual([question for _, question in self.started], [self.started[0][1]] * 2)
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
        for fn in (lambda: operator.get("view", {}), lambda: operator.post("bring", {}, b"{}", "")): self.assertRaises(assistant.Refused, fn)
        scr = assistant.Operator({"url": "http://127.0.0.1:%d" % fake.server_port, "kind": "screen"})
        with unittest.mock.patch.object(scr, "request", return_value={"ok": True}) as req:
            scr.get("screen", {"target": "jarvis"}); scr.get("view", {}); scr.post("bring", {}, b'{"window":"w","back":false}', "application/json"); self.assertEqual([c.args[0] for c in req.call_args_list], ["/api/operator/screen?target=jarvis", "/api/operator/view", "/api/operator/bring"])

    def test_only_this_mac(self):
        with self.assertRaises(ValueError):
            assistant.Operator({"url": "http://example.com"})


class TodoTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(); self.addCleanup(folder.cleanup); self.dir = pathlib.Path(folder.name)
        self.file, self.seen, live = self.dir / "to-do.md", self.dir / "seen.md", self.dir / "live.json"
        self.text = "# List\n\nIntro\n\n## Games (private)\n- [x] Button `done` · **me**\n- [ ] Next **big** one · **me, you** <!-- job:next -->\n\n## Home\n- [x] Lamp\n"
        self.file.write_text(self.text); live.write_text('{"next": "Working now"}'); config = self.dir / "app.json"
        config.write_text(json.dumps({"todo": {"file": str(self.file), "seen": str(self.seen), "live": str(live)}}))
        patch = unittest.mock.patch.object(server, "APP_CONFIG", config); patch.start(); self.addCleanup(patch.stop)

    def test_seen_moves_a_finished_point_and_undo_brings_it_back(self):
        games, home = server.todo("GET", "/api/todo", b"")["areas"]
        self.assertEqual((games["title"], home["items"][0]["text"], home["items"][0]["who"]), ("Games", "Lamp", ""))
        button, following = games["items"]
        self.assertEqual((button["text"], button["who"], button["done"]), ("Button done", "me", True))
        self.assertEqual((following["text"], following["who"], following["done"], following["live"]), ("Next **big** one", "me, you", False, "Working now"))
        send = lambda what, key: server.todo("POST", "/api/todo/" + what, json.dumps({"id": key}).encode())
        send("seen", button["id"])
        self.assertEqual(self.file.read_text(), self.text.replace("- [x] Button `done` · **me**\n", "")); self.assertIn("## Games (private)\n- [x] Button `done` · **me**", self.seen.read_text())
        for wrong in (button["id"], following["id"], "nothing"):   # gone, not finished, unknown
            with self.assertRaises(server.Refused): send("seen", wrong)
        send("back", button["id"]); self.assertEqual(self.file.read_text(), self.text); self.assertNotIn("Button", self.seen.read_text())
        with self.assertRaises(ValueError): send("delete", button["id"])

    def test_without_a_list_nothing_is_shown(self):
        server.APP_CONFIG.write_text("{}"); self.assertEqual(server.todo("GET", "/api/todo", b""), {"areas": []})


class AccessTests(unittest.TestCase):
    def serve(self, login=LOGIN):
        self.asked = []
        web = server.Server(("127.0.0.1", 0), server.Handler)
        web.verify_request = lambda request, address: True
        web.allowed_hosts, web.tailnet_login, web.token = {HOST}, login, "k" * 43
        web.assets, web.monitor = pathlib.Path(server.__file__).parent / "web", None
        web.assistant = types.SimpleNamespace(handle=lambda *a: self.asked.append(a) or {"ok": True})
        self.web = web
        threading.Thread(target=web.serve_forever, daemon=True).start()
        self.addCleanup(web.server_close)
        self.addCleanup(web.shutdown)
        return web.server_port

    def ask(self, port, headers, method="POST", path="/api/chat/send", body=b"{}"):
        c = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        c.request(method, path, body if method == "POST" else None, headers)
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
            for path in ("/api/chat/send", "/api/operator/command", "/api/switch", "/api/pause", "/api/todo/seen"):
                self.assertEqual(self.ask(port, headers, path=path), 403, (name, value))
        self.assertEqual(len(self.asked), 1)

    def test_switch_checks_status_and_runs_only_configured_argv(self):
        port = self.serve()
        self.web.monitor = unittest.mock.Mock()
        path = "/api/switch"
        self.assertEqual(self.ask(port, GOOD, "GET", path), 405)
        def post(key, state):
            return self.ask(port, GOOD, path=path, body=json.dumps({"id": key, "state": state}))
        config = {"switches": {"title": "Desk", "status": ["read"], "set": ["change", "desk"]}}
        with unittest.mock.patch.object(server, "SWITCH_CONFIG") as file, unittest.mock.patch.object(server.subprocess, "run") as run:
            file.read_text.return_value = json.dumps(config)
            status = subprocess.CompletedProcess([], 0, b'{"switches":[{"id":"lamp","on":true}]}')
            run.return_value = status
            self.assertEqual(post("lamp", "restart"), 400)
            run.assert_not_called()
            self.assertEqual(post("missing", "off"), 400)
            self.assertEqual(run.call_args.args[0], ["read"])
            self.assertEqual(post("lamp", "off"), 200)
            self.assertEqual(run.call_args.args[0], ["change", "desk", "lamp", "off"])
            self.assertEqual(run.call_args.kwargs["timeout"], 22)
            run.side_effect = [status, subprocess.CompletedProcess([], 1, b'{"error":"Try later"}')]
            self.assertEqual(post("lamp", "on"), 409)
            self.assertEqual(self.web.monitor.refresh_switches.call_count, 2)
            run.side_effect = subprocess.TimeoutExpired("read", 3)
            self.assertEqual(post("lamp", "on"), 502)
        self.assertEqual(self.ask(self.serve(login=None), GOOD, path=path), 403)

    def test_pause_returns_at_once_refuses_overlap_and_never_accepts_commands(self):
        port = self.serve(); mon = self.web.monitor = unittest.mock.Mock(command=["/fake/JarvisSwitch"]); cfg, gate, done = {"name": "Jarvis", "offload": {"light": ["/bin/true"], "restore": ["/bin/true"]}}, threading.Event(), threading.Event()
        def slow(cmd, **_): gate.wait(5); done.set(); return subprocess.CompletedProcess(cmd, 0, '{"ok":true,"text":"Offloaded."}' if cmd[-1] == "light" else '{"ok":true,"text":"Back."}')
        with unittest.mock.patch.object(server, "SWITCH_CONFIG") as file, unittest.mock.patch.object(server.subprocess, "run", side_effect=slow) as run:
            file.read_text.return_value = json.dumps(cfg); self.assertEqual(self.ask(port, GOOD, "GET", "/api/pause"), 405)
            for bad in ({"action": "light", "cmd": ["id"]}, {"action": "shell"}, {"action": "deep"}): self.assertEqual(self.ask(port, GOOD, "POST", "/api/pause", json.dumps(bad)), 400)
            run.assert_not_called(); c = http.client.HTTPConnection("127.0.0.1", port, timeout=5); c.request("POST", "/api/pause", b'{"action":"light"}', GOOD); r = c.getresponse(); body = json.loads(r.read()); c.close()
            self.assertEqual((r.status, body, self.ask(port, GOOD, "POST", "/api/pause", b'{"action":"light"}')), (200, {"ok": True, "busy": "Pausing (light)…"}, 409))
            gate.set(); done.wait(5); time.sleep(0.05); self.assertEqual(run.call_args.args[0], ["/fake/JarvisSwitch", "--pause", "light"]); mon.set_pause.assert_any_call(None, "Offloaded.")
            done.clear(); self.assertEqual(self.ask(port, GOOD, "POST", "/api/pause", b'{"action":"restore"}'), 200); done.wait(5); time.sleep(0.05); self.assertEqual(run.call_args.args[0], ["/fake/JarvisSwitch", "--pause", "restore"])
        self.assertEqual(self.ask(self.serve(login=None), GOOD, "POST", "/api/pause", b'{"action":"light"}'), 403)

    def test_files_and_calls_answer_only_the_owner_on_our_own_page(self):
        port, folder = self.serve(), tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        # The test's access server gets real files, but no voice server.
        files = assistant.Files(folder.name)
        (files.folder("app-1", "out") / "a b.bin").write_bytes(b"0123456789")
        web = self.web
        web.assistant.chat, web.assistant.voice = types.SimpleNamespace(files=files), None
        path = "/api/chat/file?session=app-1&side=out&name=a%20b.bin"
        c = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        c.request("GET", path, None, {**GOOD, "Range": "bytes=4-"})
        r = c.getresponse()
        self.assertEqual((r.status, r.read(), r.getheader("Content-Range")), (206, b"456789", "bytes 4-9/10"))
        self.assertIn("attachment", r.getheader("Content-Disposition"))
        c.close()
        for headers in ({**GOOD, "Tailscale-User-Login": "guest@example.com"}, {**GOOD, "Sec-Fetch-Site": "cross-site"}):
            self.assertEqual(self.ask(port, headers, "GET", path), 403)
        self.assertEqual(self.ask(port, GOOD, "GET", path.replace("a%20b.bin", "..%2F..%2Fx")), 404)
        call = {**GOOD, "Sec-WebSocket-Key": "A" * 22 + "=="}
        self.assertEqual(self.ask(port, call, "GET", "/api/voice"), 404)
        for name, value in (("Origin", "https://evil.example"), ("Tailscale-User-Login", "guest@example.com")):
            self.assertEqual(self.ask(port, {**call, name: value}, "GET", "/api/voice"), 403)

    def test_wifi_visitors_cannot_chat_even_with_the_viewing_key(self):
        port = self.serve(login=None)
        headers = {**GOOD, "Authorization": "Bearer " + "k" * 43}
        for method, path in (("GET", "/api/chat"), ("POST", "/api/chat/send"), ("GET", "/api/operator/screen"), ("POST", "/api/operator/command")):
            self.assertEqual(self.ask(port, headers, method, path), 403)
        self.assertEqual(self.asked, [])

    def test_own_pages_open_for_the_owner_only_and_notes_stay_here(self):
        folder = tempfile.TemporaryDirectory(); self.addCleanup(folder.cleanup); home = pathlib.Path(folder.name)
        (home / "web").mkdir(); (home / "pages/lab").mkdir(parents=True); (home / "pages/lab/index.html").write_text("hello"); (home / "secret").write_text("no")
        port = self.serve(); self.web.assets = home / "web"
        guest = {**GOOD, "Tailscale-User-Login": "guest@example.com"}
        for headers, path, status in ((GOOD, "/pages/lab/", 200), (GOOD, "/pages/lab/none.js", 404), (GOOD, "/pages/../secret", 404), (GOOD, "/pages/%2e%2e/secret", 404), (guest, "/pages/lab/", 403)):
            self.assertEqual(self.ask(port, headers, "GET", path), status, path)
        self.assertEqual(self.ask(port, GOOD, path="/api/feedback"), 200)
        for bad in (guest, {**GOOD, "Origin": "https://evil.example"}):
            self.assertEqual(self.ask(port, bad, path="/api/feedback"), 403)
        self.assertEqual(len((home / "pages/notes.jsonl").read_text().splitlines()), 1)

    def test_every_page_file_is_served(self):
        port = self.serve()
        for path in server.ASSETS:
            if path != "/icon.png":
                self.assertEqual(self.ask(port, GOOD, "GET", path), 200, path)


if __name__ == "__main__":
    unittest.main()
