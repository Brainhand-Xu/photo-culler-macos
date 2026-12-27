import Charts
import SwiftUI

struct StudioProgressView: View {
    @Environment(AppStore.self) private var store
    @State private var confirmResetAll = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                Color.clear.frame(height: 54)

                // Top KPI Row: Ring Gauge + Storage Breakdown (Equal Height)
                HStack(alignment: .top, spacing: 14) {
                    completionRingCard
                    storageBreakdownCard
                }
                .fixedSize(horizontal: false, vertical: true)

                // Shooting Days Breakdown + Quick Jump
                shootingDaysCard

                // Progress Trend & Cross-Card 45-Day History (SwiftUI Charts)
                if let hist = store.historyData {
                    historyLedgerSection(hist)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 36)
            .frame(maxWidth: 1120)
            .frame(maxWidth: .infinity)
        }
        .alert(tr("清空全部历史统计？", "Reset all statistics?"), isPresented: $confirmResetAll) {
            Button(tr("取消", "Cancel"), role: .cancel) {}
            Button(tr("清空统计", "Reset stats"), role: .destructive) {
                Task { await store.resetHistory(all: true) }
            }
        } message: {
            Text(tr("只会清空累计处理数字，不会改动任何照片或项目进度。", "Clears totals only. Photos and project progress stay unchanged."))
        }
    }

    private var completionRingCard: some View {
        let live = store.liveItems
        let card = store.archiveStats.card
        let liveKept = live.filter(\.kept).count
        let gone = (card?.filed ?? 0) + (card?.purged ?? 0) + (card?.kept ?? 0) - liveKept
        let decidedHere = live.filter(\.isDecided).count
        let trashedHere = live.filter { !$0.trash.isEmpty && ($0.assign?.moves ?? []).isEmpty }.count
        let filedTotal = max(0, gone + decidedHere - trashedHere)
        let trashedTotal = max(0, (card?.purged ?? 0) + trashedHere)
        let total = max(1, gone + live.count)
        let doneTotal = min(total, gone + decidedHere)
        let pct = Int(round(Double(doneTotal) * 100 / Double(total)))

        return HStack(spacing: 20) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.09), lineWidth: 12)
                Circle()
                    .trim(from: 0, to: CGFloat(doneTotal) / CGFloat(total))
                    .stroke(StudioColors.filed, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 2) {
                    Text("\(pct)%").font(.system(size: 26, weight: .bold).monospacedDigit())
                    Text(tr("已决定", "Reviewed")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 112, height: 112)

            VStack(alignment: .leading, spacing: 8) {
                Text(tr("当前来源总进度", "Current source")).font(.system(size: 15, weight: .bold))
                Text(tr("已决定 \(doneTotal) / 共 \(total) 组 · 仍剩 \(max(0, total - doneTotal)) 组", "\(doneTotal) of \(total, noun: "group") reviewed · \(max(0, total - doneTotal)) left"))
                    .font(.system(size: 12.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    metricPill(tr("归类/保留", "Filed / kept"), "\(filedTotal)", StudioColors.filed)
                    metricPill(tr("待删/已删", "Queued / deleted"), "\(trashedTotal)", StudioColors.danger)
                    metricPill(tr("累计腾出", "Freed"), StudioFormat.bytes(store.archiveStats.freed ?? 0), .primary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(StudioColors.surface))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(StudioColors.subtleStroke, lineWidth: 1))
    }

    private var storageBreakdownCard: some View {
        let freed = store.archiveStats.freed ?? 0
        let pendingSave = store.pending.bytes
        let pendingTrash = store.trashSummary.bytes
        let onCard = store.liveItems.reduce(Int64(0)) { $0 + $1.size }
        let remain = max(0, onCard - pendingSave - pendingTrash)
        let grandTotal = max(1, freed + onCard)

        return VStack(alignment: .leading, spacing: 12) {
            Text(tr("素材空间去向", "Storage breakdown")).font(.system(size: 15, weight: .bold))
            GeometryReader { g in
                HStack(spacing: 2) {
                    Rectangle().fill(StudioColors.filed)
                        .frame(width: g.size.width * CGFloat(freed + pendingSave) / CGFloat(grandTotal))
                    Rectangle().fill(StudioColors.danger)
                        .frame(width: g.size.width * CGFloat(pendingTrash) / CGFloat(grandTotal))
                    Rectangle().fill(Color.primary.opacity(0.1))
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)

            HStack(spacing: 16) {
                metricPill(tr("已腾出", "Freed"), StudioFormat.bytes(freed), StudioColors.filed)
                metricPill(tr("待保存", "Pending"), StudioFormat.bytes(pendingSave), StudioColors.partial)
                metricPill(tr("待删除", "Queued"), StudioFormat.bytes(pendingTrash), StudioColors.danger)
                metricPill(tr("仍待定", "Undecided"), StudioFormat.bytes(remain), .secondary)
            }

            if let easiest = easiestRemainingDay() {
                HStack {
                    Text(tr("最少剩余：\(easiest.day)（还剩 \(easiest.left) 组）", "Closest to done: \(StudioFormat.displayDay(easiest.day)) (\(easiest.left, noun: "group"))"))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("接着做", "Resume")) {
                        store.setDayRange(easiest.day)
                        store.switchView(.cull)
                    }
                    .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.filed), size: .small, useGlassProminent: false))
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(StudioColors.surface))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(StudioColors.subtleStroke, lineWidth: 1))
    }

    private func easiestRemainingDay() -> (day: String, left: Int)? {
        let grouped = Dictionary(grouping: store.liveItems) { $0.day.isEmpty ? "未知日期" : $0.day }
        let candidates = grouped.compactMap { day, list -> (String, Int)? in
            let left = list.filter { !$0.isDecided }.count
            return left > 0 ? (day, left) : nil
        }
        return candidates.min(by: { $0.1 < $1.1 })
    }

    private var shootingDaysCard: some View {
        let grouped = Dictionary(grouping: store.liveItems) { $0.day.isEmpty ? "未知日期" : $0.day }
        let days = grouped.keys.sorted()

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(tr("按拍摄日推进", "By capture date")).font(.system(size: 15, weight: .bold))
                Text(tr("点击任意一天直接进入该日筛查", "Click a date to review it")).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
            }

            let cols = [GridItem(.adaptive(minimum: 188), spacing: 12)]
            LazyVGrid(columns: cols, spacing: 12) {
                ForEach(days, id: \.self) { day in
                    let list = grouped[day] ?? []
                    let done = list.filter(\.isDecided).count
                    let pct = list.isEmpty ? 0 : Int(round(Double(done) * 100 / Double(list.count)))
                    let ratio = Double(done) / Double(max(1, list.count))
                    Button {
                        store.setDayRange(day)
                        store.switchView(.cull)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(StudioFormat.displayDay(day)).font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                                Spacer()
                                Text("\(pct)%")
                                    .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                                    .foregroundStyle(pct == 100 ? StudioColors.filed : .secondary)
                            }
                            Canvas { context, size in
                                let track = CGRect(origin: .zero, size: size)
                                let radius = size.height / 2
                                context.fill(Path(roundedRect: track, cornerRadius: radius),
                                             with: .color(Color.primary.opacity(0.09)))
                                if ratio > 0 {
                                    let width = min(size.width, max(4, size.width * ratio))
                                    let progress = CGRect(x: 0, y: 0, width: width, height: size.height)
                                    context.fill(Path(roundedRect: progress, cornerRadius: radius),
                                                 with: .color(StudioColors.filed))
                                }
                            }
                            .accessibilityHidden(true)
                            .frame(height: 4.5)
                            Text(tr("已定 \(done) / \(list.count) 组", "\(done) / \(list.count) reviewed"))
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(StudioSurfaceCapsuleButtonStyle(height: 68, horizontalPadding: 0, fullWidth: true, alignment: .leading))
                }
            }
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(StudioColors.surface))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(StudioColors.subtleStroke, lineWidth: 1))
    }

    private func historyLedgerSection(_ hist: HistoryResponse) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("跨卡历史累计", "All sources")).font(.system(size: 16, weight: .bold))
                    Text(tr("共整理过 \(hist.totals.cards) 个来源 · 累计处理 \(hist.totals.total) 组 · 腾出 \(hist.totals.human ?? StudioFormat.bytes(hist.totals.freed))", "\(hist.totals.cards, noun: "source") · \(hist.totals.total, noun: "group") processed · \(hist.totals.human ?? StudioFormat.bytes(hist.totals.freed)) freed"))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(tr("清空全部历史", "Reset history")) { confirmResetAll = true }
                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
            }

            // Native SwiftUI Charts: 45-Day Stacked Daily Activity (Real Date X-Axis)
            let datedRows: [(date: Date, row: HistoryDailyRow)] = hist.series.compactMap { row in
                guard let d = StudioFormat.dayKey.date(from: row.day) else { return nil }
                return (d, row)
            }
            if !datedRows.isEmpty {
                Chart {
                    ForEach(datedRows, id: \.row.id) { item in
                        BarMark(
                            x: .value(tr("日期", "Date"), item.date, unit: .day),
                            y: .value(tr("归类", "Assign"), item.row.filed + (item.row.kept ?? 0))
                        )
                        .foregroundStyle(StudioColors.filed)
                        .cornerRadius(2.5)

                        BarMark(
                            x: .value(tr("日期", "Date"), item.date, unit: .day),
                            y: .value(tr("删除", "Deleted"), item.row.purged)
                        )
                        .foregroundStyle(StudioColors.danger)
                        .cornerRadius(2.5)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                            .foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel(format: .dateTime.month(.defaultDigits).day(.defaultDigits))
                            .font(.system(size: 10.5).monospacedDigit())
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel()
                            .font(.system(size: 10.5).monospacedDigit())
                    }
                }
                .frame(height: 150)
            }

            // Used Cards List
            VStack(spacing: 6) {
                ForEach(hist.cards.prefix(10)) { card in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(card.label).font(.system(size: 13, weight: .semibold))
                                if card.current == true {
                                    StudioBadge(text: tr("当前", "Current"), tint: StudioColors.filed)
                                }
                            }
                            Text(tr("归类 \(card.filed) · 删除 \(card.purged) · 保留 \(card.kept ?? 0) · 腾出 \(card.human ?? StudioFormat.bytes(card.freed))", "\(card.filed) filed · \(card.purged) deleted · \(card.kept ?? 0) kept · \(card.human ?? StudioFormat.bytes(card.freed)) freed"))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(tr("清零", "Reset")) {
                            Task { await store.resetHistory(cardKey: card.key) }
                        }
                        .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
                    }
                    .padding(.leading, 18)
                    .padding(.trailing, 12)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.primary.opacity(0.04)))
                    .overlay(Capsule().strokeBorder(StudioColors.subtleStroke, lineWidth: 0.6))
                }
            }
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(StudioColors.surface))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(StudioColors.subtleStroke, lineWidth: 1))
    }

    private func metricPill(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 14, weight: .bold).monospacedDigit()).foregroundStyle(color)
            Text(label).font(.system(size: 10.5)).foregroundStyle(.secondary)
        }
    }
}
