"use strict";

// The app around the three pages: menu, drawing helpers and requests.

const $ = (id) => document.getElementById(id);
const linkKey = location.hash.slice(1);
const headers = /^[A-Za-z0-9_-]{43}$/.test(linkKey) ? { Authorization: "Bearer " + linkKey } : {};

function element(tag, className, ...children) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  node.append(...children.filter((child) => child != null && child !== "" && child !== false));
  return node;
}
function tinted(node, tint) {
  if (tint) node.style.setProperty("--tint", "var(--" + tint + ")");
  return node;
}
function icon(name, tint) {
  const node = tinted(element("span", "icon"), tint);
  node.style.setProperty("--icon", 'url("/icons/' + name.replaceAll(".", "_") + '.png")');
  node.setAttribute("aria-hidden", "true");
  return node;
}
/** Change only what differs, so bars glide, opened details stay open and nothing flickers. */
function morph(old, fresh) {
  if (old.nodeType !== fresh.nodeType || old.nodeName !== fresh.nodeName) { old.replaceWith(fresh); return; }
  if (old.nodeType === Node.TEXT_NODE) { if (old.data !== fresh.data) old.data = fresh.data; return; }
  if (fresh.nodeName === "BUTTON") {
    old.onclick = fresh.onclick;
    old.disabled = fresh.disabled;
    for (const key of ["aria-label", "aria-checked", "aria-busy"]) { if (fresh.hasAttribute(key)) old.setAttribute(key, fresh.getAttribute(key)); else old.removeAttribute(key); }
  }
  if (old.className !== fresh.className) old.className = fresh.className;
  if (old.title !== fresh.title) old.title = fresh.title;
  if (old.style.cssText !== fresh.style.cssText) old.style.cssText = fresh.style.cssText;
  for (const name of ["href", "src", "download"]) if (old.getAttribute(name) !== fresh.getAttribute(name)) { if (fresh.hasAttribute(name)) old.setAttribute(name, fresh.getAttribute(name)); else old.removeAttribute(name); }
  const was = [...old.childNodes], now = [...fresh.childNodes];
  now.forEach((child, index) => (was[index] ? morph(was[index], child) : old.append(child)));
  was.slice(now.length).forEach((child) => child.remove());
}
function show(id, ...children) {
  const fresh = $(id).cloneNode(false);
  fresh.append(...children);
  morph($(id), fresh);
}

/** Ask this Mac. A refusal arrives as one plain sentence. */
async function ask(path, body, type = "application/json", opts = {}) {
  const request = body === undefined ? { headers } : {
    method: "POST", headers: { "Content-Type": type, "X-Jarvis-App": "1" }, body: body instanceof Blob ? body : JSON.stringify(body),
  };
  const control = new AbortController(), stop = () => control.abort();
  const ms = opts.timeout ?? (body === undefined ? 15000 : 65000);
  if (opts.signal?.aborted) stop(); else opts.signal?.addEventListener("abort", stop, { once: true });
  const limit = ms > 0 ? setTimeout(stop, ms) : null;
  let response;
  try { response = await fetch(path, { ...request, cache: "no-store", signal: control.signal }); } catch { throw Error("Your Mac can't be reached."); }
  finally { clearTimeout(limit); opts.signal?.removeEventListener("abort", stop); }
  const value = await response.json().catch(() => ({}));
  if (!response.ok) throw Error(value.error ?? "That didn't work.");
  return value;
}
const choice = (box, value) => { for (const b of $(box).children) b.setAttribute("aria-pressed", b.dataset.value === value); };

const pages = {};
let page = null;
function open(name, arg) {
  if (!pages[name]) name = "chat";
  if (page === name && !arg) return;
  if (page) pages[page].close();
  page = name;
  for (const key in pages) $(key).hidden = key !== name;
  choice("pages", name);
  try { localStorage.setItem("page", name); } catch { /* private browsing */ }
  pages[name].open(arg);
}

addEventListener("DOMContentLoaded", () => {
  for (const b of $("pages").children) b.onclick = () => open(b.dataset.value);
  $("menu").addEventListener("click", (event) => { if (event.target.closest("a, button")) $("menu").open = false; });
  document.addEventListener("click", (event) => { if (!$("menu").contains(event.target)) $("menu").open = false; });
  document.addEventListener("visibilitychange", () => (document.hidden ? pages[page].close() : pages[page].open()));
  // The keyboard of an iPhone covers the page instead of shrinking it.
  // Opened from its Home Screen, iOS reports a height that is short by the status bar: use the whole screen then.
  const fit = () => {
    const root = document.documentElement, seen = visualViewport.height;
    const full = innerWidth > innerHeight ? Math.min(screen.width, screen.height) : Math.max(screen.width, screen.height);
    const short = full - seen, typing = short > 150 && navigator.maxTouchPoints > 0;
    root.style.setProperty("--height", (navigator.standalone && short > 0 && short < 70 ? full : seen) + "px");
    root.classList.toggle("typing", typing && Boolean(document.activeElement?.matches("input, textarea")));
  };
  visualViewport?.addEventListener("resize", () => { fit(); scrollTo(0, 0); });
  if (visualViewport) { fit(); document.addEventListener("visibilitychange", () => { if (!document.hidden) fit(); }); }
  let start = null;
  try { start = localStorage.getItem("page"); } catch { /* private browsing */ }
  open(start ?? "chat");
});
