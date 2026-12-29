"""Chat and Operator pages of the Jarvis App.

Chat goes through OpenClaw's own command, so no access key is read, stored or sent to the phone.
Settings are in app.json next to this file (see examples/app.example.json); without it both pages say so.
"""

import json
import os
import pathlib
import mimetypes
import re
import shutil
import subprocess
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

EFFORTS = [{"name": n, "thinking": t} for n, t in (("Fast", "off"), ("Low", "low"), ("Medium", "medium"), ("High", "high"))]
LONG = 4000
CARRY = "[Effort: %s] Carry on with the task from where you stopped. Check the last step before you repeat it."

SENT = re.compile(r"\n*\[Sent files\]\n((?:/[^\n]+(?:\n|$))+)")
BACK = "\n\n[To give files back, copy them into %s]"
BACK_LINE = re.compile(r"\n*\[To give files back, copy them into [^\n]*\]")
KEEP_FREE = 20 * 10**9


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


def card(path, side, session):
    """What the page shows of a file. The file itself only leaves this Mac when somebody taps it."""
    kind = (mimetypes.guess_type(path.name)[0] or "").split("/")
    look = kind[0] in ("image", "video") and kind[-1] != "svg+xml" or kind[-1] == "pdf"
    try:
        size = path.stat().st_size
    except OSError:
        size = None
    return {"name": path.name, "size": size, "side": side, "session": session, "look": look}


def asked(text):
    """A question as the person wrote it, with its files as cards."""
    files = [pathlib.Path(line) for block in SENT.findall(text) for line in block.strip().split("\n")]
    clean = SENT.sub("\n\n", BACK_LINE.sub("", text)).strip()
    return {"text": clean, "files": [card(f, "in", f.parent.parent.name) for f in files]}


class Files:
    """Files of each conversation: in/ from the phone, out/ from Jarvis. Only these two folders can be reached."""

    def __init__(self, root):
        self.root = pathlib.Path(root).expanduser()
        self.lock = threading.Lock()
        self.finished = {}

    def folder(self, session, side):
        if side not in ("in", "out") or not re.fullmatch(r"app-[0-9-]+", session or ""):
            raise Refused("That file is not here.")
        path = self.root / session / side
        try:
            path.mkdir(parents=True, exist_ok=True)
        except OSError:
            raise Refused("The drive for files is not connected.")
        return path

    def find(self, session, side, name):
        path = self.folder(session, side) / (name or ".")
        if pathlib.PurePath(name or ".").name != name or name.startswith(".") or path.is_symlink() or not path.is_file():
            raise Refused("That file is not here any more.")
        return path

    def upload(self, session, query, body):
        """One piece of a file. The answer says how much has arrived, so a broken connection carries on from there."""
        number, at, size = query["id"], int(query["at"]), int(query["size"])
        if not re.fullmatch(r"[a-z0-9-]{8,40}", number) or at < 0 or size < 0:
            raise ValueError("bad piece")
        name = re.sub(r"[\x00-\x1f\x7f/:]", "_", query["name"]).strip().lstrip(".") or "file"
        stem, dot, end = name.rpartition(".") if "." in name else (name, "", "")
        name = stem[:120] + dot + end[:20]
        with self.lock:
            if number in self.finished:
                return {"have": size, "file": self.finished[number]}
            folder = self.folder(session, "in")
            part = folder / ("." + number + ".part")
            have = part.stat().st_size if part.exists() else 0
            if at != have:
                return {"have": have}
            if (size > 0 and not body) or have + len(body) > size:
                raise ValueError("bad piece")
            if shutil.disk_usage(folder).free - (size - have) < KEEP_FREE:
                raise Refused("Not enough free space on the Mac.")
            with part.open("ab") as out:
                out.write(body)
            if have + len(body) < size:
                return {"have": have + len(body)}
            path, count = folder / name, 1
            while path.exists():
                count += 1
                path = folder / (stem[:120] + " %d" % count + dot + end[:20])
            part.rename(path)
            self.finished[number] = path.name
            return {"have": size, "file": path.name}

    def given(self, session):
        """Jarvis's files with the moment they arrived."""
        if not (self.root / session / "out").is_dir():
            return []
        found = [f for f in (self.root / session / "out").iterdir() if not f.name.startswith(".") and f.is_file() and not f.is_symlink()]
        return sorted(((f.stat().st_ctime, f) for f in found), key=lambda x: x[0])

    def look(self, path):
        """A small picture of an image, a film or a PDF, made by macOS and kept next to it."""
        kept = path.parent / ".looks"
        picture = kept / (path.name + ".png")
        if not picture.exists() or picture.stat().st_mtime < path.stat().st_mtime:
            kept.mkdir(exist_ok=True)
            subprocess.run(["/usr/bin/qlmanage", "-t", "-s", "640", "-o", str(kept), str(path)],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20)
        if not picture.is_file():
            raise Refused("No preview.")
        return picture


