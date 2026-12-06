#!/usr/bin/env python3
"""Render dark & light M5 Pro Power-vs-Speed Efficiency Curve SVGs (and optional 2x PNGs).

Reads jarvis_core_guard/power_efficiency_curve.json (or docs/power-efficiency-curve.json)
and produces crisp vector SVGs that match Jarvis Switch's native dark/light README aesthetic.
"""

from __future__ import annotations

import argparse
import html
import json
import math
import subprocess
import sys
import tempfile
from pathlib import Path


THEMES = {
    "dark": {
        "bg": "#0d1117",
        "panel": "#161b22",
        "border": "#30363d",
        "grid": "#262c36",
        "text": "#f0f6fc",
        "muted": "#8b949e",
        "subtle": "#6e7681",
        "cruise_fill": "rgba(45, 212, 191, 0.13)",
        "cruise_stroke": "#2dd4bf",
        "ceiling": "#f59e0b",
        "frontier": "#58a6ff",
        "idle": "#8b949e",
        "eco": "#3fb950",
        "cruise": "#2dd4bf",
        "auto": "#58a6ff",
        "burst": "#f97316",
        "bar_bg": "#21262d",
        "badge_ok_bg": "rgba(63, 185, 80, 0.16)",
        "badge_ok_fg": "#3fb950",
        "badge_warn_bg": "rgba(249, 115, 22, 0.18)",
        "badge_warn_fg": "#fb923c",
        "star_bg": "rgba(45, 212, 191, 0.18)",
        "star_fg": "#2dd4bf",
    },
    "light": {
        "bg": "#ffffff",
        "panel": "#f6f8fa",
        "border": "#d0d7de",
        "grid": "#e5e9ef",
        "text": "#1f2328",
        "muted": "#57606a",
        "subtle": "#6e7781",
        "cruise_fill": "rgba(13, 148, 136, 0.11)",
        "cruise_stroke": "#0d9488",
        "ceiling": "#d97706",
        "frontier": "#0969da",
        "idle": "#6e7781",
        "eco": "#1a7f37",
        "cruise": "#0d9488",
        "auto": "#0969da",
        "burst": "#d95d16",
        "bar_bg": "#eaeef2",
        "badge_ok_bg": "rgba(26, 127, 55, 0.12)",
        "badge_ok_fg": "#1a7f37",
        "badge_warn_bg": "rgba(217, 93, 22, 0.14)",
        "badge_warn_fg": "#bc4c00",
        "star_bg": "rgba(13, 148, 136, 0.14)",
        "star_fg": "#0f766e",
    },
}


def regime_of(pt: dict) -> str:
    pid = pt.get("id", "")
    if pid == "idle":
        return "idle"
    if pid.startswith("low"):
        return "eco"
    if pid.startswith("cruise"):
        return "cruise"
    if pid.startswith("high"):
        return "burst"
    return "auto"


def short_label(pt: dict) -> str:
    mapping = {
        "idle": "Idle",
        "low_1l": "Low 1L",
        "low_2l": "Low 2L",
        "cruise_60w": "Cruise 60W (1L)",
        "cruise_70w": "Cruise 70W (1L)",
        "cruise_65w_2l": "Cruise 65W (2L)",
        "auto_1l": "Auto 1L",
        "auto_2l": "Auto 2L",
        "high_1l": "High 1L",
        "high_2l": "High 2L",
    }
    return mapping.get(pt.get("id", ""), pt.get("label", pt.get("id", "?")))


def pareto_frontier(points: list[dict]) -> list[dict]:
    """Upper-left frontier of (mean_system_w, effective_tok_s): higher tok/s for equal or less W."""
    valid = [p for p in points if p.get("mean_system_w") is not None and p.get("effective_tok_s") is not None]
    valid.sort(key=lambda p: (p["mean_system_w"], -p["effective_tok_s"]))
    front: list[dict] = []
    best_y = -1.0
    for p in valid:
        y = p["effective_tok_s"]
        if y > best_y + 1e-6:
            front.append(p)
            best_y = y
    return front


