"""Chat and Operator pages of the Jarvis App.

Chat goes through OpenClaw's own command, so no access key is read, stored or sent to the phone.
Settings are in app.json next to this file (see examples/app.example.json); without it both pages say so.
"""

import json
import os
import pathlib
import re
import subprocess
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

EFFORTS = [{"name": n, "thinking": t} for n, t in (("Fast", "off"), ("Low", "low"), ("Medium", "medium"), ("High", "high"))]
LONG = 4000


class Refused(Exception):
    """A plain sentence for the person holding the phone."""


def clip(value, limit=LONG):
    text = value if isinstance(value, str) else json.dumps(value, ensure_ascii=False, indent=1)
    return text if len(text) <= limit else text[:limit] + "\n…"


def blocks(message):
    content = message.get("content") or []
    return [{"type": "text", "text": content}] if isinstance(content, str) else content


def words(message):
    return "\n".join(b.get("text") or "" for b in blocks(message) if b.get("type") == "text").strip()


def turns(history):
    """OpenClaw's transcript as question and answer, each answer with its steps in order."""
    shown, calls, answer = [], {}, None
    titles = {i.get("toolCallId"): i for a in history.get("activity") or [] for i in a.get("items") or []}
    for message in history.get("messages") or []:
        role, at = message.get("role"), message.get("timestamp") or 0
        if role == "user":
            answer = None
            shown.append({"who": "you", "text": words(message), "at": at})
        elif role == "assistant":
            if answer is None:
                answer = {"who": "jarvis", "text": "", "at": at, "start": at, "steps": [], "tokens": 0}
                shown.append(answer)
            done = (message.get("__openclaw") or {}).get("recordTimestampMs") or at
            answer["at"] = done
            answer["tokens"] += (message.get("usage") or {}).get("output") or 0
            tools = any(b.get("type") == "toolCall" for b in blocks(message))
            for block in blocks(message):
                kind = block.get("type")
                if kind == "thinking" and (block.get("thinking") or "").strip():
                    answer["steps"].append({"kind": "thinking", "text": clip(block["thinking"].strip())})
                elif kind == "text" and (block.get("text") or "").strip():
                    if tools:
                        answer["steps"].append({"kind": "note", "text": block["text"].strip()})
                    else:
                        answer["text"] = (answer["text"] + "\n\n" + block["text"].strip()).strip()
                elif kind == "toolCall":
                    given = block.get("arguments") or {}
                    about = (titles.get(block.get("id")) or {}).get("meta")
                    about = about or next((v for v in given.values() if isinstance(v, str)), "") if isinstance(given, dict) else about
                    step = {"kind": "tool", "name": block.get("name") or "tool", "about": clip(about or "", 160), "input": clip(given),
                            "output": "", "state": "running", "start": done}
                    calls[block.get("id")] = step
                    answer["steps"].append(step)
        elif role == "toolResult" and message.get("toolCallId") in calls:
            step = calls[message["toolCallId"]]
            step["output"] = clip(words(message))
            step["state"] = "failed" if message.get("isError") else "done"
            step["ms"] = max(0, (message.get("timestamp") or 0) - step["start"])
    return shown


