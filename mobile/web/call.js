"use strict";

// A live call. Jarvis's brain (the notes of his Obsidian vault) moves with both voices, and the notes he talks about light up.

const call = (() => {
const COLOURS = { speaking: [22, 154, 255], listening: [235, 240, 255], hearing: [48, 209, 88], thinking: [207, 140, 245] };
const NAMES = { connecting: "Calling…", listening: "Listening", transcribing: "Hearing…", thinking: "Thinking", thinking_deep: "Working on it…", speaking: "Speaking" };
const canvas = $("brain"), pen = canvas.getContext("2d");
const calm = matchMedia("(prefers-reduced-motion: reduce)");
let points = null, links = [], sparks = [], frame = 0, sound = null, line = null, state = "connecting", awake = null, last = 0, turn = 0, size = 1, colour = [235, 240, 255];
const bands = new Uint8Array(128);

/** Notes push each other away, links pull: the shape an Obsidian graph has, once, in space. */
function shape(map) {
  let titles = map.notes, pairs = map.links;
  if (titles.length < 12) {   // no vault set up: a brain without names
    titles = Array(90).fill("");
    pairs = titles.flatMap((_, i) => [[i, (i * 7 + 3) % 90], [i, (i * 13 + 5) % 90]]);
  }
  const P = titles.map((title, i) => {
    const y = 1 - 2 * (i + .5) / titles.length, r = Math.sqrt(1 - y * y), a = i * 2.39996;
    return { title, words: title.toLowerCase().split(" ").filter((w) => w.length > 3 && w !== "jarvis"), x: r * Math.cos(a), y, z: r * Math.sin(a), n: 0, lit: 0, band: 2 + i % 46 };
  });
  for (const [a, b] of pairs) { P[a].n++; P[b].n++; }
  for (let step = 0; step < 160; step++) {
    const heat = .06 * (1 - step / 160);
    for (const p of P) { p.fx = -p.x * .5; p.fy = -p.y * .5; p.fz = -p.z * .5; }
    for (let i = 0; i < P.length; i++) for (let k = i + 1; k < P.length; k++) {
      const p = P[i], q = P[k], x = p.x - q.x, y = p.y - q.y, z = p.z - q.z, f = .014 / (x * x + y * y + z * z + .004);
      p.fx += x * f; p.fy += y * f; p.fz += z * f; q.fx -= x * f; q.fy -= y * f; q.fz -= z * f;
    }
    for (const [a, b] of pairs) {
      const p = P[a], q = P[b], f = .9 / Math.sqrt(Math.max(p.n, q.n));
      const x = (q.x - p.x) * f, y = (q.y - p.y) * f, z = (q.z - p.z) * f;
      p.fx += x; p.fy += y; p.fz += z; q.fx -= x; q.fy -= y; q.fz -= z;
    }
    for (const p of P) { const l = Math.hypot(p.fx, p.fy, p.fz) || 1, m = Math.min(l * .1, heat) / l; p.x += p.fx * m; p.y += p.fy * m; p.z += p.fz * m; }
  }
  const far = P.map((p) => Math.hypot(p.x, p.y, p.z)).sort((a, b) => a - b)[Math.floor(P.length * .94)];
  for (const p of P) { const l = Math.hypot(p.x, p.y, p.z) / far, k = (l > 1 ? 1 / l : 1) / far; p.x *= k; p.y *= k; p.z *= k; }
  points = P; links = pairs;
}
/** One soft light, drawn once and reused, so a phone keeps 60 pictures a second. */
const light = (() => {
  const c = document.createElement("canvas"); c.width = c.height = 64;
  const g = c.getContext("2d"), r = g.createRadialGradient(32, 32, 0, 32, 32, 32);
  r.addColorStop(0, "rgb(255 255 255 / .9)"); r.addColorStop(.2, "rgb(255 255 255 / .35)"); r.addColorStop(1, "rgb(255 255 255 / 0)");
  g.fillStyle = r; g.fillRect(0, 0, 64, 64);
  return c;
})();
const tinted = document.createElement("canvas"); tinted.width = tinted.height = 64;
function tint(rgb) {
  const g = tinted.getContext("2d");
  g.globalCompositeOperation = "copy"; g.drawImage(light, 0, 0);
  g.globalCompositeOperation = "source-in"; g.fillStyle = `rgb(${rgb})`; g.fillRect(0, 0, 64, 64);
}

function level(analyser) {
  if (!analyser) return 0;
  analyser.getByteFrequencyData(bands);
  let sum = 0;
  for (let i = 2; i < 48; i++) sum += bands[i];
  return Math.min(1, sum / 46 / 130);
}
function paint(now) {
  frame = requestAnimationFrame(paint);
  if (!points) return;
  const dt = Math.min(50, now - last) / 1000; last = now;
  const talking = sound?.speaking, voice = talking ? level(sound.out) : sound && !sound.muted ? level(sound.in) : (bands.fill(0), 0);
  const mood = talking ? "speaking" : state.startsWith("thinking") || state === "transcribing" ? "thinking" : voice > .16 ? "hearing" : "listening";
  colour = colour.map((c, i) => c + (COLOURS[mood][i] - c) * Math.min(1, dt * 6));
  const rgb = colour.map(Math.round).join(" ");
  size += (1 + voice * .22 - size) * Math.min(1, dt * 12);
  turn += dt * (calm.matches ? .04 : .14 + voice * .5 + (mood === "thinking" ? .35 : 0));
  const ratio = Math.min(2, devicePixelRatio), w = canvas.clientWidth, h = canvas.clientHeight;
  if (canvas.width !== Math.round(w * ratio) || canvas.height !== Math.round(h * ratio)) { canvas.width = Math.round(w * ratio); canvas.height = Math.round(h * ratio); }
  pen.setTransform(ratio, 0, 0, ratio, 0, 0);
  pen.clearRect(0, 0, w, h);
  const R = Math.min(w * .43, h * .43) * size, cos = Math.cos(turn), sin = Math.sin(turn), tilt = Math.sin(now / 5000) * .25, ct = Math.cos(tilt), st = Math.sin(tilt);
  for (const p of points) {
    const x = p.x * cos - p.z * sin, z = p.x * sin + p.z * cos, y = p.y * ct - z * st, d = p.y * st + z * ct, k = 1 / (1 - d * .28);
    p.sx = w / 2 + x * R * k; p.sy = h / 2 + y * R * k; p.d = (d + 1) / 2;
    p.lit = Math.max(0, p.lit - dt * (p.named ? .28 : 1.6));
    if (!p.lit) p.named = false;
    p.beat = bands[p.band] / 255 * (talking || voice > .1 ? 1 : 0);
  }
  tint(rgb);
  pen.globalCompositeOperation = "lighter";
  pen.lineWidth = .8;
  for (const [a, b] of links) {
    const p = points[a], q = points[b], hot = Math.max(p.lit, q.lit) * .5;
    pen.strokeStyle = `rgb(${rgb} / ${(.07 + (p.d + q.d) * .1 + voice * .2 + hot * .4).toFixed(3)})`;
    pen.beginPath(); pen.moveTo(p.sx, p.sy); pen.lineTo(q.sx, q.sy); pen.stroke();
  }
  // Thoughts travel along the links and light the note they reach.
  const wish = calm.matches ? 0 : mood === "thinking" ? 40 : voice > .05 ? 14 + voice * 90 : 3;
  if (sparks.length < 70 && Math.random() < wish * dt && links.length) { const pair = links[Math.floor(Math.random() * links.length)]; sparks.push({ pair: Math.random() < .5 ? pair : [pair[1], pair[0]], at: 0 }); }
  sparks = sparks.filter((s) => {
    s.at += dt * 1.9;
    const p = points[s.pair[0]], q = points[s.pair[1]];
    if (s.at >= 1) { if (!q.named) q.lit = Math.max(q.lit, .55); return false; }
    pen.drawImage(tinted, p.sx + (q.sx - p.sx) * s.at - 6, p.sy + (q.sy - p.sy) * s.at - 6, 12, 12);
    return true;
  });
  for (const p of points) {
    const r = (1 + Math.min(3.2, Math.sqrt(p.n) * .62)) * (.6 + p.d * .7) * (1 + p.beat * .9 + p.lit * .8), glow = r * (4 + p.beat * 5 + p.lit * 5);
    pen.globalAlpha = Math.min(1, .16 + p.d * .3 + p.beat * .5 + p.lit * .6);
    pen.drawImage(tinted, p.sx - glow, p.sy - glow, glow * 2, glow * 2);
    pen.globalAlpha = Math.min(1, .4 + p.d * .6);
    pen.fillStyle = p.lit > .3 ? "#fff" : `rgb(${rgb})`;
    pen.beginPath(); pen.arc(p.sx, p.sy, r, 0, 7); pen.fill();
  }
  pen.globalCompositeOperation = "source-over";
  pen.font = "600 13px -apple-system, system-ui, sans-serif"; pen.textAlign = "center"; pen.fillStyle = "#fff";
  for (const p of points) if (p.named) { pen.globalAlpha = Math.min(1, p.lit * 2); pen.fillText(p.title, Math.max(70, Math.min(w - 70, p.sx)), p.sy - 12); }
  pen.globalAlpha = 1;
}
/** Up to three notes whose names were just spoken. */
function remember(text) {
  if (!points) return;
  const said = new Set(text.toLowerCase().match(/[\p{L}\d]{4,}/gu) ?? []);
  points.map((p) => [p.words.filter((w) => said.has(w)).length / (p.words.length || 1), p]).filter(([s]) => s >= .5).sort((a, b) => b[0] - a[0]).slice(0, 3)
    .forEach(([, p]) => { p.lit = 1; p.named = true; });
}

function status(next, text) { state = next; $("mood").textContent = text ?? NAMES[next] ?? ""; }
function subtitle(who, text) {
  const box = $("subtitles"), before = box.lastElementChild;
  if (who === "jarvis" && before?.className === who) before.append(" " + text); else box.append(element("p", who, text));
  while (box.children.length > 2) box.firstElementChild.remove();
  box.scrollTop = box.scrollHeight;
  remember(text);
}
let waiting = false;   // a task from this call is in the chat
async function start() {
  if (line || sound) return;
  if (!navigator.mediaDevices?.getUserMedia) { alert("Calls need the https address of this app."); return; }
  sound = new Sound();
  const mine = sound;
  $("call").hidden = false; $("subtitles").replaceChildren(); $("mute").setAttribute("aria-pressed", "false");
  status("connecting"); last = performance.now(); frame = requestAnimationFrame(paint);
  if (!points) ask("/api/chat/brain").catch(() => ({ notes: [], links: [] })).then(shape);
  navigator.wakeLock?.request("screen").then((lock) => { if (sound === mine) awake = lock; else lock.release(); }).catch(() => {});
  try {
    await mine.listen((input, rate) => { if (line?.readyState === 1) line.send(to16k(input, rate).buffer); });
  } catch { if (sound === mine) { status("listening", "Allow the microphone first."); setTimeout(() => sound === mine && end(), 2500); } return; }
  if (sound !== mine) return;
  line = new WebSocket(location.origin.replace(/^http/, "ws") + "/api/voice");
  line.binaryType = "arraybuffer";
  line.onopen = () => line?.send('{"type":"app"}');
  waiting = false;
  mine.onquiet = () => { if (line?.readyState === 1) line.send('{"type":"playback_done"}'); };
  line.onmessage = ({ data }) => {
    if (typeof data !== "string") { mine.play(new Int16Array(data)); return; }
    const m = JSON.parse(data);
    if (m.type === "status") status(m.state);
    else if (m.type === "clear_audio") mine.quiet();
    else if (m.type === "transcript") subtitle("me", m.text);
    else if (m.type === "reply_chunk") subtitle("jarvis", m.text);
    else if (m.type === "task") pages.chat.take(m.text).then((ok) => { waiting ||= ok; if (sound === mine) subtitle("task", ok ? "In the chat: " + m.text : "The chat did not take it."); });
    else if (m.type === "hangup") setTimeout(() => sound === mine && end(), Math.min(8000, Math.max(400, (mine.until - mine.audio.currentTime) * 1000 + 350)));
  };
  line.onclose = () => { if (sound === mine) { line = null; status("listening", "Call ended."); setTimeout(() => sound === mine && end(), 1200); } };
}
function end() {
  cancelAnimationFrame(frame);
  if (line) { line.onclose = null; line.close(); line = null; }
  sound?.close(); sound = null;
  awake?.release(); awake = null;
  $("call").hidden = true;
}
$("brain").onclick = () => { if (line?.readyState === 1 && sound.speaking) { sound.quiet(); line.send('{"type":"barge_in"}'); } };
$("hangup").onclick = end;
$("mute").onclick = () => { sound.muted = !sound.muted; $("mute").setAttribute("aria-pressed", sound.muted); };
/** The chat has answered: he says so while the call still runs. */
function answered(text) { if (waiting && line?.readyState === 1) { waiting = false; line.send(JSON.stringify({ type: "task_done", text: text.slice(0, 1500) })); } }
return { start, end, answered };
})();
