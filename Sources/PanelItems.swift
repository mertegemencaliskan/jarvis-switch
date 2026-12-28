import SwiftUI

// Draws PanelModel.swift in the menu bar. The phone draws the same list in mobile/web/app.js.

extension PanelTint {
    var color: Color {
        switch self {
        case .text: return .primary
        case .muted: return .secondary
        case .subtle: return Color.secondary.opacity(0.7)
        case .blue: return .blue
        case .green: return .green
        case .orange: return .orange
        case .red: return .red
        case .teal: return .teal
        case .indigo: return .indigo
        case .purple: return .purple
        case .yellow: return .yellow
        case .other: return Color.secondary.opacity(0.55)
        case .free: return Color.primary.opacity(0.12)
        }
    }
}

struct PanelItemList: View {
    let items: [PanelItem]
    var body: some View { ForEach(Array(items.enumerated()), id: \.offset) { _, item in PanelItemView(item: item) } }
}

struct PanelItemView: View {
    @EnvironmentObject var store: Store
    let item: PanelItem

    var body: some View {
        if let help = item.help { drawn.help(help) } else { drawn }
    }

    @ViewBuilder private var drawn: some View {
        switch item.kind {
        case .row:
            if item.working == true { HStack(spacing: 8) { ProgressView().controlSize(.small); Text(item.title ?? "").font(.system(size: 13)) } }
            else { InfoRow(icon: symbol(item.icon ?? "circle", or: "circle"), title: item.title ?? "", tint: item.tint?.color ?? .secondary, trailing: item.trailing, trailingColor: item.trailingTint?.color) }
        case .note:
            Text(item.title ?? "").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case .line:
            HStack(spacing: 6) {
                if let icon = item.icon {
                    Image(systemName: symbol(icon, or: "circle")).font(.system(size: 12, weight: .semibold)).foregroundStyle(item.tint?.color ?? .secondary)
                }
                Text(item.title ?? "").font(.system(size: item.tint == .text ? 13 : 12))
                    .foregroundStyle(item.tint == .text ? .primary : .secondary).lineLimit(1).minimumScaleFactor(0.85)
                if let p = item.pill { Pill(text: p.label, color: p.tint.color, small: true) }
                ForEach(item.badges ?? [], id: \.self) { Badge(text: $0) }
                Spacer(minLength: 4)
                Text(item.trailing ?? "").font(.system(size: 12, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.82)
            }
        case .figure:
            HStack(alignment: .firstTextBaseline) {
                if let t = item.title { Text(t).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit() }
                Text(item.sub ?? "").font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Text(item.trailing ?? "").font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
            }
        case .heading:
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title ?? "").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    if let s = item.sub { Text(s).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                }
                Spacer(minLength: 4)
                ForEach(item.badges ?? [], id: \.self) { Badge(text: $0) }
            }
        case .bar:
            if let parts = item.parts {
                StackedBar(parts: parts.map { ($0.value ?? 0, $0.tint.color) })
            } else {
                PowerBandBar(fraction: item.value ?? 0, band: item.band, color: item.tint?.color ?? .blue)
            }
        case .legend:
            HStack(spacing: 12) { ForEach(Array((item.parts ?? []).enumerated()), id: \.offset) { _, p in LegendDot(color: p.tint.color, text: p.label) } }
                .font(.system(size: 10.5)).foregroundStyle(.secondary)
        case .foot:
            let parts = item.parts ?? []
            HStack(spacing: 6) {
                ForEach(Array(parts.enumerated()), id: \.offset) { i, p in
                    if i > 0 && i == parts.count - 1 { Spacer(minLength: 4) }
                    HStack(spacing: 4) {
                        if let icon = p.icon { Image(systemName: icon).foregroundStyle(p.tint.color) }
                        Text(p.label).foregroundStyle(p.icon == nil ? p.tint.color : Color.secondary).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .layoutPriority(i == 0 ? 0 : 1)
                }
            }
            .font(.system(size: 11)).monospacedDigit()
        case .scale:
            HStack(spacing: 8) {
                ForEach(Array((item.parts ?? []).enumerated()), id: \.offset) { i, p in
                    if i > 0 { Spacer() }
                    Text(p.label).foregroundStyle(p.tint.color)
                }
            }
            .font(.system(size: 9.5, weight: .medium)).monospacedDigit()
        case .tiles:
            HStack(spacing: 7) {
                ForEach(Array((item.tiles ?? []).enumerated()), id: \.offset) { _, t in
                    Tile(icon: symbol(t.icon, or: "circle"), label: t.label, value: t.value, note: t.note, noteColor: t.tint?.color)
                }
            }
        case .pair:
            DetailRow(label: item.title ?? "", value: item.trailing ?? "")
        case .task:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title ?? "").font(.system(size: 13)).lineLimit(1)
                    Text(item.sub ?? "").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(item.trailing ?? "").font(.system(size: 12)).monospacedDigit().foregroundStyle(item.trailingTint?.color ?? .secondary)
            }
        case .toggle:
            if let row = item.control {
                Toggle(isOn: Binding(get: { row.on }, set: { _ in store.toggle(row) })) {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(row.title)
                            if let note = row.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 8)
                        if item.working == true { ProgressView().controlSize(.small) }
                    }
                }.toggleStyle(.switch).disabled(item.working == true)
            }
        case .actions:
            HStack(spacing: 8) { ForEach(Array((item.parts ?? []).enumerated()), id: \.offset) { _, p in Button { p.action == "screen" ? store.openScreen() : store.pause(p.action ?? "") } label: { Label(p.label, systemImage: p.icon ?? "circle") }.buttonStyle(PanelButtonStyle(prominent: p.tint == .blue)).help(p.help ?? "") } }
        case .fold:
            PanelFold(item: item)
        case .group:
            VStack(alignment: .leading, spacing: 6) { ForEach(Array((item.items ?? []).enumerated()), id: \.offset) { _, i in PanelItemView(item: i) } }
        case .rule:
            Divider()
        }
    }
}

/// Closed by default; remembers being opened. "Details" keeps its old setting.
private struct PanelFold: View {
    let item: PanelItem
    @AppStorage private var open: Bool

    init(item: PanelItem) {
        self.item = item
        _open = AppStorage(wrappedValue: false, item.title == "Details" ? "showModelDetails" : "showScheduleChecks")
    }

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 6) { PanelItemList(items: item.items ?? []) }.padding(.top, 6)
        } label: {
            HStack(spacing: 6) {
                Text(item.title ?? "").foregroundStyle(.secondary)
                if let t = item.trailing { Text(t).foregroundStyle(.orange) }
            }
            .font(.system(size: 12, weight: .medium))
        }
    }
}
