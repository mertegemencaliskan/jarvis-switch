import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const WEB = path.join(path.dirname(fileURLToPath(import.meta.url)), "web");

function makeDom() {
  class Node {
    constructor(nodeType, nodeName) {
      this.nodeType = nodeType;
      this.nodeName = nodeName;
      this.childNodes = [];
      this.parentNode = null;
    }
    get children() { return this.childNodes.filter((n) => n.nodeType === 1); }
    get firstElementChild() { return this.children[0] ?? null; }
    get lastElementChild() { return this.children[this.children.length - 1] ?? null; }
    append(...items) {
      for (const item of items) {
        if (item == null || item === false) continue;
        const node = typeof item === "object" ? item : new TextNode(String(item));
        if (node.parentNode) node.remove();
        node.parentNode = this;
        this.childNodes.push(node);
      }
    }
    prepend(...items) {
      const nodes = items.filter((i) => i != null && i !== false).map((i) => (typeof i === "object" ? i : new TextNode(String(i))));
      for (const n of nodes) { if (n.parentNode) n.remove(); n.parentNode = this; }
      this.childNodes.unshift(...nodes);
    }
    replaceChildren(...items) {
      for (const c of this.childNodes) c.parentNode = null;
      this.childNodes = [];
      this.append(...items);
    }
    remove() {
      if (!this.parentNode) return;
      const i = this.parentNode.childNodes.indexOf(this);
      if (i >= 0) this.parentNode.childNodes.splice(i, 1);
      this.parentNode = null;
    }
    replaceWith(fresh) {
      if (!this.parentNode) return;
      const i = this.parentNode.childNodes.indexOf(this);
      if (fresh.parentNode) fresh.remove();
      fresh.parentNode = this.parentNode;
      this.parentNode.childNodes[i] = fresh;
      this.parentNode = null;
    }
  }
  class TextNode extends Node {
    constructor(data) { super(3, "#text"); this.data = data; }
  }
  class Element extends Node {
    constructor(tag) {
      super(1, tag.toUpperCase());
      this.tag = tag.toLowerCase();
      this.attrs = new Map();
      this.dataset = {};
      this.style = {
        _props: new Map(),
        setProperty(k, v) { this._props.set(k, String(v)); },
        get cssText() { return [...this._props.entries()].map(([k, v]) => `${k}:${v}`).join(";"); },
        set cssText(v) { this._props.clear(); },
      };
      this.className = "";
      this.title = "";
      this.hidden = false;
      this.disabled = false;
      this.value = "";
      this.placeholder = "";
      this.open = false;
      this.scrollTop = 0;
      this.scrollHeight = 100;
      this.clientHeight = 100;
      this.listeners = new Map();
      this.classList = {
        add: (c) => { const s = new Set(this.className.split(/\s+/).filter(Boolean)); s.add(c); this.className = [...s].join(" "); },
        remove: (c) => { const s = new Set(this.className.split(/\s+/).filter(Boolean)); s.delete(c); this.className = [...s].join(" "); },
        contains: (c) => this.className.split(/\s+/).filter(Boolean).includes(c),
        toggle: (c, f) => (f ? this.classList.add(c) : this.classList.remove(c)),
      };
    }
    get textContent() { return this.childNodes.map((c) => (c.nodeType === 3 ? c.data : c.textContent)).join(""); }
    set textContent(v) { this.replaceChildren(v === "" ? null : String(v)); }
    setAttribute(k, v) { this.attrs.set(k, String(v)); }
    getAttribute(k) { return this.attrs.has(k) ? this.attrs.get(k) : null; }
    hasAttribute(k) { return this.attrs.has(k); }
    removeAttribute(k) { this.attrs.delete(k); }
    addEventListener(type, fn) { if (!this.listeners.has(type)) this.listeners.set(type, []); this.listeners.get(type).push(fn); }
    cloneNode() { const e = new Element(this.tag); e.className = this.className; e.id = this.id; return e; }
    querySelector(sel) {
      const cls = sel.startsWith(".") ? sel.slice(1) : null;
      for (const c of this.children) {
        if (cls && c.classList.contains(cls)) return c;
        const hit = c.querySelector(sel);
        if (hit) return hit;
      }
      return null;
    }
  }
  const byId = new Map();
  for (const id of ["pages", "menu", "chat", "messages", "composer", "files", "attach", "picker", "question",
    "send", "dial", "stop", "efforts", "context", "new", "switch", "header", "sections", "freshness",
    "operator", "look", "screen", "log", "view", "approval", "wish", "yes", "no", "targets", "modes", "order",
    "wanted", "aloud", "talk", "halt", "live", "call", "brain", "mood", "subtitles", "mute", "hangup"]) {
    const el = new Element("div");
    el.id = id;
    byId.set(id, el);
  }
  const document = {
    hidden: false,
    documentElement: new Element("html"),
    getElementById: (id) => byId.get(id),
    createElement: (tag) => new Element(tag),
    addEventListener() {},
  };
  return { document, byId, Node: { TEXT_NODE: 3 }, Element };
}

