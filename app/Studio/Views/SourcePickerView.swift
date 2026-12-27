import SwiftUI

struct SourcePickerView: View {
    @Environment(AppStore.self) private var store
    @Namespace private var pickerNS
    @State private var gridCardHeights: [String: CGFloat] = [:]

    private static let customFolderCardID = "__custom_folder__"

    private var unifiedGridCardHeight: CGFloat? {
        gridCardHeights.values.max()
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                // Hero Heading
                VStack(spacing: 10) {
                    if let icon = NSApp.applicationIconImage {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 72, height: 72)
                            .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
                    }
                    Text(tr("选择本次要筛查的位置", "Choose a source"))
                        .font(.system(size: 24, weight: .bold))
                    Text(tr("按键只记账，确认才动磁盘。支持 SD 卡、本地文件夹与 Apple 照片图库。", "Review first, confirm before moving files. Choose an SD card, folder or Photos library."))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 92)

                // Cards Grid
                VStack(spacing: 14) {
                    // Apple Photos Primary Entry (Full Liquid Glass Capsule + Concentric Circle Icon)
                    Button {
                        store.openPhotosLibrarySheet()
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.system(size: 21, weight: .semibold))
                                .foregroundStyle(StudioColors.amber)
                                .frame(width: 48, height: 48)
                                .background(Circle().fill(StudioColors.amber.opacity(0.15)))
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(tr("系统照片图库", "Apple Photos"))
                                        .font(.system(size: 15, weight: .semibold))
                                    if let name = store.photoBatch.album_name, !name.isEmpty {
                                        StudioBadge(text: tr("上次：\(name)", "Last: \(name)"), tint: StudioColors.amber)
                                    }
                                }
                                Text(tr("从 macOS「照片」按最新分批读取，支持 Live Photo 与受控删除", "Load recent photos in batches, including Live Photos. Confirm before deleting."))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.tertiary)
                                .padding(.trailing, 4)
                        }
                        .padding(.leading, 14)
                        .padding(.trailing, 20)
                        .padding(.vertical, 14)
                    }
                    .buttonStyle(StudioGlassButtonStyle(height: 76, horizontalPadding: 0, fullWidth: true, alignment: .leading))

                    // Volumes & Quick Folders
                    let columns = [GridItem(.adaptive(minimum: 270), spacing: 14)]
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(store.volumes) { vol in
                            sourceGridCard(id: vol.id) {
                                Task { await store.scan(dir: vol.path) }
                            } content: {
                                HStack(spacing: 12) {
                                    Image(systemName: vol.is_card ? "sdcard.fill" : "folder.fill")
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(vol.is_card ? StudioColors.filed : StudioColors.jpgTint)
                                        .frame(width: 44, height: 44)
                                        .background(Circle().fill((vol.is_card ? StudioColors.filed : StudioColors.jpgTint).opacity(0.14)))
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(vol.name)
                                                .font(.system(size: 13.5, weight: .semibold))
                                                .lineLimit(1)
                                            if vol.is_card {
                                                StudioBadge(text: tr("存储卡", "Memory card"), tint: StudioColors.filed)
                                            }
                                        }
                                        Text(StudioFormat.shortPath(vol.path, keep: 2))
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        if vol.total > 0 {
                                            HStack(spacing: 6) {
                                                ZStack(alignment: .leading) {
                                                    Capsule().fill(Color.primary.opacity(0.10))
                                                    Capsule()
                                                        .fill(vol.freeRatio < 0.12 ? StudioColors.danger : StudioColors.filed)
                                                        .frame(width: max(3, 54 * vol.freeRatio))
                                                }
                                                .frame(width: 54, height: 4.5)
                                                Text(tr("余 \(StudioFormat.bytes(vol.free)) / \(StudioFormat.bytes(vol.total))", "\(StudioFormat.bytes(vol.free)) free / \(StudioFormat.bytes(vol.total))"))
                                                    .font(.system(size: 10.5).monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                    }
                                    Spacer(minLength: 4)
                                }
                            }
                        }

                        // Custom Folder Picker
                        sourceGridCard(id: Self.customFolderCardID) {
                            store.scanPickedFolder()
                        } content: {
                            HStack(spacing: 12) {
                                Image(systemName: "folder.badge.plus")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, height: 44)
                                    .background(Circle().fill(Color.primary.opacity(0.065)))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(tr("选择其它文件夹…", "Choose folder…"))
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .lineLimit(1)
                                    Text(tr("浏览 Mac 或外接硬盘上的任意目录", "Browse this Mac or an external drive"))
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                            }
                        }
                    }
                    .onChange(of: store.volumes.map(\.id)) { _, ids in
                        let valid = Set(ids).union([Self.customFolderCardID])
                        gridCardHeights = gridCardHeights.filter { valid.contains($0.key) }
                    }

                    // Recent Sources
                    let recents = (store.config.recent_sources ?? []).filter { path in
                        !path.contains("/Caches/PhotoCullerPublic/Photos/") &&
                        !store.volumes.contains(where: { $0.path == path })
                    }
                    if !recents.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(tr("最近打开", "Recent sources")).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                                .padding(.leading, 8)
                            HStack(spacing: 8) {
                                ForEach(recents.prefix(4), id: \.self) { path in
                                    Button {
                                        Task { await store.scan(dir: path) }
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: "clock").font(.system(size: 11)).foregroundStyle(.secondary)
                                            Text(URL(fileURLWithPath: path).lastPathComponent)
                                                .font(.system(size: 12, weight: .medium))
                                                .lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(StudioGlassButtonStyle(height: 34, horizontalPadding: 14))
                                    .help(path)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                    }
                }
                .frame(maxWidth: 760)
                .padding(.horizontal, 28)
                .padding(.bottom, 40)
            }
            .frame(maxWidth: .infinity)
        }
        .overlay {
            if store.isScanning {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text(tr("正在扫描照片与元数据…", "Scanning photos and metadata…")).font(.system(size: 13, weight: .medium))
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .glassEffect(.regular, in: Capsule())
            }
        }
    }

    @ViewBuilder
    private func sourceGridCard<Content: View>(
        id: String,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let cardMinHeight = max(72, unifiedGridCardHeight ?? 72)
        Button(action: action) {
            content()
                .padding(.leading, 14)
                .padding(.trailing, 20)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    ceil(proxy.size.height)
                } action: { newHeight in
                    if gridCardHeights[id] != newHeight {
                        gridCardHeights[id] = newHeight
                    }
                }
                .frame(maxWidth: .infinity, minHeight: cardMinHeight, maxHeight: .infinity, alignment: .leading)
        }
        .buttonStyle(StudioGlassButtonStyle(height: cardMinHeight, horizontalPadding: 0, fullWidth: true, alignment: .leading))
    }
}