def place_labels(coords: list[tuple[dict, float, float]], x_min: float, x_max: float, y_min: float, y_max: float) -> list[tuple[dict, float, float, float, float, str]]:
    """Collision-avoidant label placement that avoids both other labels and every plotted dot."""
    # Hand-tuned preferred offsets for the standard M5 Pro sweep points so dense clusters stay razor-clean.
    preferred: dict[str, tuple[float, float, str]] = {
        "idle": (12, -2, "start"),
        "low_1l": (-12, 4, "end"),
        "low_2l": (-14, -10, "end"),
        "cruise_60w": (-12, 16, "end"),
        "cruise_70w": (12, 18, "start"),
        "cruise_65w_2l": (-14, -14, "end"),
        "auto_1l": (12, 22, "start"),
        "high_1l": (12, -10, "start"),
        "auto_2l": (-14, -14, "end"),
        "high_2l": (14, -6, "start"),
    }
    placed_boxes: list[tuple[float, float, float, float]] = []
    dot_boxes = [(px - 10, py - 10, px + 10, py + 10) for _, px, py in coords]
    out = []
    order = sorted(coords, key=lambda item: (-item[0].get("effective_tok_s", 0), item[1]))
    fallback_candidates = [
        (12, -10, "start"),
        (-12, -10, "end"),
        (12, 16, "start"),
        (-12, 16, "end"),
        (0, -18, "middle"),
        (0, 22, "middle"),
        (14, 4, "start"),
        (-14, 4, "end"),
    ]
    for pt, px, py in order:
        lbl = short_label(pt)
        w = max(62, len(lbl) * 6.8 + 14)
        h = 26
        pid = pt.get("id", "")
        cands = ([preferred[pid]] if pid in preferred else []) + fallback_candidates
        chosen = None
        for idx_c, (dx, dy, anchor) in enumerate(cands):
            lx = px + dx
            ly = py + dy
            if anchor == "start":
                bx0, bx1 = lx, lx + w
            elif anchor == "end":
                bx0, bx1 = lx - w, lx
            else:
                bx0, bx1 = lx - w / 2, lx + w / 2
            by0, by1 = ly - 13, ly + h - 13
            if bx0 < x_min + 4 or bx1 > x_max - 4 or by0 < y_min + 4 or by1 > y_max - 4:
                continue
            hit_label = any(not (bx1 + 4 < ox0 or bx0 - 4 > ox1 or by1 + 3 < oy0 or by0 - 3 > oy1) for ox0, oy0, ox1, oy1 in placed_boxes)
            hit_dot = any(not (bx1 + 2 < dx0 or bx0 - 2 > dx1 or by1 + 2 < dy0 or by0 - 2 > dy1) for dx0, dy0, dx1, dy1 in dot_boxes)
            if not hit_label and (not hit_dot or idx_c == 0 and pid in preferred):
                chosen = (lx, ly, anchor, (bx0, by0, bx1, by1))
                break
        if chosen is None:
            dx, dy, anchor = cands[0]
            lx = min(max(px + dx, x_min + 8), x_max - w - 8)
            ly = min(max(py + dy, y_min + 18), y_max - 16)
            chosen = (lx, ly, anchor, (lx, ly - 13, lx + w, ly + h - 13))
        lx, ly, anchor, box = chosen
        placed_boxes.append(box)
        out.append((pt, px, py, lx, ly, anchor))
    return out