function loadScripts(names, overrides = {}) {
  const { document, byId, Node } = makeDom();
  const timers = [];
  const ctx = {
    document,
    Node,
    location: { hash: "", origin: "https://studio.example.ts.net", reload() {} },
    localStorage: { getItem: () => null, setItem() {} },
    navigator: { maxTouchPoints: 0, standalone: false },
    matchMedia: () => ({ matches: false }),
    performance: { now: () => Date.now() },
    URLSearchParams,
    AbortController,
    Blob,
    Error,
    Date,
    Math,
    JSON,
    Array,
    Object,
    Promise,
    Uint8Array,
    crypto: { getRandomValues: (a) => a.fill(1) },
    addEventListener() {},
    scrollTo() {},
    call: { start() {}, answered() {} },
    setTimeout(fn, ms) { const t = { fn, ms, cleared: false }; timers.push(t); return t; },
    clearTimeout(t) { if (t) t.cleared = true; },
    setInterval: () => 0,
    clearInterval() {},
    fetch: overrides.fetch ?? (async () => ({ ok: true, status: 200, json: async () => ({}) })),
    ...overrides,
  };
  vm.createContext(ctx);
  for (const name of names) {
    vm.runInContext(fs.readFileSync(path.join(WEB, name), "utf8"), ctx, { filename: name });
  }
  return { ctx, byId, timers, document, eval: (code) => vm.runInContext(code, ctx) };
}

test("ask() aborts a hung fetch after timeout and chat refresh ignores stale responses", async () => {
  // 1. ask() must pass an AbortSignal and abort on timeout so a dropped TCP connection cannot hang forever.
  let seenSignal = null;
  const env = loadScripts(["app.js"], {
    setTimeout,
    clearTimeout,
    fetch: (_url, init) => new Promise((_resolve, reject) => {
      seenSignal = init?.signal ?? null;
      if (seenSignal) seenSignal.addEventListener("abort", () => reject(new Error("aborted")));
      else setTimeout(() => reject(new Error("no signal passed")), 50);
    }),
  });
  await assert.rejects(
    () => env.ctx.ask("/api/chat", undefined, "application/json", { timeout: 30 }),
    /Your Mac can't be reached/,
  );
  assert.ok(seenSignal?.aborted, "ask() should pass an AbortSignal and abort it on timeout");

  // 2. A stale /api/chat failure from before a reconnect must not overwrite a fresh successful state.
  const calls = [];
  const chatEnv = loadScripts(["app.js", "chat.js"], {
    fetch: (_url, init) => new Promise((resolve, reject) => {
      calls.push({ resolve, reject, signal: init?.signal });
    }),
  });
  const pages = chatEnv.eval("pages");
  pages.chat.open();
  assert.equal(calls.length, 1);
  // Simulate lock/unlock reconnect while first request is still hung:
  pages.chat.close();
  assert.equal(calls[0].signal.aborted, true, "close() should abort in-flight /api/chat request");
  pages.chat.open();
  assert.equal(calls.length, 2);
  // Second request succeeds with fresh data:
  calls[1].resolve({
    ok: true,
    status: 200,
    json: async () => ({
      session: "app-1", effort: "Medium", efforts: ["Fast", "Medium"],
      busy: false, waiting: "", problem: "",
      messages: [{ who: "you", text: "hi", at: 1 }], plan: [], context: [10, 100],
    }),
  });
  await new Promise((r) => setTimeout(r, 10));
  // First (stale) request now fails:
  calls[0].reject(new Error("network timeout"));
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(chatEnv.byId.get("messages").querySelector(".problem"), null, "stale error must not overwrite live chat");
});