class Chat:
    """One conversation at a time in its own OpenClaw session, away from Telegram and all other chats."""

    def __init__(self, settings, state, run=subprocess.run, start=subprocess.Popen):
        self.cli, self.agent = settings["cli"], settings.get("agent", "main")
        self.efforts = settings.get("efforts") or EFFORTS
        self.file = pathlib.Path(state) / "chat.json"
        self.run, self.start = run, start
        self.lock = threading.Lock()
        self.reading = threading.Lock()
        self.worker = self.cached = None
        self.cached_at = 0.0
        self.problem = ""
        try:
            self.saved = json.loads(self.file.read_text())
        except (OSError, ValueError):
            self.saved = {}
        names = [e["name"] for e in self.efforts]
        if self.saved.get("effort") not in names:
            self.saved["effort"] = settings.get("effort") if settings.get("effort") in names else names[-1]
        if not re.fullmatch(r"app-[0-9-]+", self.saved.get("session") or ""):
            self.new()

    def save(self):
        self.file.parent.mkdir(parents=True, exist_ok=True)
        temporary = self.file.with_suffix(".tmp")
        temporary.write_text(json.dumps(self.saved))
        temporary.replace(self.file)

    @property
    def key(self):
        return "agent:%s:%s" % (self.agent, self.saved["session"])

    def new(self):
        with self.lock:
            if self.busy():
                raise Refused("Stop the answer first.")
            self.saved["session"] = time.strftime("app-%Y%m%d-%H%M%S")
            self.problem, self.cached = "", None
            self.save()

    def busy(self):
        return self.worker is not None and self.worker.poll() is None

    def call(self, method, **params):
        done = self.run([self.cli, "gateway", "call", method, "--params", json.dumps(params), "--json"],
                        capture_output=True, text=True, timeout=15)
        if done.returncode:
            raise Refused("Jarvis is not answering. He may be restarting.")
        return json.loads(done.stdout)

    def send(self, text, effort):
        text = text.strip() if isinstance(text, str) else ""
        chosen = next((e for e in self.efforts if e["name"] == effort), None)
        if not text or len(text) > 20000 or chosen is None:
            raise Refused("That message can't be sent.")
        with self.lock:
            if self.busy():
                raise Refused("Jarvis is still answering.")
            self.saved["effort"], self.problem, self.cached = effort, "", None
            self.save()
            handle, name = tempfile.mkstemp(prefix="question-", dir=str(self.file.parent))
            with os.fdopen(handle, "w") as question:
                question.write(text)
            command = [self.cli, "agent", "--agent", self.agent, "--session-key", self.saved["session"],
                       "--thinking", chosen["thinking"], "--timeout", "7200", "--message-file", name]
            if chosen.get("model"):
                command += ["--model", chosen["model"]]
            self.sent = {"who": "you", "text": text, "at": int(time.time() * 1000)}
            self.worker = self.start(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL)
            threading.Thread(target=self.finish, args=(self.worker, name), daemon=True).start()

    def finish(self, worker, name):
        code = worker.wait()
        pathlib.Path(name).unlink()
        with self.lock:
            self.cached = None
            if code and not self.problem:
                self.problem = "Jarvis could not finish this answer."

    def stop(self):
        self.problem = "Stopped."
        self.call("chat.abort", sessionKey=self.key)
        self.cached = None

    def view(self):
        """Many phones, one question to OpenClaw per second at most."""
        with self.reading:
            if self.cached is not None and time.monotonic() - self.cached_at < 0.8:
                return self.cached
            history = self.call("chat.history", sessionKey=self.key, limit=200)
            info, live = history.get("sessionInfo") or {}, history.get("inFlightRun") or {}
            shown = turns(history)
            busy = self.busy() or bool(live)
            waiting = ""
            if busy:
                if self.busy() and not any(m["who"] == "you" and m["at"] > self.sent["at"] - 1000 for m in shown):
                    shown.append(self.sent)
                if shown and shown[-1]["who"] == "you":
                    shown.append({"who": "jarvis", "text": "", "at": 0, "start": shown[-1]["at"], "steps": [], "tokens": 0})
                if live.get("text") and shown:
                    shown[-1]["text"] = live["text"]
                if not live:
                    waiting = self.ahead()
            view = {
                "session": self.saved["session"], "effort": self.saved["effort"], "efforts": [e["name"] for e in self.efforts],
                "busy": busy, "waiting": waiting, "problem": "" if busy else self.problem, "messages": shown[-60:],
                "plan": [{"text": s.get("step", ""), "state": s.get("status", "")} for s in (live.get("plan") or {}).get("steps") or []],
                "context": [info.get("totalTokens") or 0, info.get("contextTokens") or 0],
            }
            self.cached, self.cached_at = view, time.monotonic()
            return view

    def ahead(self):
        """Another job has the seat: say so instead of looking frozen."""
        rows = self.call("sessions.list", limit=100).get("sessions") or []
        other = [r for r in rows if r.get("status") == "running" and r.get("key") != self.key]
        return "Jarvis finishes another job first." if other else ""


