import SwiftUI

struct InspectView: View {
    @Environment(AppStore.self) private var store

    private var checkedCount: Int { store.inspectList?.checked ?? 0 }
    private var totalLiveCount: Int { store.inspectList?.total_live ?? store.liveItems.count }
    private var uninspectedCount: Int {
        store.inspectList?.uninspected ?? max(0, totalLiveCount - checkedCount)
    }
    private var engineLabel: String? {
        switch store.inspectList?.engine ?? store.inspectStatus.engine {
        case "vision": return tr("Vision 视觉引擎", "Vision")
        case "imageio": return tr("ImageIO 原生引擎", "ImageIO")
        case "pillow": return tr("兼容分析引擎", "Compatibility mode")
        default: return nil
        }
    }

    private func displayName(for id: String, fallback: String) -> String {
        if store.isPhotosMode, let item = store.itemsById[id] {
            return item.friendlyPhotoTitle
        }
        return fallback
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                Color.clear.frame(height: 54)

                // Top Control Header
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(tr("废片预检与重复优选", "Quality & duplicates")).font(.system(size: 22, weight: .bold))
                                if let engineLabel {
                                    StudioBadge(text: engineLabel, tint: StudioColors.filed)
                                }
                            }
                            Text(tr("自动识别失焦、主体跑焦、手抖与误拍废片，并找出跨时间重复照片及同场景连拍。仅作提示，删除权完全在你。", "Find soft focus, camera shake, accidental shots, duplicates and bursts. Review suggestions before deleting."))
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)

                        if store.inspectStatus.running {
                            HStack(spacing: 10) {
                                ProgressView(value: Double(store.inspectStatus.done), total: Double(max(1, store.inspectStatus.total)))
                                    .frame(width: 140)
                                Text("\(store.inspectStatus.done)/\(store.inspectStatus.total)")
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Button(tr("取消", "Cancel")) { store.cancelInspect() }
                                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))
                            }
                        } else {
                            HStack(spacing: 8) {
                                if let list = store.inspectList, !list.items.isEmpty {
                                    Button(tr("全部忽略", "Dismiss all")) {
                                        store.dismissChecks(ids: list.items.map(\.id))
                                    }
                                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))

                                    Button(tr("废片排入待删", "Queue flagged")) {
                                        store.reviewInspection(ids: list.items.map(\.id))
                                    }
                                    .buttonStyle(StudioPillButtonStyle(role: .tinted(StudioColors.danger), size: .regular))
                                }

                                if uninspectedCount > 0 && checkedCount > 0 {
                                    Button {
                                        store.startInspect(onlyNew: true)
                                    } label: {
                                        Label(tr("检测新增 \(uninspectedCount)", "Scan new (\(uninspectedCount))"), systemImage: "plus.magnifyingglass")
                                    }
                                    .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.filed), size: .regular, useGlassProminent: false))

                                    Button(tr("全部重检", "Rescan all")) {
                                        store.startInspect(onlyNew: false)
                                    }
                                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))
                                } else {
                                    Button {
                                        store.startInspect(onlyNew: false)
                                    } label: {
                                        Label(checkedCount > 0 ? tr("重新检测", "Rescan") : tr("开始检测", "Scan"), systemImage: "sparkles")
                                    }
                                    .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.filed), size: .regular, useGlassProminent: false))
                                }
                            }
                        }
                    }

                    // Scope & Local Photos Batch Context Bar
                    HStack(spacing: 10) {
                        if store.isPhotosMode {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(StudioColors.amber)
                            let albumTotal = store.photoBatch.total ?? 0
                            let totalPart = albumTotal > 0 ? tr(" / 相册共 \(albumTotal) 张", " / \(albumTotal) total") : ""
                            Text(tr("本地相册「\(store.sourceDisplayName)」· 已载入 \(totalLiveCount) 张\(totalPart) · 已预检 \(checkedCount) 张", "“\(store.sourceDisplayName)” · \(totalLiveCount) loaded\(totalPart) · \(checkedCount) scanned"))
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(StudioColors.filed)
                            Text(tr("当前来源共 \(totalLiveCount) 组 · 已预检 \(checkedCount) 组", "\(totalLiveCount, noun: "group") · \(checkedCount) scanned"))
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        if uninspectedCount > 0 && checkedCount > 0 {
                            StudioBadge(text: tr("\(uninspectedCount) 张待检", "\(uninspectedCount) to scan"), tint: StudioColors.amber)
                        }
                        if let failed = store.inspectList?.failed, failed > 0 {
                            StudioBadge(text: tr("\(failed) 张未能解码", "\(failed) unreadable"), tint: StudioColors.danger)
                        }

                        Spacer()

                        if store.isPhotosMode && (store.photoBatch.has_more == true || store.photosBackgroundLoading) {
                            Button {
                                Task { await store.loadMorePhotoBatch() }
                            } label: {
                                HStack(spacing: 5) {
                                    if store.photosBackgroundLoading {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "plus.circle")
                                            .font(.system(size: 11.5, weight: .semibold))
                                    }
                                    Text(store.photosBackgroundLoading ? tr("正在载入…", "Loading…") : tr("再载入 50 张", "Load 50 more"))
                                }
                            }
                            .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
                            .disabled(store.photosBackgroundLoading)
                        }
                    }
                    .padding(.top, 2)
                }
                .padding(18)
                .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(StudioColors.surface))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(StudioColors.subtleStroke, lineWidth: 1))

                if let list = store.inspectList {
                    let sureItems = list.items.filter(\.sure)
                    let softItems = list.items.filter { !$0.sure }
                    let dupGroups = list.groups.filter(\.isDuplicate)
                    let burstGroups = list.groups.filter { !$0.isDuplicate }

                    if sureItems.isEmpty && softItems.isEmpty && list.groups.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: checkedCount > 0 ? "checkmark.seal" : "sparkles.rectangle.stack")
                                .font(.system(size: 36))
                                .foregroundStyle(StudioColors.filed)
                            Text(checkedCount > 0
                                 ? tr("已检测 \(checkedCount) 张，没有发现明显拍废或重复的照片", "Scanned \(checkedCount, noun: "photo"). No obvious issues or duplicates.")
                                 : tr("点击右上角「开始检测」扫描当前\(store.isPhotosMode ? tr("本地相册批次", "album batch") : tr("照片", "photos"))", "Click Scan above to check the current \(store.isPhotosMode ? tr("本地相册批次", "album batch") : tr("照片", "photos"))"))
                                .font(.system(size: 15, weight: .semibold))
                            if store.isPhotosMode && checkedCount == 0 {
                                Text(tr("原生支持 HEIC、ProRAW 与实况照片，并按真实拍摄时间与视觉特征识别重复和拍糊。", "Supports HEIC, ProRAW and Live Photos. Compares capture times and visual details."))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 80)
                    } else {
                        if !sureItems.isEmpty {
                            inspectSection(title: tr("几乎可以确定", "Likely rejects"), subtitle: tr("全黑 / 全白 / 无内容", "Black, white or blank frames"), tint: StudioColors.danger, rows: sureItems)
                        }
                        if !softItems.isEmpty {
                            inspectSection(title: tr("可能拍糊或手抖", "Possible blur"), subtitle: tr("失焦 / 主体跑焦 / 手抖 / 连拍偏软（点卡片去 1:1 复核）", "Soft focus, shake or soft burst shots. Click to check at 1:1."), tint: StudioColors.amber, rows: softItems)
                        }
                        if !dupGroups.isEmpty {
                            similarGroupsHeader(
                                title: tr("重复照片", "Duplicates"),
                                icon: "doc.on.doc.fill",
                                tint: StudioColors.rawTint,
                                count: dupGroups.count,
                                subtitle: tr("不限拍摄时间匹配出的高度相同或副本照片，第一张分辨率/清晰度最佳", "Similar images across all dates. Highest resolution or sharpest first.")
                            )
                            ForEach(dupGroups) { group in
                                similarGroupCard(group)
                            }
                        }
                        if !burstGroups.isEmpty {
                            similarGroupsHeader(
                                title: tr("同场景连拍与重复拍摄", "Bursts and similar shots"),
                                icon: "square.stack.3d.up.fill",
                                tint: StudioColors.filed,
                                count: burstGroups.count,
                                subtitle: tr("按清晰度与人像对焦质量排序，第一张最清楚（点任意一张可左右对比整组）", "Ranked by sharpness and face focus. Click a photo to compare the group.")
                            )
                            ForEach(burstGroups) { group in
                                similarGroupCard(group)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: 1120)
            .frame(maxWidth: .infinity)
        }
    }

    private func inspectSection(title: String, subtitle: String, tint: Color, rows: [InspectRow]) -> some View {
        let cols = [GridItem(.adaptive(minimum: 220), spacing: 12)]
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(tint).frame(width: 9, height: 9)
                Text(title).font(.system(size: 15, weight: .bold))
                StudioBadge(text: tr("\(rows.count) 张", "\(rows.count, noun: "photo")"), tint: tint)
                Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
            }

            LazyVGrid(columns: cols, spacing: 12) {
                ForEach(rows) { row in
                    let item = store.itemsById[row.id]
                    let isTrashed = !(item?.trash.isEmpty ?? true)
                    VStack(alignment: .leading, spacing: 8) {
                        ZStack(alignment: .topTrailing) {
                            if let item {
                                StudioAsyncPhoto(itemId: item.id, rev: item.prev, size: "thumb", contentMode: .fill)
                                    .frame(height: 136)
                                    .frame(maxWidth: .infinity)
                                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                            }
                            HStack(spacing: 6) {
                                if isTrashed {
                                    Text(tr("待删", "Queue"))
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Capsule().fill(StudioColors.danger))
                                }
                                Button {
                                    store.dismissChecks(ids: [row.id])
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 22, height: 22)
                                        .background(Circle().fill(.black.opacity(0.55)))
                                }
                                .buttonStyle(.plain)
                                .help(tr("忽略此提示", "Dismiss alert"))
                            }
                            .padding(6)
                        }

                        HStack {
                            Text(displayName(for: row.id, fallback: row.stem))
                                .font(.system(size: 12.5, weight: .semibold))
                                .lineLimit(1)
                            Spacer()
                            StudioBadge(text: PhotoCheck(flag: row.flag).label, tint: tint)
                        }

                        Text(ServiceText.display(row.why))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(StudioColors.surface))
                    .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(StudioColors.subtleStroke, lineWidth: 0.8))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        store.checkIds = Set(rows.map(\.id))
                        store.focusItem(id: row.id)
                    }
                }
            }
        }
    }

    private func similarGroupsHeader(title: String, icon: String, tint: Color, count: Int, subtitle: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(title).font(.system(size: 15, weight: .bold))
            StudioBadge(text: tr("\(count) 组", "\(count, noun: "group")"), tint: tint)
            Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    private func similarGroupCard(_ group: SimilarGroup) -> some View {
        let accent = group.isDuplicate ? StudioColors.rawTint : StudioColors.filed
        let remainingExtras = group.ids.dropFirst().filter { id in
            guard let item = store.itemsById[id] else { return false }
            return !item.isGone && item.trash.isEmpty
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                StudioBadge(text: group.isDuplicate ? tr("重复照片", "Duplicates") : tr("同场景连拍", "Burst"), tint: accent)
                if let sim = group.similarity, sim > 0 {
                    StudioBadge(text: tr("相似 \(sim)%", "\(sim)% match"), tint: .secondary)
                }
                Text(tr("\(group.day.isEmpty ? "" : "\(group.day) · ")\(group.items.count) 张", "\(group.day.isEmpty ? "" : "\(group.day) · ")\(group.items.count, noun: "photo")"))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                Text(tr("其余 \(group.extra) 张占 \(group.extra_human)", "\(group.extra, noun: "other") · \(group.extra_human)"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(remainingExtras.isEmpty ? tr("其余已待删", "Others queued") : tr("复核其余照片", "Review others")) {
                    store.reviewInspection(ids: Array(group.ids.dropFirst()), best: group.ids.first)
                }
                .buttonStyle(StudioPillButtonStyle(
                    role: remainingExtras.isEmpty ? .secondary : .tinted(StudioColors.danger),
                    size: .small
                ))
                .disabled(remainingExtras.isEmpty)

                Button(tr("忽略这组", "Dismiss group")) {
                    store.dismissChecks(ids: group.ids, isGroup: true)
                }
                .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(group.items) { member in
                        let item = store.itemsById[member.id]
                        let isBest = member.id == group.items.first?.id
                        let isTrashed = !(item?.trash.isEmpty ?? member.trash.isEmpty)
                        let flagLabel: String? = {
                            guard let flag = member.flag, !flag.isEmpty else { return nil }
                            return PhotoCheck(flag: flag).label
                        }()

                        VStack(alignment: .leading, spacing: 5) {
                            ZStack(alignment: .topLeading) {
                                if let item {
                                    StudioAsyncPhoto(itemId: item.id, rev: item.prev, size: "thumb", contentMode: .fill)
                                        .frame(width: 146, height: 98)
                                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                        .opacity(isTrashed ? 0.55 : 1)
                                }
                                HStack(spacing: 4) {
                                    if isBest {
                                        Text(tr("建议留下", "Suggested pick"))
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 7).padding(.vertical, 2)
                                            .background(Capsule().fill(StudioColors.filed))
                                    } else if let flagLabel, !isTrashed {
                                        Text(flagLabel)
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Capsule().fill(StudioColors.amber))
                                    }
                                    Spacer(minLength: 0)
                                    if isTrashed {
                                        Text(tr("待删", "Queue"))
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Capsule().fill(StudioColors.danger))
                                    }
                                }
                                .padding(6)
                            }
                            Text(displayName(for: member.id, fallback: member.stem))
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                        }
                        .frame(width: 146)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            store.checkIds = Set(group.ids)
                            store.focusItem(id: member.id)
                        }
                    }
                }
            }
            .frame(height: 122)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(StudioColors.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(StudioColors.subtleStroke, lineWidth: 0.8))
    }
}