def render_svg(data: dict, theme_name: str) -> str:
    t = THEMES[theme_name]
    points = data.get("points", [])
    active_pts = [p for p in points if p.get("id") != "idle" and p.get("wh_per_1k_tok")]

    # Identify winners
    best_overall = min(active_pts, key=lambda p: p["wh_per_1k_tok"]) if active_pts else None
    cruise_pts = [
        p for p in active_pts
        if 55.0 <= (p.get("mean_system_w") or 0) <= 74.5 and p.get("ac_sustainable", True) is not False
    ]
    best_cruise = min(cruise_pts, key=lambda p: p["wh_per_1k_tok"]) if cruise_pts else None

    W, H = 1240, 590
    font = "-apple-system, BlinkMacSystemFont, 'SF Pro Display', 'Helvetica Neue', Helvetica, Arial, sans-serif"
    mono = "'SF Mono', ui-monospace, Menlo, Monaco, Consolas, monospace"

    # Left scatter plot bounds
    lx0, ly0, lw, lh = 26, 86, 610, 444
    px0, py0, px1, py1 = lx0 + 62, ly0 + 46, lx0 + lw - 24, ly0 + lh - 52

    max_w = max([105.0] + [(p.get("mean_system_w") or 0) + 12 for p in points])
    max_w = math.ceil(max_w / 10.0) * 10.0
    max_tok = max([75.0] + [(p.get("effective_tok_s") or 0) * 1.22 for p in points])
    max_tok = math.ceil(max_tok / 20.0) * 20.0

    def sx(w_val: float) -> float:
        return px0 + (w_val / max_w) * (px1 - px0)

    def sy(tok_val: float) -> float:
        return py1 - (tok_val / max_tok) * (py1 - py0)

    # Right bar chart bounds
    rx0, ry0, rw, rh = 656, 86, 558, 444

    parts: list[str] = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" role="img">',
        f"<title>Apple M5 Pro Local LLM Power vs. Throughput Efficiency Curve</title>",
        f'<rect width="{W}" height="{H}" rx="18" fill="{t["bg"]}" stroke="{t["border"]}" stroke-width="1"/>',
    ]

    # Header
    machine = html.escape(str(data.get("machine", "Apple M5 Pro")))
    engine = html.escape(str(data.get("engine", "Splash (MLX)")))
    adapter_w = data.get("adapter_limit_w") or 94
    model_short = str(data.get("model", "")).split("/")[-1]
    parts.append(
        f'<text x="28" y="37" fill="{t["text"]}" font-family="{font}" font-size="21" font-weight="700">'
        f'M5 Pro Power vs. Throughput Efficiency Curve</text>'
    )
    parts.append(
        f'<text x="28" y="61" fill="{t["muted"]}" font-family="{font}" font-size="12.5">'
        f'{machine} · {html.escape(model_short)} · {engine} · AppleSMC ({int(adapter_w)} W)</text>'
    )

    # Top-right summary pill (cleanly aligned with title row, zero overlap with subtitle)
    if best_cruise:
        pill_txt = (
            f'Best 55–74 W Long-Haul: {short_label(best_cruise)} · '
            f'{best_cruise["mean_system_w"]:.1f} W · {best_cruise["effective_tok_s"]:.0f} tok/s · '
            f'{best_cruise["wh_per_1k_tok"]:.2f} Wh/1k'
        )
        parts.append(
            f'<rect x="{W - 476}" y="16" width="448" height="30" rx="15" fill="{t["star_bg"]}" stroke="{t["cruise_stroke"]}" stroke-width="1"/>'
            f'<text x="{W - 252}" y="35.5" text-anchor="middle" fill="{t["star_fg"]}" font-family="{font}" font-size="11.5" font-weight="600">'
            f'★ {html.escape(pill_txt)}</text>'
        )

    # Left panel card
    parts.append(f'<rect x="{lx0}" y="{ly0}" width="{lw}" height="{lh}" rx="12" fill="{t["panel"]}" stroke="{t["border"]}" stroke-width="1"/>')
    parts.append(
        f'<text x="{lx0 + 18}" y="{ly0 + 27}" fill="{t["text"]}" font-family="{font}" font-size="14" font-weight="650">'
        f'System Power vs. Effective Throughput</text>'
    )
    parts.append(
        f'<text x="{lx0 + lw - 18}" y="{ly0 + 27}" text-anchor="end" fill="{t["muted"]}" font-family="{font}" font-size="11.5">'
        f'Upper-left = faster per watt</text>'
    )

    # Shaded 55-74 W cruise band
    cx0, cx1 = sx(55.0), sx(74.0)
    parts.append(f'<rect x="{cx0:.1f}" y="{py0:.1f}" width="{cx1 - cx0:.1f}" height="{py1 - py0:.1f}" fill="{t["cruise_fill"]}"/>')
    parts.append(f'<line x1="{cx0:.1f}" y1="{py0:.1f}" x2="{cx0:.1f}" y2="{py1:.1f}" stroke="{t["cruise_stroke"]}" stroke-opacity="0.45" stroke-dasharray="3 3"/>')
    parts.append(f'<line x1="{cx1:.1f}" y1="{py0:.1f}" x2="{cx1:.1f}" y2="{py1:.1f}" stroke="{t["cruise_stroke"]}" stroke-opacity="0.45" stroke-dasharray="3 3"/>')
    parts.append(
        f'<text x="{(cx0 + cx1)/2:.1f}" y="{py0 + 15:.1f}" text-anchor="middle" fill="{t["cruise_stroke"]}" '
        f'font-family="{font}" font-size="10.5" font-weight="650">55–74 W CRUISE</text>'
    )

    # Grid lines & ticks
    for w_tick in range(0, int(max_w) + 1, 20):
        x = sx(w_tick)
        parts.append(f'<line x1="{x:.1f}" y1="{py0:.1f}" x2="{x:.1f}" y2="{py1:.1f}" stroke="{t["grid"]}" stroke-width="1"/>')
        parts.append(
            f'<text x="{x:.1f}" y="{py1 + 18:.1f}" text-anchor="middle" fill="{t["muted"]}" font-family="{mono}" font-size="11">{w_tick} W</text>'
        )
    y_step = 20 if max_tok <= 140 else (40 if max_tok <= 240 else 50)
    for y_tick in range(0, int(max_tok) + 1, y_step):
        y = sy(y_tick)
        parts.append(f'<line x1="{px0:.1f}" y1="{y:.1f}" x2="{px1:.1f}" y2="{y:.1f}" stroke="{t["grid"]}" stroke-width="1"/>')
        parts.append(
            f'<text x="{px0 - 10:.1f}" y="{y + 4:.1f}" text-anchor="end" fill="{t["muted"]}" font-family="{mono}" font-size="11">{y_tick}</text>'
        )

    # Continuous adapter ceiling line (~84 W for 94 W adapter)
    cont_ceil = round(float(adapter_w) * 0.895, 1)
    if cont_ceil < max_w:
        ax = sx(cont_ceil)
        parts.append(f'<line x1="{ax:.1f}" y1="{py0:.1f}" x2="{ax:.1f}" y2="{py1:.1f}" stroke="{t["ceiling"]}" stroke-width="1.4" stroke-dasharray="5 4"/>')
        parts.append(
            f'<text x="{ax - 4:.1f}" y="{py1 - 8:.1f}" text-anchor="end" fill="{t["ceiling"]}" font-family="{font}" font-size="10.5" font-weight="600">'
            f'AC ceiling (~{cont_ceil:.0f} W)</text>'
        )

    # Axis titles
    parts.append(
        f'<text x="{(px0 + px1)/2:.1f}" y="{ly0 + lh - 12}" text-anchor="middle" fill="{t["muted"]}" font-family="{font}" font-size="12">'
        f'Mean Whole-System Power · AppleSMC PSTR (Watts)</text>'
    )
    parts.append(
        f'<text x="{lx0 + 18}" y="{(py0 + py1)/2:.1f}" text-anchor="middle" fill="{t["muted"]}" font-family="{font}" font-size="12" '
        f'transform="rotate(-90 {lx0 + 18} {(py0 + py1)/2:.1f})">Effective Throughput (tok/s)</text>'
    )

    # Pareto frontier line
    front = pareto_frontier(points)
    if len(front) >= 2:
        pts_str = " ".join(f"{sx(p['mean_system_w']):.1f},{sy(p['effective_tok_s']):.1f}" for p in front)
        parts.append(f'<polyline points="{pts_str}" fill="none" stroke="{t["frontier"]}" stroke-width="2" stroke-opacity="0.65" stroke-dasharray="5 4"/>')

    # Points & labels
    coords = []
    for p in points:
        mw = p.get("mean_system_w")
        ts = p.get("effective_tok_s")
        if mw is None or ts is None:
            continue
        coords.append((p, sx(mw), sy(ts)))

    for pt, px, py, lx, ly, anchor in place_labels(coords, px0, px1, py0, py1):
        reg = regime_of(pt)
        col = t[reg]
        is_winner = (best_cruise and pt.get("id") == best_cruise.get("id")) or (best_overall and pt.get("id") == best_overall.get("id"))
        if is_winner:
            parts.append(f'<circle cx="{px:.1f}" cy="{py:.1f}" r="10.5" fill="none" stroke="{col}" stroke-width="2" stroke-opacity="0.5"/>')
        parts.append(f'<circle cx="{px:.1f}" cy="{py:.1f}" r="6" fill="{col}" stroke="{t["panel"]}" stroke-width="2"/>')
        lbl = html.escape(short_label(pt))
        sub = f'{pt["mean_system_w"]:.0f}W · {pt["effective_tok_s"]:.0f} t/s'
        parts.append(
            f'<text x="{lx:.1f}" y="{ly:.1f}" text-anchor="{anchor}" fill="{t["text"]}" font-family="{font}" font-size="11.2" font-weight="650">{lbl}</text>'
        )
        parts.append(
            f'<text x="{lx:.1f}" y="{ly + 12:.1f}" text-anchor="{anchor}" fill="{t["muted"]}" font-family="{mono}" font-size="9.8">{sub}</text>'
        )

    # Right panel card: Wh per 1,000 tokens bar chart
    parts.append(f'<rect x="{rx0}" y="{ry0}" width="{rw}" height="{rh}" rx="12" fill="{t["panel"]}" stroke="{t["border"]}" stroke-width="1"/>')
    parts.append(
        f'<text x="{rx0 + 18}" y="{ry0 + 27}" fill="{t["text"]}" font-family="{font}" font-size="14" font-weight="650">'
        f'Energy per 1,000 Tokens (Wh / 1k tok)</text>'
    )
    parts.append(
        f'<text x="{rx0 + rw - 18}" y="{ry0 + 27}" text-anchor="end" fill="{t["muted"]}" font-family="{font}" font-size="11.5">'
        f'Lower is more efficient</text>'
    )

    max_wh = max([0.45] + [(p.get("wh_per_1k_tok") or 0) for p in active_pts]) * 1.15
    bar_left = rx0 + 146
    bar_w_max = rw - 294
    row_top = ry0 + 50
    row_h = min(42.0, (rh - 66.0) / max(len(active_pts), 1))

    for idx, p in enumerate(active_pts):
        reg = regime_of(p)
        col = t[reg]
        wh = p["wh_per_1k_tok"]
        tpw = p.get("tok_per_w") or 0.0
        mw = p.get("mean_system_w") or 0.0
        peak_w = p.get("peak_system_w") or mw
        ac_ok = p.get("ac_sustainable") if "ac_sustainable" in p else (mw <= 82.0)
        y_mid = row_top + idx * row_h + row_h * 0.5

        is_best_cruise = best_cruise and p.get("id") == best_cruise.get("id")
        is_best_overall = best_overall and p.get("id") == best_overall.get("id")

        if is_best_cruise:
            parts.append(
                f'<rect x="{rx0 + 10}" y="{y_mid - row_h * 0.44:.1f}" width="{rw - 20}" height="{row_h * 0.88:.1f}" '
                f'rx="8" fill="{t["cruise_fill"]}" stroke="{t["cruise_stroke"]}" stroke-opacity="0.45" stroke-width="1"/>'
            )

        name_txt = html.escape(short_label(p))
        parts.append(
            f'<text x="{rx0 + 18}" y="{y_mid - 2:.1f}" fill="{t["text"]}" font-family="{font}" font-size="12" font-weight="{"700" if (is_best_cruise or is_best_overall) else "600"}">{name_txt}</text>'
        )
        parts.append(
            f'<text x="{rx0 + 18}" y="{y_mid + 12:.1f}" fill="{t["muted"]}" font-family="{mono}" font-size="10">{mw:.1f} W · {tpw:.2f} tok/W</text>'
        )

        # Track & bar
        bw = max(6.0, (wh / max_wh) * bar_w_max)
        parts.append(f'<rect x="{bar_left:.1f}" y="{y_mid - 7:.1f}" width="{bar_w_max:.1f}" height="14" rx="7" fill="{t["bar_bg"]}"/>')
        parts.append(f'<rect x="{bar_left:.1f}" y="{y_mid - 7:.1f}" width="{bw:.1f}" height="14" rx="7" fill="{col}"/>')

        # Value + AC/assist badge
        val_x = bar_left + bar_w_max + 10
        parts.append(
            f'<text x="{val_x:.1f}" y="{y_mid + 4:.1f}" fill="{t["text"]}" font-family="{mono}" font-size="11.5" font-weight="700">{wh:.3f} Wh</text>'
        )
        badge_x = rx0 + rw - 78
        if is_best_overall:
            b_bg, b_fg, b_txt = t["badge_ok_bg"], t["badge_ok_fg"], "★ Min Wh"
        elif is_best_cruise:
            b_bg, b_fg, b_txt = t["star_bg"], t["star_fg"], "★ Cruise"
        elif not ac_ok:
            b_bg, b_fg, b_txt = t["badge_warn_bg"], t["badge_warn_fg"], "Batt assist"
        elif reg == "burst":
            b_bg, b_fg, b_txt = t["badge_warn_bg"], t["badge_warn_fg"], "Burst"
        elif peak_w > 85.0:
            b_bg, b_fg, b_txt = t["bar_bg"], t["muted"], f"Pk {peak_w:.0f} W"
        else:
            b_bg, b_fg, b_txt = t["badge_ok_bg"], t["badge_ok_fg"], "AC steady"
        parts.append(f'<rect x="{badge_x:.1f}" y="{y_mid - 10:.1f}" width="66" height="20" rx="10" fill="{b_bg}"/>')
        parts.append(
            f'<text x="{badge_x + 33:.1f}" y="{y_mid + 3.5:.1f}" text-anchor="middle" fill="{b_fg}" font-family="{font}" font-size="9.6" font-weight="650">{b_txt}</text>'
        )

    # Footer legend
    fy = H - 25
    legend_items = [
        ("Eco (Low Power)", t["eco"]),
        ("Cruise 55–74 W", t["cruise"]),
        ("Automatic", t["auto"]),
        ("High Power Burst", t["burst"]),
    ]
    lx = 30
    for lbl, col in legend_items:
        parts.append(f'<circle cx="{lx + 5}" cy="{fy - 4}" r="5" fill="{col}"/>')
        parts.append(f'<text x="{lx + 15}" y="{fy}" fill="{t["muted"]}" font-family="{font}" font-size="11.5">{lbl}</text>')
        lx += 16 + len(lbl) * 6.8 + 18

    parts.append(
        f'<text x="{W - 28}" y="{fy}" text-anchor="end" fill="{t["subtle"]}" font-family="{font}" font-size="11">'
        f'Warm-cache multi-turn · Cruise paces background duty; interactive turns burst up to High Power</text>'
    )
    parts.append("</svg>\n")
    return "".join(parts)