class Operator:
    """Passes the page's requests to Jarvis Operator on this Mac. Two kinds of server are understood:
    "screen" (pictures, voice, approvals) and "command" (the public jarvis-operator)."""

    def __init__(self, settings):
        self.url = settings["url"].rstrip("/")
        if urllib.parse.urlsplit(self.url).hostname not in ("127.0.0.1", "localhost"):
            raise ValueError("Jarvis Operator must run on this Mac")
        self.kind = settings.get("kind", "command")
        self.token_file = settings.get("token_file")

    def request(self, path, body=None, content_type="application/json"):
        headers = {"Content-Type": content_type, "X-Jarvis-Operator": "1"} if body is not None else {}
        if self.token_file:
            headers["Authorization"] = "Bearer " + pathlib.Path(self.token_file).expanduser().read_text().strip()
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        try:
            with opener.open(urllib.request.Request(self.url + path, body, headers), timeout=60) as answer:
                return json.loads(answer.read())
        except urllib.error.HTTPError as error:
            raise Refused("Jarvis Operator said no. Check the command and the Mac's permissions." if error.code == 400
                          else "Jarvis Operator refused the connection.")
        except (OSError, ValueError):
            raise Refused("Jarvis Operator is not running.")

    def get(self, name, query):
        target = query.get("target", "mac")
        if target not in ("mac", "pc"):
            raise Refused("Unknown computer.")
        if self.kind == "screen":
            return self.request("/api/operator/" + ("screen?target=" + target if name == "screen" else "status"))
        if name == "screen":
            raise Refused("This Operator shows no screen.")
        self.request("/health")
        return {"pending": [], "screen": False}

    def post(self, name, query, body, content_type):
        if self.kind == "screen":
            wanted = {k: query[k] for k in ("target", "mode") if k in query}
            return self.request("/api/operator/" + name + ("?" + urllib.parse.urlencode(wanted) if wanted else ""), body or b"{}", content_type)
        data = json.loads(body or b"{}")
        if name == "abort":
            sent = {"command": "stop"}
        elif name == "confirm":
            sent = {"confirm" if data.get("approve") is True else "deny": data.get("id")}
        else:
            mode = data.get("mode") if data.get("mode") in ("dry_run", "guide", "drive") else "dry_run"
            text = re.sub(r"\s*--mode=\S+", "", str(data.get("text", "")))
            sent = {"command": "%s --mode=%s" % (text, mode), "target": data.get("target", "auto")}
        answer = self.request("/execute", json.dumps(sent).encode())
        say = answer.get("error") or answer.get("reason") or str(answer.get("status", "done")).replace("_", " ").capitalize()
        return {"reply": say, "actions": [text] if name == "command" else [], "target": answer.get("target", "mac"),
                "pending_confirmation": answer.get("ticket")}


class Assistant:
    def __init__(self, root):
        root = pathlib.Path(root)
        try:
            settings = json.loads((root / "app.json").read_text())
        except FileNotFoundError:
            settings = {}
        self.chat = Chat(settings["chat"], root / "state") if settings.get("chat") else None
        self.operator = Operator(settings["operator"]) if settings.get("operator") else None

    def handle(self, method, path, query, body, content_type):
        area, _, name = path[len("/api/"):].partition("/")
        if area == "chat":
            if self.chat is None:
                raise Refused("Chat is not set up on this Mac yet.")
            if method == "GET" and not name:
                return self.chat.view()
            data = json.loads(body or b"{}")
            if method == "POST" and name == "send":
                self.chat.send(data.get("text"), data.get("effort"))
            elif method == "POST" and name in ("stop", "new"):
                getattr(self.chat, name)()
            else:
                return None
            return {"ok": True}
        if self.operator is None:
            raise Refused("Jarvis Operator is not set up on this Mac yet.")
        if method == "GET" and name in ("status", "screen"):
            return self.operator.get(name, query)
        if method == "POST" and name in ("command", "confirm", "abort"):
            return self.operator.post(name, query, body, content_type)
        return None