test("long chat does not crash when working slot becomes user message and skips re-rendering unchanged history", async () => {
  const history = [];
  for (let i = 0; i < 29; i++) {
    history.push({ who: "you", text: "Question " + i, at: i * 2 + 1 });
    history.push({
      who: "jarvis", text: "Answer **bold** `code` " + i + "\n\n- item 1\n- item 2",
      at: i * 2 + 2, start: i * 2 + 1, tokens: 50,
      steps: [{ kind: "thinking", text: "thought " + i }],
    });
  }
  const responses = [
    // Tick 1: 60 messages, last is live jarvis (.working)
    {
      session: "app-1", effort: "Medium", efforts: ["Medium"], busy: true, waiting: "", problem: "",
      messages: [...history, { who: "you", text: "Last Q", at: 100 }, { who: "jarvis", text: "Working...", at: 101, start: 100, tokens: 5, steps: [] }],
      plan: [], context: [500, 1000],
    },
    // Tick 2: still busy, same 59 historical messages + slightly updated live message
    {
      session: "app-1", effort: "Medium", efforts: ["Medium"], busy: true, waiting: "", problem: "",
      messages: [...history, { who: "you", text: "Last Q", at: 100 }, { who: "jarvis", text: "Working more...", at: 102, start: 100, tokens: 10, steps: [] }],
      plan: [], context: [510, 1000],
    },
    // Tick 3: busy becomes false AND window slid so index 59 is now a user message (no .work child!)
    {
      session: "app-1", effort: "Medium", efforts: ["Medium"], busy: false, waiting: "", problem: "",
      messages: [...history.slice(1), { who: "you", text: "Last Q", at: 100 }, { who: "jarvis", text: "Done", at: 103, start: 100, tokens: 12, steps: [] }, { who: "you", text: "Next Q", at: 104 }],
      plan: [], context: [520, 1000],
    },
  ];
  let idx = 0, created = 0;
  const env = loadScripts(["app.js", "chat.js"], {
    fetch: async () => ({ ok: true, status: 200, json: async () => responses[idx++] }),
  });
  const origCreate = env.document.createElement.bind(env.document);
  env.document.createElement = (tag) => { created++; return origCreate(tag); };

  const pages = env.eval("pages");
  pages.chat.open();
  await new Promise((r) => setTimeout(r, 10));
  const firstTickElements = created;
  assert.ok(firstTickElements > 200, "initial render builds full chat DOM");

  // Tick 2: run scheduled poll timer
  created = 0;
  env.timers.filter((t) => !t.cleared).at(-1).fn();
  await new Promise((r) => setTimeout(r, 10));
  assert.ok(created < 30, `expected <30 elements created on live tick, got ${created} (full chat was re-rendered)`);

  // Tick 3: window shifts and busy ends; must not throw on missing .work inside morphed node
  env.timers.filter((t) => !t.cleared).at(-1).fn();
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(env.byId.get("messages").querySelector(".problem"), null, "draw() must not crash when .working slot shifts to user message");
});

test("switch page backs off when Mac is unreachable and retries immediately on online", async () => {
  const listeners = new Map();
  let now = 1000;
  const env = loadScripts(["app.js", "switch.js"], {
    performance: { now: () => now },
    addEventListener(type, fn) { listeners.set(type, fn); },
    fetch: async () => { now += 2500; throw new Error("network down"); },
  });
  const pages = env.eval("pages");
  pages.switch.open();
  await new Promise((r) => setTimeout(r, 10));
  const delays = [];
  for (let i = 0; i < 4; i++) {
    const next = env.timers.filter((t) => !t.cleared).at(-1);
    delays.push(next.ms);
    next.fn();
    await new Promise((r) => setTimeout(r, 10));
  }
  assert.ok(delays[0] >= 2000 && delays[3] >= 15000, `expected exponential backoff up to 15s, got ${JSON.stringify(delays)}`);
  assert.ok(listeners.has("online"), "switch page should listen for online event to reconnect immediately");
});

test("switches wait for status, confirm only off, and schedule stays open when rows move", async () => {
  const control = { id: "lamp", title: "Lamp", on: true };
  const items = [{ kind: "fold", title: "4 more", items: [] }];
  const sample = { header: { icon: "cpu" }, sections: [
    { title: "Devices", items: [{ kind: "toggle", title: "Turn off Lamp?", control }] },
    { title: "Schedule", items },
  ] };
  const prompts = [], posts = [];
  let finish;
  const env = loadScripts(["app.js", "switch.js"], {
    confirm: (text) => prompts.push(text) > 1,
    fetch: async (url, options) => {
      if (url === "/api/status") return { ok: true, json: async () => sample };
      posts.push([url, JSON.parse(options.body)]);
      return new Promise((resolve) => { finish = resolve; });
    },
  });
  const page = env.eval("pages.switch"), sections = env.byId.get("sections");
  const tick = async () => { page.open(); await new Promise((r) => setImmediate(r)); };
  await tick();
  const button = sections.querySelector(".toggle");
  assert.equal(button.getAttribute("role"), "switch");
  await button.onclick();
  assert.equal(posts.length, 0);
  const changing = button.onclick();
  sections.querySelector(".fold").open = true;
  items.unshift({ kind: "task", title: "Busy" });
  items[1].title = "3 more";
  await tick();
  assert.equal(sections.querySelector(".fold").open, true);
  assert.equal(button.disabled, true);
  assert.equal(button.getAttribute("aria-checked"), "true");
  await button.onclick();
  assert.deepEqual(posts, [["/api/switch", { id: "lamp", state: "off" }]]);
  finish({ ok: false, json: async () => ({ error: "Try later" }) });
  await changing;
  assert.match(sections.textContent, /Try later/);
  assert.equal(button.disabled, false);
  control.on = false;
  await tick();
  const enabling = button.onclick();
  assert.deepEqual(prompts, ["Turn off Lamp?", "Turn off Lamp?"]);
  assert.equal(posts[1][1].state, "on");
  finish({ ok: true, json: async () => ({}) });
  await enabling;
  assert.equal(button.getAttribute("aria-checked"), "false");
  control.on = true;
  await tick();
  assert.equal(button.getAttribute("aria-checked"), "true");
});

