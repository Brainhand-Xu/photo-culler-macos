import Charts
import SwiftUI

struct LogView: View {
    @Environment(AppStore.self) private var store
    @State private var searchText = ""
    @State private var filterTab = "all"   // all | filed | trash | disk | undoable
    @State private var selectedDay: String? = nil
    @State private var selectedEventId: String? = nil

    private var filteredEvents: [LogEvent] {
        store.logEvents.filter { ev in
            if let selectedDay, ev.dayKey != selectedDay { return false }
            switch filterTab {
            case "filed": if !["assign", "unassign", "keep", "unkeep"].contains(ev.op) { return false }
            case "trash": if !["trash", "untrash", "trash_clear"].contains(ev.op) { return false }
            case "disk": if !["save", "purge"].contains(ev.op) { return false }
            case "undoable": if ev.can_undo != true { return false }
            default: break
            }
            if !searchText.isEmpty {
                let q = searchText.lowercased()
                let hay = "\(ev.stem ?? "") \(ev.preset ?? "") \(ev.titleText)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    private var selectedEvent: LogEvent? {
        if let id = selectedEventId, let found = filteredEvents.first(where: { $0.stableId == id }) {
            return found
        }
        return filteredEvents.first
    }

    private var logFilterSegmentItems: [StudioSegmentItem] {
        [
            StudioSegmentItem(id: "all", title: tr("全部", "All")),
            StudioSegmentItem(id: "filed", title: tr("归类", "Assign")),
            StudioSegmentItem(id: "trash", title: tr("待删", "Queue")),
            StudioSegmentItem(id: "disk", title: tr("保存与删除", "Saves & deletions")),
            StudioSegmentItem(id: "undoable", title: tr("可撤销", "Undoable")),
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 54)

            // Header + Search + Activity Chart
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("操作日志", "Activity")).font(.system(size: 20, weight: .bold))
                        Text(tr("共 \(store.logTotal) 条记录 · 跨会话保留，符合条件的归类、待删与保存均可精确撤销", "\(store.logTotal, noun: "entry") · Saved across sessions. Undo eligible assignments, queue changes and moves."))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    StudioCapsuleTextField(placeholder: tr("搜索文件名或去向…", "Search file or destination…"), text: $searchText, icon: "magnifyingglass")
                        .frame(width: 224)
                }

                // Filter Tabs (Authentic Liquid Glass Segmented Picker) + Day Pill
                HStack(spacing: 10) {
                    StudioSegmentedPicker(
                        title: tr("日志筛选", "Activity filter"),
                        items: logFilterSegmentItems,
                        selection: filterTab
                    ) { next in
                        filterTab = next
                    }

                    if let selectedDay {
                        Button {
                            self.selectedDay = nil
                        } label: {
                            HStack(spacing: 5) {
                                Text(selectedDay).font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(StudioGlassButtonStyle(tint: StudioColors.filed.opacity(0.24), height: 32, horizontalPadding: 12))
                    }
                    Spacer()
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)

            Divider()

            // Split Timeline + Inspector Detail
            HSplitView {
                // Left Timeline List
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        let grouped = Dictionary(grouping: filteredEvents) { $0.dayKey }
                        let days = grouped.keys.sorted(by: >)
                        if days.isEmpty {
                            Text(tr("没有匹配的操作记录", "No matching actions"))
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 60)
                        } else {
                            ForEach(days, id: \.self) { day in
                                let rows = grouped[day] ?? []
                                Button {
                                    selectedDay = (selectedDay == day) ? nil : day
                                } label: {
                                    HStack {
                                        Text(StudioFormat.displayDay(day)).font(.system(size: 12, weight: .bold).monospacedDigit())
                                        Text(tr("\(rows.count) 条", "\(rows.count, noun: "entry")")).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                                        Spacer()
                                    }
                                    .padding(.top, 8)
                                    .padding(.bottom, 2)
                                }
                                .buttonStyle(.plain)

                                ForEach(rows, id: \.stableId) { ev in
                                    logRow(ev)
                                }
                            }
                        }
                    }
                    .padding(14)
                }
                .frame(minWidth: 380)

                // Right Detail Inspector
                ScrollView {
                    if let ev = selectedEvent {
                        logDetailPane(ev)
                    } else {
                        Text(tr("在左侧选择一条操作记录查看详情", "Select an action for details"))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 100)
                    }
                }
                .frame(minWidth: 320, idealWidth: 380)
            }
        }
    }

    private func logRow(_ ev: LogEvent) -> some View {
        let selected = selectedEvent?.stableId == ev.stableId
        let tint: Color = ev.tone == "filed" ? StudioColors.filed : (ev.tone == "danger" ? StudioColors.danger : .secondary)

        return Button {
            selectedEventId = ev.stableId
        } label: {
            HStack(spacing: 11) {
                if ev.previewable == true, let eid = ev.id {
                    StudioAsyncPhoto(itemId: "", rev: "", size: "thumb", contentMode: .fill, logEventId: eid)
                        .frame(width: 36, height: 36)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(StudioColors.subtleStroke, lineWidth: 0.6))
                } else {
                    Circle().fill(tint.opacity(0.18))
                        .frame(width: 36, height: 36)
                        .overlay {
                            Circle().fill(tint).frame(width: 9, height: 9)
                        }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if let stem = ev.stem, !stem.isEmpty {
                            Text(stem).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                        }
                        Text(ev.titleText)
                            .font(.system(size: 12))
                            .foregroundStyle(ev.undone == true ? .tertiary : .secondary)
                            .strikethrough(ev.undone == true)
                            .lineLimit(1)
                    }
                    HStack(spacing: 8) {
                        Text(ev.shortTime).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.tertiary)
                        if let h = ev.human, !h.isEmpty {
                            Text(h).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.tertiary)
                        }
                        if ev.undone == true {
                            Text(tr("已撤销", "Undone")).font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                        }
                    }
                }

                Spacer()

                if ev.can_undo == true, let eid = ev.id {
                    Button(tr("撤销", "Undo")) {
                        Task { await store.undoLogEvent(id: eid) }
                    }
                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .mini))
                }
            }
        }
        .buttonStyle(SubtleRowButtonStyle(highlighted: selected,
                                          padding: EdgeInsets(top: 7, leading: 9, bottom: 7, trailing: 13)))
    }

    private func logDetailPane(_ ev: LogEvent) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if ev.previewable == true, let eid = ev.id {
                StudioAsyncPhoto(itemId: "", rev: "", size: "peek", contentMode: .fit, logEventId: eid)
                    .frame(maxHeight: 260)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(ev.stem ?? ev.titleText).font(.system(size: 16, weight: .bold))
                Text(ev.titleText).font(.system(size: 13)).foregroundStyle(.secondary)
                Text(StudioFormat.fullDateTime.string(from: Date(timeIntervalSince1970: ev.t)))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 10) {
                if let itemId = ev.item_id, store.itemsById[itemId] != nil {
                    Button(tr("回到筛查看这张", "View in Cull")) {
                        store.focusItem(id: itemId)
                    }
                    .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.filed), size: .regular, useGlassProminent: true))
                }

                if ev.can_undo == true, let eid = ev.id {
                    Button(tr("撤销这条操作", "Undo action")) {
                        Task { await store.undoLogEvent(id: eid) }
                    }
                    .buttonStyle(StudioPillButtonStyle(role: .glass, size: .regular))
                } else if ev.op == "purge" {
                    Text(ev.source == "trash" ? tr("可在访达废纸篓中恢复", "Recover from Trash in Finder") : (ev.source == "photos" ? tr("可在照片的最近删除中恢复", "Recover from Recently Deleted in Photos") : tr("彻底删除不可撤销", "Permanent deletion cannot be undone"))).font(.system(size: 11.5)).foregroundStyle(StudioColors.danger)
                } else if ev.undone == true {
                    Text(tr("该记录已被撤销", "Already undone")).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }

            if let members = ev.members, !members.isEmpty {
                Divider()
                Text(tr("涉及照片（\(ev.member_total ?? members.count) 张）", "Affected photos (\(ev.member_total ?? members.count))"))
                    .font(.system(size: 12.5, weight: .semibold))
                let cols = [GridItem(.adaptive(minimum: 84), spacing: 8)]
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(members.prefix(36), id: \.stableId) { m in
                        VStack(spacing: 3) {
                            if let eid = ev.id, !m.id.isEmpty {
                                StudioAsyncPhoto(itemId: "", rev: "", size: "thumb", contentMode: .fill, logEventId: eid, logMemberId: m.id)
                                    .frame(height: 60)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            Text(m.stem).font(.system(size: 10)).lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(18)
    }
}
