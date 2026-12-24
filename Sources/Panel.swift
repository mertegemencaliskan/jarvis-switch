import SwiftUI

/// Measured height of the panel content, so the popover can scroll on short screens.
/// (An ObservableObject rather than @State, so the app builds with the Command Line Tools alone.)
final class PanelLayout: ObservableObject {
    static let shared = PanelLayout()
    @Published var contentHeight: CGFloat = 600
}

private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The panel that opens from the menu-bar icon.
struct PanelView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var layout = PanelLayout.shared
    var scrollable = true

    var body: some View {
        if scrollable {
            let maxHeight = max(400, (NSScreen.main?.visibleFrame.height ?? 900) - 40)
            ScrollView(.vertical, showsIndicators: layout.contentHeight > maxHeight) {
                content
                    .background(GeometryReader { g in Color.clear.preference(key: HeightKey.self, value: g.size.height) })
            }
            .onPreferenceChange(HeightKey.self) { h in if h > 0 && abs(h - layout.contentHeight) > 0.5 { layout.contentHeight = h } }
            .frame(width: 340, height: min(layout.contentHeight, maxHeight))
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            StatusHeader()
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(panelSections(store.panelInput(now: ctx.date)), id: \.title) { section in
                        SectionHeader(title: section.title, trailing: section.trailing)
                        Card { PanelItemList(items: section.items) }
                    }
                }
            }
            if store.resolved.offloadConfigured {
                SectionHeader(title: "Pause")
                pauseCard
            }
            footer
        }
        .padding(14)
        .frame(width: 340)
    }

    // MARK: pause

    private var pauseCard: some View {
        let s = store.snap, r = store.resolved
        return Card {
            if let busy = store.offloadBusy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(busy).font(.system(size: 13))
                }
            } else if s.offload.active {
                InfoRow(icon: "pause.circle.fill", title: "Paused" + (s.offload.mode.map { " (\($0))" } ?? ""), tint: .indigo,
                        trailing: s.offload.purpose)
                if r.offload?.restore != nil {
                    Button { store.restore() } label: {
                        Label("Resume \(r.name)", systemImage: "play.fill")
                    }
                    .buttonStyle(PanelButtonStyle(prominent: true))
                }
            } else {
                HStack(spacing: 8) {
                    if r.offload?.light != nil {
                        Button { store.offloadLight() } label: { Label("Light", systemImage: "pause") }
                            .help(r.offload?.lightLabel ?? "Release the model's memory; resumes in seconds")
                    }
                    if r.offload?.deep != nil {
                        Button { store.offloadDeep() } label: { Label("Deep", systemImage: "moon.zzz") }
                            .help(r.offload?.deepLabel ?? "Stop the model server; frees the most memory")
                    }
                }
                .buttonStyle(PanelButtonStyle())
                Text("Pause \(r.name) and free its memory for another task. Resume with one click.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let res = store.result, Date().timeIntervalSince(res.at) < 600 {
                Text(res.text).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: footer

    private var footer: some View {
        VStack(spacing: 9) {
            if let v = store.updateAvailable {
                Button { store.copyUpgradeCommand() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
                        Text("Version \(v) is available").font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text("Copy brew command").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.accentColor.opacity(0.12)))
                }
                .buttonStyle(.plain)
            }
            if store.resolved.screen != nil {
                Button { store.openScreen() } label: { Label("See \(store.resolved.name)’s screen", systemImage: "display") }
                    .buttonStyle(PanelButtonStyle())
            }
            HStack(spacing: 8) {
                Button { store.openSettings() } label: { Label("Settings", systemImage: "gearshape") }
                    .keyboardShortcut(",", modifiers: .command)
                Button { NSApp.terminate(nil) } label: { Label("Quit", systemImage: "power") }
                    .keyboardShortcut("q", modifiers: .command)
            }
            .buttonStyle(PanelButtonStyle())
            HStack(spacing: 6) {
                if store.resolved.dashboard != nil {
                    Button { store.openDashboard() } label: {
                        HStack(spacing: 3) { Text("Open OpenClaw"); Image(systemName: "arrow.up.right") }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(updatedLabel(now: ctx.date)).monospacedDigit()
                }
                .foregroundStyle(.tertiary)
                Button { store.refresh(full: true) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Refresh now")
                    .keyboardShortcut("r", modifiers: .command)
            }
            .font(.system(size: 11))
            .padding(.horizontal, 2)
        }
    }

    private func updatedLabel(now: Date) -> String {
        let t = store.snap.updatedAt
        if t == .distantPast { return "Updating…" }
        let s = max(0, now.timeIntervalSince(t))
        if s < 2 { return store.resolved.refreshSeconds <= 2 ? "Live" : "Updated just now" }
        return "Updated \(formatDuration(s)) ago"
    }
}

/// Assistant name, OpenClaw version and uptime, and the status pill.
struct StatusHeader: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let kind = store.kind, header = panelHeader(store.panelInput())
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(LinearGradient(colors: [kind.color.opacity(0.95), kind.color.opacity(0.62)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: kind.glyph)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .bounce(on: kind.title)
            }
            .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(store.resolved.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(header.subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
            }
            .layoutPriority(1)
            Spacer(minLength: 6)
            Pill(text: kind.title, color: kind.color)
        }
        .padding(.horizontal, 2)
    }
}

// MARK: - helpers

/// "mlx-community/Qwen3.8-27B-4bit" -> "Qwen3.8-27B".
func shortModelName(_ id: String) -> String {
    var s = String(id.split(separator: "/").last ?? Substring(id))
    if Quality.ggufWeightFormat(from: s) != nil, let separator = s.lastIndex(of: ":") {
        s.removeSubrange(separator...)
    }
    let suffix = "[-_.](\\d+[-_]?bits?|mlx|gguf|ud-[iq]\\d[\\w]*|q\\d[\\w]*|iq\\d[\\w]*|tq\\d[\\w]*|mxfp4|nvfp4|int\\d+|fp16|bf16|f16|awq|gptq|instruct-mlx)$"
    while let r = s.range(of: suffix, options: [.regularExpression, .caseInsensitive]), r.lowerBound > s.startIndex {
        s.removeSubrange(r)
    }
    return s.isEmpty ? id : s
}

func runtimeShort(_ r: String) -> String {
    if r == "Splash (GGUF)" { return "Splash · GGUF" }
    if r.hasPrefix("Splash") { return "Splash · MLX" }
    if r.hasPrefix("OpenAI") { return "OpenAI API" }
    return r
}

func pressureLabel(_ p: String) -> String {
    switch p.lowercased() {
    case "normal", "nominal": return "normal"
    case "warning", "warn": return "pressure"
    case "critical", "urgent": return "critical"
    default: return p
    }
}

func qualityHelp(weightsBits: Double, weights: Double, kv: Double?) -> String {
    var t = "Rough estimate from published quantization studies, not a measurement of this model. "
    t += "Weights at \(weightsBits >= 16 ? "16" : String(Int(weightsBits)))-bit keep \(Quality.percent(weights))"
    if let kv = kv { t += "; the KV cache keeps \(Quality.percent(kv))" }
    t += ". 4-bit models usually match BF16 on reasoning and coding, but can lose more on OCR-style or exact transcription work."
    return t
}
