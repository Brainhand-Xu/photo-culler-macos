import SwiftUI

struct TrashView: View {
    @Environment(AppStore.self) private var store
    @State private var confirmDialogOpen = false
    @State private var reviewed = ""
    @State private var permanent = false
    @State private var confirmText = ""

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                Color.clear.frame(height: 54)

                // Header Summary Card
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(tr("待删清单", "Deletion queue")).font(.system(size: 22, weight: .bold))
                            StudioBadge(text: tr("覆盖整个来源，不受日期筛选影响", "Entire source, regardless of date filter"), tint: StudioColors.danger)
                        }
                        Text(store.isPhotosMode
                             ? tr("原片将移入「最近删除」。开启 iCloud 照片时，删除会同步到其他设备。", "Originals will move to Recently Deleted. iCloud Photos syncs deletions across devices.")
                             : tr("文件仍在原位。默认移入废纸篓，清空废纸篓后才会释放空间。", "Files stay in place until confirmed. Empty Trash to reclaim space."))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(StudioFormat.bytes(store.trashSummary.bytes))
                            .font(.system(size: 22, weight: .bold).monospacedDigit())
                            .foregroundStyle(StudioColors.danger)
                        Text(tr("\(store.trashSummary.groups) 组 · \(store.trashSummary.files) 个文件", "\(store.trashSummary.groups, noun: "group") · \(store.trashSummary.files, noun: "file")"))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 10) {
                        Button(tr("全部恢复", "Restore all")) {
                            Task { await store.clearAllTrash() }
                        }
                        .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))
                        .disabled(store.trashRows.isEmpty || store.trashRevision.isEmpty || store.isBusy)

                        Button {
                            if store.isPhotosMode {
                                Task { _ = await store.purgePhotosDirectly() }
                            } else {
                                reviewed = store.trashRevision
                                permanent = false
                                confirmText = ""
                                confirmDialogOpen = true
                            }
                        } label: {
                            Label(store.isPhotosMode ? tr("移入最近删除", "Move to Recently Deleted") : tr("处理待删文件", "Review deletion"), systemImage: "trash.fill")
                        }
                        .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.danger), size: .regular, useGlassProminent: false))
                        .disabled(store.trashRows.isEmpty || store.trashRevision.isEmpty || store.isBusy)
                    }
                }
                .padding(18)
                .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(StudioColors.surface))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(StudioColors.subtleStroke, lineWidth: 1))

                // Trash Rows Grouped by Day
                if store.trashRows.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "trash.slash")
                            .font(.system(size: 36))
                            .foregroundStyle(.secondary)
                        Text(tr("待删清单是空的", "Queue empty")).font(.system(size: 15, weight: .semibold))
                        Text(tr("在筛查或概览按 D 可将不需要的照片先排进这里复核。", "Press D in Cull or Grid to queue photos for review."))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 90)
                } else {
                    let grouped = Dictionary(grouping: store.trashRows) { $0.day.isEmpty ? "未知日期" : $0.day }
                    ForEach(grouped.keys.sorted(), id: \.self) { day in
                        let rows = grouped[day] ?? []
                        LazyVStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(StudioFormat.displayDay(day)).font(.system(size: 14, weight: .bold).monospacedDigit())
                                Text(tr("\(rows.count) 组", "\(rows.count, noun: "group")")).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                            }
                            .padding(.bottom, 2)
                            ForEach(rows) { row in
                                trashRowCard(row)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: 1060)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $confirmDialogOpen) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(StudioColors.danger)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(permanent ? tr("确认永久删除这些文件？", "Permanently delete these files?") : tr("移入废纸篓？", "Move to Trash?"))
                            .font(.system(size: 16, weight: .bold))
                        Text(tr("共 \(store.trashSummary.groups) 组 / \(store.trashSummary.files) 个文件（\(StudioFormat.bytes(store.trashSummary.bytes))）", "\(store.trashSummary.groups, noun: "group") / \(store.trashSummary.files, noun: "file") (\(StudioFormat.bytes(store.trashSummary.bytes)))"))
                            .font(.system(size: 12.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(tr("高级选项 · 永久删除，不经过废纸篓", "Advanced · Delete permanently, bypassing Trash"), isOn: $permanent)
                    .toggleStyle(.switch).tint(StudioColors.danger)
                    .onChange(of: permanent) { _, _ in confirmText = "" }
                if permanent {
                    Text(tr("永久删除无法撤回。确认前请核对来源和备份。", "Permanent deletion cannot be undone. Check your source and backup."))
                        .font(.callout).foregroundStyle(StudioColors.danger)
                    StudioCapsuleTextField(placeholder: tr("请输入「删除」二字确认", "Type DELETE to confirm"), text: $confirmText)
                } else {
                    Text(tr("可在访达中恢复。如果此磁盘不支持废纸篓，文件会保留在原位。", "Restore from Trash in Finder. Files stay in place if Trash is unavailable."))
                        .font(.callout).foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Spacer()
                    Button(tr("取消", "Cancel")) { confirmDialogOpen = false }
                        .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))
                        .keyboardShortcut(.cancelAction)
                    Button(permanent ? tr("确认永久删除", "Delete permanently") : tr("移入废纸篓", "Move to Trash")) {
                        Task {
                            if await store.confirmFolderCleanup(confirmWord: confirmText, permanent: permanent, revision: reviewed) {
                                confirmDialogOpen = false
                            }
                        }
                    }
                    .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.danger), size: .regular))
                    .disabled((permanent && confirmText.trimmingCharacters(in: .whitespacesAndNewlines) != tr("删除", "DELETE")) || store.isBusy)
                }
            }
            .padding(22)
            .frame(width: 420)
            .disabled(store.isBusy)
            .interactiveDismissDisabled(store.isBusy)
        }
    }

    private func trashRowCard(_ row: TrashRow) -> some View {
        HStack(spacing: 12) {
            if let item = store.itemsById[row.id] {
                StudioAsyncPhoto(itemId: item.id, rev: item.prev, size: "thumb", contentMode: .fill)
                    .frame(width: 60, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .onTapGesture { store.focusItem(id: item.id) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.stem).font(.system(size: 13, weight: .semibold))
                Text(row.files.joined(separator: " · "))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            HStack(spacing: 5) {
                ForEach(row.kinds.filter { $0 != "sidecar" }, id: \.self) { k in
                    StudioBadge(text: k.uppercased(), tint: StudioColors.danger)
                }
            }
            Text(row.human)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .frame(width: 72, alignment: .trailing)
            Button(tr("移出", "Remove")) {
                store.unmarkTrash(ids: [row.id])
            }
            .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(StudioColors.surface))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(StudioColors.subtleStroke, lineWidth: 0.8))
    }
}