def turns(history):
    """OpenClaw's transcript as question and answer, each answer with its steps in order."""
    shown, calls, answer = [], {}, None
    titles = {i.get("toolCallId"): i for a in history.get("activity") or [] for i in a.get("items") or []}
    for message in history.get("messages") or []:
        role, at = message.get("role"), message.get("timestamp") or 0
        effort = re.search(re.escape(CARRY).replace("%s", "(.+?)"), words(message)) if role == "user" else None
        if effort:   # the same answer goes on, only the effort is new
            if answer is None:
                answer = {"who": "jarvis", "text": "", "at": at, "start": at, "steps": [], "tokens": 0}
                shown.append(answer)
            if answer["text"]:
                answer["steps"].append({"kind": "note", "text": answer["text"]})
                answer["text"] = ""
            answer["steps"].append({"kind": "note", "text": "Effort: " + effort[1]})
        elif role == "user":
            answer = None
            shown.append({"who": "you", **asked(words(message)), "at": at})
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
                    elif not any(s["kind"] == "note" and s["text"] == block["text"].strip() for s in answer["steps"]):   # a stopped turn repeats its last words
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


QUIET = dict(stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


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
        self.sent, self.steered, self.change = None, [], None
        self.files = Files(settings.get("files") or pathlib.Path(state) / "files")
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
            self.problem, self.cached, self.steered = "", None, []
            self.save()

    def busy(self):
        return self.change is not None or (self.worker is not None and self.worker.poll() is None)

    def call(self, method, **params):
        done = self.run([self.cli, "gateway", "call", method, "--params", json.dumps(params), "--json"],
                        capture_output=True, text=True, timeout=15)
        if done.returncode:
            raise Refused("Jarvis is not answering. He may be restarting.")
        return json.loads(done.stdout)

    def send(self, text, effort, files=()):
        """Idle: a question. While he works: a message steers him, another effort takes over after the current step."""
        text = text.strip() if isinstance(text, str) else ""
        if files:
            text += "\n\n[Sent files]\n" + "\n".join(str(self.files.find(self.saved["session"], "in", f)) for f in files)
        chosen = next((e for e in self.efforts if e["name"] == effort), None)
        if len(text) > 20000 or chosen is None:
            raise Refused("That message can't be sent.")
        with self.lock:
            other, self.cached = effort != self.saved["effort"], None
            self.saved["effort"] = effort
            self.save()
            if not self.busy():
                if text:
                    self.launch(text, chosen)
                return
            if self.change is not None:   # one switch is on its way: the newest wish wins, no words are lost
                self.change = {"to": chosen, "text": "\n\n".join(t for t in (self.change["text"], text) if t)}
                return
            if other:
                self.change = {"to": chosen, "text": text}
                threading.Thread(target=self.switch, args=(self.worker,), daemon=True).start()
                return
        if text:
            now = {"who": "you", **asked(text), "raw": text, "at": int(time.time() * 1000), "waiting": True}
            self.call("chat.send", sessionKey=self.key, message=text, queueMode="steer", idempotencyKey=str(uuid.uuid4()))
            self.steered.append(now)
            self.cached = None

    def launch(self, text, chosen, shown=True):
        self.problem = ""
        try:
            back = BACK % self.files.folder(self.saved["session"], "out") if shown else ""
        except Refused:   # no drive, no files, but the question still goes out
            back = ""
        handle, name = tempfile.mkstemp(prefix="question-", dir=str(self.file.parent))
        with os.fdopen(handle, "w") as question:
            question.write(text + back)
        command = [self.cli, "agent", "--agent", self.agent, "--session-key", self.saved["session"],
                   "--thinking", chosen["thinking"], "--timeout", "7200", "--message-file", name]
        if chosen.get("model"):
            command += ["--model", chosen["model"]]
        self.sent = {"who": "you", **asked(text), "at": int(time.time() * 1000)} if shown else None
        self.worker = self.start(command, **QUIET)
        threading.Thread(target=self.finish, args=(self.worker, name, command), daemon=True).start()

    def switch(self, worker):
        """OpenClaw keeps the effort of a turn that has begun. So: let the running step end, stop, carry on with the new effort."""
        try:
            while self.change is not None and worker.poll() is None:
                shown = turns(self.call("chat.history", sessionKey=self.key, limit=60))
                if not any(s.get("state") == "running" for s in (shown[-1].get("steps") or [] if shown else [])):
                    self.call("chat.abort", sessionKey=self.key)
                    worker.wait(20)
                    break
                time.sleep(0.7)
        except (Refused, OSError, ValueError, subprocess.SubprocessError):
            with self.lock:
                if self.change is not None:
                    self.change, self.problem = None, "The effort could not be changed."
            return
        with self.lock:
            change, self.change, self.cached = self.change, None, None
            if change is None:
                return
            left = "\n\n".join([m["raw"] for m in self.steered] + ([change["text"]] if change["text"] else []))
            self.steered = []
            if left:
                self.launch(left, change["to"])
            elif worker.poll():   # he finished by himself before the switch: nothing to carry on
                self.launch(CARRY % change["to"]["name"], change["to"], shown=False)

    def reopen(self):
        """OpenClaw refuses every question to an archived chat. True when this one was archived and is open again."""
        try:
            row = self.call("sessions.describe", key=self.key).get("session") or {}
            if not row.get("archived"):
                return False
            self.call("sessions.patch", key=self.key, archived=False, expectedSessionId=row.get("sessionId"))
            return True
        except (Refused, OSError, ValueError, subprocess.SubprocessError):
            return False

    def finish(self, worker, name, command):
        code = worker.wait()
        if code and not self.problem and self.reopen():
            with self.lock:
                if worker is self.worker and not self.problem and self.change is None:
                    self.worker = worker = self.start(command, **QUIET)
            code = worker.wait()
        pathlib.Path(name).unlink(missing_ok=True)
        with self.lock:
            self.cached = None
            if code and not self.problem and self.change is None and worker is self.worker:
                self.problem = "Jarvis could not finish this answer."

    def stop(self):
        self.problem, self.change, self.steered = "Stopped.", None, []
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
                sent = self.sent
                if sent and self.busy() and not any(m["who"] == "you" and m["at"] > sent["at"] - 1000 for m in shown):
                    shown.append(sent)
                if shown and shown[-1]["who"] == "you":
                    shown.append({"who": "jarvis", "text": "", "at": 0, "start": shown[-1]["at"], "steps": [], "tokens": 0})
                if live.get("text") and shown:
                    shown[-1]["text"] = live["text"]
                if self.change is not None:
                    waiting = self.change["to"]["name"] + " effort after this step"
                elif not live or not (shown and shown[-1].get("steps") or live.get("text")):
                    waiting = self.ahead()
                self.steered = [m for m in self.steered if not any(k["who"] == "you" and m["text"] in k["text"] and m["files"] == k["files"] and k["at"] > m["at"] - 2000 for k in shown)]
                shown += self.steered
                if self.change is not None and self.change["text"]:
                    shown.append({"who": "you", **asked(self.change["text"]), "at": 0, "waiting": True})
            else:
                self.steered = []
            answers = [m for m in shown if m["who"] == "jarvis"]
            for m in answers:   # OpenClaw's own line for a file; here the file has a card
                m["text"] = re.sub(r"(?m)^MEDIA:.*%s.*\n?" % re.escape("/" + self.saved["session"] + "/out/"), "", m["text"]).strip()
            for arrived, path in self.files.given(self.saved["session"]) if answers else []:
                owner = next((m for m in reversed(answers) if m["start"] <= arrived * 1000 + 500), answers[0])
                owner.setdefault("files", []).append(card(path, "out", self.saved["session"]))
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
        if target not in ("mac", "pc", "jarvis"):
            raise Refused("Unknown computer.")
        if self.kind == "screen":
            return self.request("/api/operator/" + ("screen?target=" + target if name == "screen" else name))
        if name in ("screen", "view"):
            raise Refused("This Operator shows no screen.")
        if name == "live":
            return {"busy": False, "actions": []}
        self.request("/health")
        return {"pending": [], "talk": False}

    def post(self, name, query, body, content_type):
        if name == "wake":
            subprocess.Popen(["/usr/bin/caffeinate", "-u", "-t", "60"])
            return {"reply": "Waking up."}
        if self.kind == "screen":
            wanted = {k: query[k] for k in ("target", "mode") if k in query}
            return self.request("/api/operator/" + name + ("?" + urllib.parse.urlencode(wanted) if wanted else ""), body or b"{}", content_type)
        if name in ("hear", "say", "bring"):
            raise Refused("This Operator does not support that.")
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


class Brain:
    """The notes of an Obsidian vault as points and links, for the call screen. Titles only, never their text."""

    def __init__(self, folders):
        self.folders = [pathlib.Path(f).expanduser() for f in folders]
        self.map, self.read_at = None, 0.0

    def view(self):
        if self.map is None or time.monotonic() - self.read_at > 600:
            self.map, self.read_at = self.read(), time.monotonic()
        return self.map

    def read(self):
        notes = []
        for folder in self.folders:
            for where, folders, files in os.walk(folder):
                folders[:] = sorted(f for f in folders if f.lower() != "private" and not f.startswith("."))
                notes += [pathlib.Path(where) / f for f in sorted(files) if f.endswith(".md")]
        notes = notes[:400]
        number, links = {n.stem.lower(): i for i, n in enumerate(notes)}, set()
        for i, note in enumerate(notes):
            try:
                text = note.read_text(errors="ignore")[:200000]
            except OSError:
                continue
            for wiki, plain in re.findall(r"\[\[([^\]|#\n]+)|([\w-]+)\.md", text):
                other = number.get((wiki or plain).split("/")[-1].strip().lower())
                if other is not None and other != i:
                    links.add((min(i, other), max(i, other)))
        return {"notes": [re.sub(r"[_-]+", " ", n.stem).strip() for n in notes], "links": sorted(links)}


class Assistant:
    def __init__(self, root):
        root = pathlib.Path(root)
        try:
            settings = json.loads((root / "app.json").read_text())
        except FileNotFoundError:
            settings = {}
        self.chat = Chat(settings["chat"], root / "state") if settings.get("chat") else None
        self.operator = Operator(settings["operator"]) if settings.get("operator") else None
        self.brain = Brain(settings.get("brain") or [])
        self.voice = None
        if settings.get("voice"):
            voice = urllib.parse.urlsplit(settings["voice"]["url"])
            if voice.hostname not in ("127.0.0.1", "localhost"):
                raise ValueError("The voice server must run on this Mac")
            self.voice = (voice.hostname, voice.port, voice.path or "/ws")

    def handle(self, method, path, query, body, content_type):
        area, _, name = path[len("/api/"):].partition("/")
        if area == "chat":
            if self.chat is None:
                raise Refused("Chat is not set up on this Mac yet.")
            if method == "GET" and not name:
                return {**self.chat.view(), "voice": self.voice is not None}
            if method == "GET" and name == "brain":
                return self.brain.view()
            if method == "POST" and name == "upload":
                return self.chat.files.upload(self.chat.saved["session"], query, body)
            data = json.loads(body or b"{}")
            if method == "POST" and name == "send":
                self.chat.send(data.get("text"), data.get("effort"), data.get("files") or [])
            elif method == "POST" and name in ("stop", "new"):
                getattr(self.chat, name)()
            else:
                return None
            return {"ok": True}
        if self.operator is None:
            raise Refused("Jarvis Operator is not set up on this Mac yet.")
        if method == "GET" and name in ("status", "screen", "live", "view"):
            return self.operator.get(name, query)
        if method == "POST" and name in ("command", "confirm", "abort", "hear", "say", "wake", "bring"):
            return self.operator.post(name, query, body, content_type)
        return None