test("pause confirms once, stays busy, resumes without confirm, and screen view hides commands", async () => {
  let opStatus = { pending: [], talk: false }, posts = [], prompts = [], sample = { header: { icon: "cpu" }, sections: [{ title: "Pause", items: [{ kind: "actions", parts: [{ label: "Light", icon: "pause", action: "light", confirm: "Pause Jarvis (light)?" }] }] }, { title: "", items: [{ kind: "actions", parts: [{ label: "See Jarvis’s screen", icon: "display", action: "screen" }] }] }, { title: "Cores", items: [{ kind: "note", title: "ok" }] }] };
  const env = loadScripts(["app.js", "switch.js", "operator.js"], { confirm: (t) => prompts.push(t) > 1, fetch: async (url, opt) => url === "/api/status" ? { ok: true, json: async () => sample } : url === "/api/operator/status" ? { ok: true, json: async () => opStatus } : url === "/api/operator/view" ? { ok: true, json: async () => ({ sections: [{ title: "On his screen", rows: [{ text: "Demo", button: "Bring here", window: "Google Chrome - Demo", back: false }] }] }) } : url.startsWith("/api/operator/screen") ? { ok: true, json: async () => ({ error: "Jarvis's screen is asleep." }) } : (posts.push([url, JSON.parse(opt.body)]), { ok: true, json: async () => ({ ok: true, busy: "Pausing (light)…" }) }) });
  for (const id of ["talk", "look"]) env.byId.get(id).append(env.document.createElement("span")); env.byId.get("screen").getContext = () => ({ drawImage() {}, strokeRect() {} });
  for (const v of ["auto", "mac", "pc", "jarvis"]) { const b = env.document.createElement("button"); b.dataset.value = v; b.hidden = v === "jarvis"; env.byId.get("targets").append(b); }
  const open = env.eval("open"), sections = env.byId.get("sections"), wait = () => new Promise((r) => setImmediate(r));
  open("switch"); await wait(); assert.deepEqual(sections.children.map((s) => s.firstElementChild.textContent), ["Pause", "Cores"]);
  opStatus = { pending: [], talk: false, jarvis: true }; env.eval("pages.switch.open()"); await wait(); await wait(); assert.equal(sections.children.length, 3); assert.match(sections.children[1].textContent, /See Jarvis/);
  const lightBtn = sections.querySelector(".act"); await lightBtn.onclick(); assert.equal(posts.length, 0); await lightBtn.onclick(); assert.deepEqual(posts, [["/api/pause", { action: "light" }]]); assert.match(sections.textContent, /Pausing \(light\)/);
  sample = { header: { icon: "cpu" }, sections: [{ title: "Pause", items: [{ kind: "row", icon: "pause.circle.fill", title: "Paused (light)" }, { kind: "actions", parts: [{ label: "Resume Jarvis", icon: "play.fill", tint: "blue", action: "restore" }] }] }, sample.sections[1]] };
  env.eval("pages.switch.open()"); await wait(); await sections.querySelector(".act").onclick(); assert.equal(prompts.length, 2); assert.deepEqual(posts[1], ["/api/pause", { action: "restore" }]);
  await sections.children[1].querySelector(".act").onclick(); await wait(); assert.equal(env.byId.get("view").hidden, false); for (const id of ["log", "modes", "order", "live"]) assert.equal(env.byId.get(id).hidden, true);
  await env.byId.get("view").querySelector(".mini").onclick(); assert.deepEqual(posts[2], ["/api/operator/bring", { window: "Google Chrome - Demo", back: false }]);
});