def svg_to_png(svg_path: Path, png_path: Path, width: int = 2480, height: int = 1180) -> None:
    """Rasterize SVG to crisp 2x Retina PNG via macOS WebKit (zero external deps)."""
    swift_code = r"""
import AppKit
import Foundation
import WebKit

final class Renderer: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    let outPath: String
    let size: NSSize
    init(svgURL: URL, outPath: String, width: CGFloat, height: CGFloat) {
        self.outPath = outPath
        self.size = NSSize(width: width, height: height)
        let cfg = WKWebViewConfiguration()
        self.webView = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: cfg)
        super.init()
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        let svg = (try? String(contentsOf: svgURL, encoding: .utf8)) ?? ""
        let html = "<!doctype html><html><body style='margin:0;padding:0;overflow:hidden;background:transparent'>\(svg)</body></html>"
        webView.loadHTMLString(html, baseURL: nil)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            let snap = WKSnapshotConfiguration()
            snap.rect = NSRect(origin: .zero, size: self.size)
            snap.snapshotWidth = NSNumber(value: Int(self.size.width * 2))
            webView.takeSnapshot(with: snap) { img, err in
                if let img, let tiff = img.tiffRepresentation,
                   let rep = NSBitmapImageRep(data: tiff),
                   let data = rep.representation(using: .png, properties: [:]) {
                    try? data.write(to: URL(fileURLWithPath: self.outPath))
                    exit(0)
                }
                fputs("Snapshot failed: \(String(describing: err))\n", stderr)
                exit(1)
            }
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let svgURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outPath = CommandLine.arguments[2]
let w = CGFloat(Double(CommandLine.arguments[3]) ?? 1240)
let h = CGFloat(Double(CommandLine.arguments[4]) ?? 590)
let r = Renderer(svgURL: svgURL, outPath: outPath, width: w, height: h)
withExtendedLifetime(r) { app.run() }
"""
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp) / "render_svg.swift"
        src.write_text(swift_code, encoding="utf-8")
        subprocess.run(
            ["/usr/bin/swift", str(src), str(svg_path.resolve()), str(png_path.resolve()), str(width // 2), str(height // 2)],
            check=True,
            timeout=30,
        )


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("input_json", help="Path to power_efficiency_curve.json")
    ap.add_argument("--out-dir", default="docs", help="Output directory for SVG/PNG charts")
    ap.add_argument("--no-png", action="store_true", help="Skip 2x PNG rasterization")
    args = ap.parse_args()

    data = json.loads(Path(args.input_json).read_text(encoding="utf-8"))
    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    for theme in ("dark", "light"):
        svg_path = out_dir / f"power-efficiency-curve-{theme}.svg"
        svg_path.write_text(render_svg(data, theme), encoding="utf-8")
        print(f"WROTE {svg_path}")
        if not args.no_png:
            png_path = out_dir / f"power-efficiency-curve-{theme}.png"
            svg_to_png(svg_path, png_path)
            print(f"WROTE {png_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
