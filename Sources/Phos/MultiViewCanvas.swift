import SwiftUI
import AppKit
import UniformTypeIdentifiers

func colorLabelSwiftUI(_ l: ColorLabel) -> Color {
    switch l {
    case .none: return .clear
    case .red: return .red
    case .yellow: return .yellow
    case .green: return .green
    case .blue: return .blue
    case .purple: return .purple
    }
}

/// 网格看片视图（G）：含快速筛选条、缩略图缩放滑杆、多选（Cmd/Shift）、色标与右键菜单。
struct GridCanvasView: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    @EnvironmentObject var s: AppState
    @Environment(\.workspaceAccessibility) private var accessOptions
    @State private var thumbSize: Double = 168
    @State private var anchorID: UUID?
    @State private var renamingVCID: UUID?
    @State private var renameVCText: String = ""
    @State private var showRenameVC = false
    @State private var visibleGridIDs: Set<UUID> = []
    /// 当前悬停的网格项：用于柔和的悬停反馈（Apple：悬停有回应，不是死图）。
    @State private var hoveredGridID: UUID?
    var embeddedInBridge: Bool = false
    var onOpenInEdit: (() -> Void)? = nil

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: CGFloat(thumbSize), maximum: CGFloat(thumbSize + 64)), spacing: 12)]
    }

    var body: some View {
        VStack(spacing: 0) {
            if embeddedInBridge {
                HStack(spacing: 8) {
                    Menu {
                        if s.cullingRunning {
                            Button(L10n.tr("取消智能挑片")) { s.cancelSmartCulling() }
                        } else {
                            Button(L10n.tr("开始智能挑片分析")) { s.runSmartCulling() }.disabled(s.folderLoading || s.items.isEmpty)
                        }
                        let plan = s.availableCullActions()
                        Text(s.cullScopeTitle)
                        Button(plan.pickTitle) { s.applyCullBestPicks() }
                            .disabled(plan.picks.isEmpty)
                        Button(plan.defectTitle) { s.rejectCullDefects() }
                            .disabled(plan.defects.isEmpty)
                        Button(plan.burstTitle) { s.rejectNonBestBurstFrames() }
                            .disabled(plan.nonBest.isEmpty)
                        if plan.protectedBursts { Text(plan.protectedTitle) }
                        Button(L10n.tr("撤销上次一键挑片")) { _ = s.undoLastCullBatch() }
                            .disabled(!s.canUndoLastCullBatch || s.jobRunning)
                        Divider()
                        Toggle(L10n.tr("打开目录自动后台挑片"), isOn: $s.autoCullOnOpen)
                        Toggle(L10n.tr("眼部自动放大镜"), isOn: $s.showEyeLoupe)
                        Divider()
                        ForEach(CullingFilter.allCases, id: \.self) { cf in
                            Button {
                                s.cullingFilter = cf
                            } label: {
                                if s.cullingFilter == cf {
                                    Label(L10n.tr(cf.label), systemImage: "checkmark")
                                } else {
                                    Text(L10n.tr(cf.label))
                                }
                            }
                        }
                    } label: {
                        Label(L10n.tr(s.cullingRunning ? "挑片中…" : (s.cullingFilter == .all ? "智能挑片" : s.cullingFilter.label)),
                              systemImage: "sparkles.rectangle.stack")
                            .font(.system(size: 10.5)).lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)
                    .controlSize(.mini)

                    if s.similarPhotoTargetID != nil {
                        Button(L10n.tr("清除相似排序")) { s.clearSimilarFilter() }
                            .controlSize(.mini).lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "photo.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                    Slider(value: $thumbSize, in: 130...250)
                        .frame(width: 92)
                        .controlSize(.mini)
                }
                        .padding(.horizontal, 12).padding(.vertical, 5)
                .environment(\.workspaceInsideGlassSurface, true)
                .workspaceGlassSurface(cornerRadius: 10)
                .padding(.horizontal, 8).padding(.vertical, 4)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text(L10n.tr("网格看片"))
                            .font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                        Text(L10n.tr("\(s.visiblePhotoIndices.count) 张"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary).lineLimit(1)

                        Divider().frame(height: 14)

                        Menu {
                            Button(L10n.tr("所有星级")) { s.filterRating = 0 }
                            ForEach(1...5, id: \.self) { r in
                                Button(L10n.tr("至少\(r)星")) { s.filterRating = r }
                            }
                        } label: {
                            Text(L10n.tr(s.filterRating == 0 ? "星级" : "≥ \(s.filterRating) ★"))
                                .font(.system(size: 10.5)).lineLimit(1)
                        }
                        .menuStyle(.borderlessButton)
                        .controlSize(.mini)

                        Button {
                            s.filterPicked.toggle()
                        } label: {
                            Label(L10n.tr("已标"), systemImage: s.filterPicked ? "flag.fill" : "flag")
                                .font(.system(size: 10.5)).lineLimit(1)
                        }
                        .buttonStyle(WorkspaceButtonStyle(selected: s.filterPicked))
                        .controlSize(.mini)

                        Button {
                            s.hideRejected.toggle()
                        } label: {
                            Label(L10n.tr("隐淘汰"), systemImage: "eye.slash")
                                .font(.system(size: 10.5)).lineLimit(1)
                        }
                        .buttonStyle(WorkspaceButtonStyle(selected: s.hideRejected))
                        .controlSize(.mini)

                        HStack(spacing: 4) {
                            ForEach([ColorLabel.red, .yellow, .green, .blue, .purple], id: \.self) { lbl in
                                let active = s.filterColorLabel == lbl
                                Button {
                                    s.filterColorLabel = active ? nil : lbl
                                } label: {
                                    Circle()
                                        .fill(colorLabelSwiftUI(lbl))
                                        .frame(width: 9, height: 9)
                                        .overlay(Circle().stroke(active ? Color.primary : Color.primary.opacity(0.25),
                                                                 lineWidth: active ? 1.8 : 0.6))
                                }
                                .buttonStyle(WorkspacePlainButtonStyle())
                                .help(L10n.tr(lbl.label))
                            }
                        }

                        Menu {
                            if s.cullingRunning {
                                Button(L10n.tr("取消智能挑片")) { s.cancelSmartCulling() }
                            } else {
                                Button(L10n.tr("开始智能挑片分析")) { s.runSmartCulling() }.disabled(s.folderLoading || s.items.isEmpty)
                            }
                            let plan = s.availableCullActions()
                            Text(s.cullScopeTitle)
                            Button(plan.pickTitle) { s.applyCullBestPicks() }
                                .disabled(plan.picks.isEmpty)
                            Button(plan.defectTitle) { s.rejectCullDefects() }
                                .disabled(plan.defects.isEmpty)
                            Button(plan.burstTitle) { s.rejectNonBestBurstFrames() }
                                .disabled(plan.nonBest.isEmpty)
                            if plan.protectedBursts { Text(plan.protectedTitle) }
                            Button(L10n.tr("撤销上次一键挑片")) { _ = s.undoLastCullBatch() }
                                .disabled(!s.canUndoLastCullBatch || s.jobRunning)
                            Divider()
                            Toggle(L10n.tr("打开目录自动后台挑片"), isOn: $s.autoCullOnOpen)
                            Toggle(L10n.tr("眼部自动放大镜"), isOn: $s.showEyeLoupe)
                            Divider()
                            ForEach(CullingFilter.allCases, id: \.self) { cf in
                                Button {
                                    s.cullingFilter = cf
                                } label: {
                                    if s.cullingFilter == cf {
                                        Label(L10n.tr(cf.label), systemImage: "checkmark")
                                    } else {
                                        Text(L10n.tr(cf.label))
                                    }
                                }
                            }
                        } label: {
                            Label(L10n.tr(s.cullingRunning ? "挑片中…" : (s.cullingFilter == .all ? "智能挑片" : s.cullingFilter.label)),
                                  systemImage: "sparkles.rectangle.stack")
                                .font(.system(size: 10.5)).lineLimit(1)
                        }
                        .menuStyle(.borderlessButton)
                        .controlSize(.mini)

                        if s.similarPhotoTargetID != nil {
                            Button(L10n.tr("清除相似排序")) { s.clearSimilarFilter() }
                                .controlSize(.mini).lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        Image(systemName: "photo.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                        Slider(value: $thumbSize, in: 130...250)
                            .frame(width: 58)
                            .controlSize(.mini)

                        Button(L10n.tr("双图对比")) {
                            s.compareSubMode = .sideBySide
                            s.canvasDisplayMode = .compare
                        }
                        .controlSize(.mini).lineLimit(1)
                        .disabled(s.items.isEmpty)

                        Button(L10n.tr("多图同屏")) {
                            s.compareSubMode = .survey
                            s.canvasDisplayMode = .compare
                        }
                        .controlSize(.mini).lineLimit(1)
                        .disabled(s.items.isEmpty)

                        Button {
                            s.showSync = true
                        } label: {
                            Label(L10n.tr("同步"), systemImage: "arrow.triangle.2.circlepath")
                                .font(.system(size: 10.5)).lineLimit(1)
                        }
                        .buttonStyle(WorkspaceButtonStyle(selected: !s.visibleSelectedPhotos.isEmpty))
                        .controlSize(.mini)
                        .help(L10n.tr("同步所选照片"))
                        .disabled(s.visibleSelectedPhotos.isEmpty || s.source == nil || s.jobRunning || s.cropSession != nil)

                        Button {
                            s.showBatch = true
                        } label: {
                            Label(L10n.tr(s.visibleSelectedPhotos.isEmpty ? "批量导出" : "导出所选(\(s.visibleSelectedPhotos.count))"), systemImage: "square.and.arrow.up")
                                .font(.system(size: 10.5)).lineLimit(1)
                        }
                        .buttonStyle(WorkspaceButtonStyle(selected: !s.visibleSelectedPhotos.isEmpty))
                        .controlSize(.mini)
                        .help(L10n.tr("批量导出（默认导出所选或当前筛选结果）"))
                        .disabled(s.visiblePhotos.isEmpty || s.jobRunning || s.cropSession != nil)

                        Button(L10n.tr("返回单张")) { s.canvasDisplayMode = .single }
                            .controlSize(.mini).lineLimit(1)
                    }
                    .frame(minWidth: 600)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                }
                .environment(\.workspaceInsideGlassSurface, true)
                .workspaceGlassSurface(cornerRadius: 10)
                .padding(.horizontal, 8).padding(.vertical, 4)
            }

            let gridEntries = BurstStackHelper.entries(
                visibleIndices: s.visiblePhotoIndices,
                items: s.items,
                metrics: s.cullMetrics,
                stackBursts: s.stackBursts,
                expandedGroups: s.expandedBurstGroups
            )
            if gridEntries.isEmpty {
                VStack(spacing: 12) {
                    if s.folderLoading {
                        ProgressView()
                        Text(L10n.tr("正在载入文件夹…"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else if s.items.isEmpty {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary.opacity(0.8))
                        Text(L10n.tr("当前文件夹没有支持的照片"))
                            .font(.system(size: 13, weight: .semibold))
                    } else {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary.opacity(0.8))
                        Text(L10n.tr("当前筛选无匹配照片"))
                            .font(.system(size: 13, weight: .semibold))
                        let trimmedSearch = s.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmedSearch.isEmpty {
                            Text("\(L10n.tr("搜索"))：\(trimmedSearch)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        if s.hasActivePhotoFilter {
                            Button(L10n.tr("清除全部筛选")) {
                                s.clearAllPhotoFilters()
                            }
                            .buttonStyle(WorkspaceButtonStyle(prominent: true))
                            .controlSize(.small)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(StudioStyle.canvas)
            } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(gridEntries) { entry in
                        let idx = entry.itemIndex
                        let item = s.items[idx]
                        let isCurrent = idx == s.currentIndex
                        let isMulti = s.selectedPhotos.contains(item.id)
                        VStack(alignment: .leading, spacing: 6) {
                            ZStack(alignment: .topTrailing) {
                                Color.clear
                                    .frame(maxWidth: .infinity)
                                    .frame(height: CGFloat(thumbSize * 0.74))
                                    .overlay {
                                        if let cg = item.thumb {
                                            Image(decorative: cg, scale: 1)
                                                .resizable()
                                                .scaledToFill()
                                        } else {
                                            Rectangle()
                                                .fill(.quaternary)
                                                .overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
                                        }
                                    }
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .overlay(
                                        // 当前照片：金色描边（这是「选中」的语义，必须明确）。
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .stroke(isCurrent ? WorkspaceTokens.accent : Color.clear, lineWidth: 2.5)
                                    )
                                    .overlay(
                                        // 悬停：轻微提亮，模拟环境光打在图面上。
                                        // 只提亮 8% —— 再多就会把照片本身「洗白」，
                                        // 画面内容比交互反馈重要。
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(Color.white.opacity(hoveredGridID == item.id ? 0.08 : 0))
                                    )
                                    .opacity(item.rejected ? 0.42 : 1.0)
                                    .scaleEffect(hoveredGridID == item.id && !isCurrent ? WorkspaceMotion.Scale.hoverSubtle : 1.0)
                                    // 抬起阴影：悬停时缩略图像被拿起来一点。
                                    // 当前照片也有 —— 选中（描边）和悬停（抬起）是两件事，
                                    // 鼠标停在已选中的图上时两者应当同时成立。
                                    .shadow(
                                        color: .black.opacity(hoveredGridID == item.id ? 0.34 : 0),
                                        radius: hoveredGridID == item.id ? 8 : 0,
                                        y: hoveredGridID == item.id ? 3 : 0
                                    )
                                    .workspaceMotion(
                                        accessOptions.reduceMotion ? nil : WorkspaceMotion.Spring.hoverShadow,
                                        value: hoveredGridID == item.id
                                    )

                                HStack(spacing: 4) {
                                    if item.cameraProtected {
                                        Image(systemName: "lock.fill")
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(WorkspaceTokens.accent)
                                            .padding(3)
                                            .background(.black.opacity(0.60), in: Circle())
                                            .help(L10n.tr("机内保护锁定"))
                                    }
                                    if item.colorLabel != .none {
                                        Circle()
                                            .fill(colorLabelSwiftUI(item.colorLabel))
                                            .frame(width: 9, height: 9)
                                            .overlay(Circle().stroke(.white, lineWidth: 1))
                                    }
                                    if item.picked {
                                        Image(systemName: "flag.fill")
                                            .font(.system(size: 10))
                                            .foregroundStyle(WorkspaceTokens.success)
                                            .padding(3)
                                            .background(.black.opacity(0.55), in: Circle())
                                    } else if item.rejected {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 11))
                                            .foregroundStyle(WorkspaceTokens.error)
                                            .padding(2)
                                            .background(.black.opacity(0.55), in: Circle())
                                    }
                                }
                                .padding(6)

                                VStack {
                                    HStack(spacing: 4) {
                                        Button {
                                            if isMulti { s.selectedPhotos.remove(item.id) }
                                            else { s.selectedPhotos.insert(item.id) }
                                            anchorID = item.id
                                        } label: {
                                            Image(systemName: isMulti ? "checkmark.square.fill" : "square")
                                                .font(.system(size: 12.5, weight: isMulti ? .semibold : .medium))
                                                .foregroundStyle(isMulti ? WorkspaceTokens.accent : Color.white.opacity(0.92))
                                                .frame(width: 22, height: 22)
                                                .background(Color.black.opacity(isMulti ? 0.65 : 0.34), in: RoundedRectangle(cornerRadius: 5))
                                                .workspaceSymbolEffect(
                                                    WorkspaceMotion.stateAchieved(options: accessOptions),
                                                    value: isMulti
                                                )
                                        }
                                        .buttonStyle(WorkspacePlainButtonStyle())
                                        .help(L10n.tr(isMulti ? "已加入多选" : "加入选择"))
                                        .accessibilityLabel("\(L10n.tr("加入选择"))：\(item.displayName)")

                                        if let cm = s.cullMetrics[item.id] {
                                            let badgeMaxW: CGFloat = thumbSize < 160 ? max(28, CGFloat(thumbSize) - 92) : 80
                                            if cm.eyesClosed {
                                                Text(L10n.tr("闭眼"))
                                                    .font(.system(size: 9, weight: .semibold))
                                                    .lineLimit(1).truncationMode(.tail)
                                                    .frame(maxWidth: badgeMaxW)
                                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                                    .background(.red.opacity(0.85), in: Capsule())
                                                    .foregroundStyle(.white)
                                            } else if cm.isBlurry {
                                                Text(L10n.tr("模糊"))
                                                    .font(.system(size: 9, weight: .semibold))
                                                    .lineLimit(1).truncationMode(.tail)
                                                    .frame(maxWidth: badgeMaxW)
                                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                                    .background(.orange.opacity(0.85), in: Capsule())
                                                    .foregroundStyle(.white)
                                            } else if cm.isBurstBest {
                                                Text(L10n.tr("最佳"))
                                                    .font(.system(size: 9, weight: .semibold))
                                                    .lineLimit(1).truncationMode(.tail)
                                                    .frame(maxWidth: badgeMaxW)
                                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                                    .background(.green.opacity(0.85), in: Capsule())
                                                    .foregroundStyle(.white)
                                            }
                                        }
                                        Spacer()
                                    }
                                    Spacer()
                                    if entry.stackBadgeCount > 1, let gid = entry.burstGroupID {
                                        HStack {
                                            Spacer()
                                            Button {
                                                if s.expandedBurstGroups.contains(gid) {
                                                    s.expandedBurstGroups.remove(gid)
                                                } else {
                                                    s.expandedBurstGroups.insert(gid)
                                                }
                                            } label: {
                                                HStack(spacing: 3) {
                                                    Image(systemName: entry.isExpanded ? "square.stack.3d.up.fill" : "square.stack.3d.up")
                                                        .font(.system(size: 9))
                                                    Text("×\(entry.stackBadgeCount)")
                                                        .font(.system(size: 9.5, weight: .semibold))
                                                }
                                                .padding(.horizontal, 6).padding(.vertical, 2.5)
                                                .background(.black.opacity(0.70), in: Capsule())
                                                .foregroundStyle(.white)
                                            }
                                            .buttonStyle(WorkspacePlainButtonStyle())
                                            .help(L10n.tr(entry.isExpanded ? "收起连拍堆叠" : "展开连拍堆叠"))
                                        }
                                    }
                                }
                                .padding(6)
                            }

                            HStack(spacing: 4) {
                                Text(item.displayName)
                                    .font(.system(size: 11, weight: isCurrent ? .semibold : .regular))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                if item.isVirtualCopy {
                                    Text("VC")
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 4).padding(.vertical, 1)
                                        .background(WorkspaceTokens.accent.opacity(0.2), in: Capsule())
                                }
                            }

                            HStack(spacing: 2) {
                                ForEach(1...5, id: \.self) { star in
                                    Button {
                                        s.setRating(item.rating == star ? 0 : star, for: item.id)
                                    } label: {
                                        Image(systemName: star <= item.rating ? "star.fill" : "star")
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(star <= item.rating ? WorkspaceTokens.rating : .secondary.opacity(0.4))
                                    }
                                    .buttonStyle(WorkspacePlainButtonStyle())
                                    .disabled(!s.canMarkPhoto(item))
                                    .accessibilityLabel(L10n.starAccessibilityLabel(star: star, selected: star <= item.rating, itemName: item.displayName))
                                }
                                Spacer()
                                if item.hasEdits {
                                    Text("±")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(WorkspaceTokens.accent)
                                        .help(L10n.tr("已编辑"))
                                }
                                if let ori = item.orientation {
                                    Text(L10n.tr(ori == .portrait ? "竖" : ori == .landscape ? "横" : "方"))
                                        .font(.system(size: 9.5, weight: .medium))
                                        .padding(.horizontal, 4).padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 3))
                                        .foregroundStyle(.secondary)
                                }
                                Text(item.url.pathExtension.uppercased())
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            if let fb = s.clientFeedback(for: item.id) {
                                HStack(spacing: 4) {
                                    if fb.picked {
                                        Image(systemName: "heart.fill")
                                            .font(.system(size: 9))
                                            .foregroundStyle(WorkspaceTokens.error)
                                    }
                                    if fb.rating > 0 {
                                        Text("★\(fb.rating)")
                                            .font(.system(size: 9.5, weight: .medium))
                                            .monospacedDigit()
                                            .foregroundStyle(WorkspaceTokens.rating)
                                    }
                                    if fb.hasNote {
                                        Image(systemName: "text.bubble.fill")
                                            .font(.system(size: 9))
                                            .foregroundStyle(WorkspaceTokens.accent)
                                        Text(fb.note.replacingOccurrences(of: "\n", with: " "))
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(WorkspaceTokens.primaryText)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2.5)
                                .background(WorkspaceTokens.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                .help(fb.hasNote ? "\(L10n.tr("客户反馈"))：\(fb.note)" : L10n.tr("客户反馈"))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(isCurrent ? WorkspaceTokens.accent.opacity(0.14)
                                      : isMulti ? WorkspaceTokens.accent.opacity(0.08)
                                      : Color(nsColor: .controlBackgroundColor).opacity(0.45))
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(isCurrent ? WorkspaceTokens.accent
                                        : isMulti ? WorkspaceTokens.accent.opacity(0.6)
                                        : WorkspaceTokens.hairline,
                                        lineWidth: isCurrent ? 1.5 : (isMulti ? 1.1 : 0.6))
                        )
                        .onAppear {
                            visibleGridIDs.insert(item.id)
                            s.setGridThumbnailDemand(visibleGridIDs)
                        }
                        .onDisappear {
                            if visibleGridIDs.remove(item.id) != nil {
                                s.setGridThumbnailDemand(visibleGridIDs)
                            }
                        }
                        .onTapGesture(count: 2) {
                            s.select(idx)
                            s.canvasDisplayMode = .single
                            onOpenInEdit?()
                        }
                        .onTapGesture(count: 1) {
                            handleTap(index: idx, item: item)
                        }
                        .onHover { hovering in
                            hoveredGridID = hovering ? item.id : (hoveredGridID == item.id ? nil : hoveredGridID)
                        }
                        .onDrag {
                            s.makePhotoDragProvider(anchorID: item.id)
                        }
                        .contextMenu { cardMenu(index: idx, item: item) }
                    }
                }
                .padding(16)
            }
            .background(StudioStyle.canvas)
            }
        }
        .alert(L10n.tr("重命名虚拟副本"), isPresented: $showRenameVC) {
            TextField(L10n.tr("副本名称"), text: $renameVCText)
            Button(L10n.tr("取消"), role: .cancel) {}
            Button(L10n.tr("保存")) {
                if let vcID = renamingVCID {
                    s.renameVirtualCopy(vcID, name: renameVCText)
                }
            }
            .disabled(renameVCText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .onChange(of: s.folder) { _, _ in
            visibleGridIDs.removeAll()
            s.setGridThumbnailDemand([])
        }
        .onChange(of: s.visiblePhotoIndices) { _, next in
            let allowed = Set(next.compactMap { s.items.indices.contains($0) ? s.items[$0].id : nil })
            let pruned = visibleGridIDs.intersection(allowed)
            if pruned != visibleGridIDs {
                visibleGridIDs = pruned
                s.setGridThumbnailDemand(visibleGridIDs)
            }
        }
        .onDisappear {
            visibleGridIDs.removeAll()
            s.setGridThumbnailDemand([])
        }
    }

    private func handleTap(index: Int, item: PhotoItem) {
        let mods = NSEvent.modifierFlags
        if mods.contains(.command) {
            if s.selectedPhotos.contains(item.id) { s.selectedPhotos.remove(item.id) }
            else { s.selectedPhotos.insert(item.id) }
            anchorID = item.id
            return
        }
        let visible = s.visiblePhotoIndices
        if mods.contains(.shift), let end = visible.firstIndex(of: index) {
            let aid = anchorID ?? s.current?.id
            let start = visible.firstIndex { s.items[$0].id == aid } ?? end
            let range = min(start, end)...max(start, end)
            s.selectedPhotos = Set(range.map { s.items[visible[$0]].id })
        } else {
            s.selectedPhotos = []
            anchorID = item.id
        }
        s.select(index)
    }

    @ViewBuilder
    private func cardMenu(index: Int, item: PhotoItem) -> some View {
        Button(L10n.tr("单张编辑")) {
            guard s.items.indices.contains(index), s.items[index].id == item.id, s.select(index) else { return }
            s.canvasDisplayMode = .single
            onOpenInEdit?()
        }
        Button(L10n.tr("设为双图对比基准")) {
            s.comparePrimaryID = item.id
            s.workspaceSession?.bridgeStageMode = .compare
            s.compareSubMode = .sideBySide
            s.canvasDisplayMode = .compare
        }
        Button(L10n.tr("设为参考图")) {
            s.setReferencePhoto(item.url, copyID: item.virtualCopyID)
            s.enterEditView(.reference)
        }
        Button(L10n.tr("找相似照片")) {
            s.findSimilarPhotos(to: item.id)
        }
        .disabled(item.isVirtualCopy)
        Divider()
        Button(L10n.tr(item.picked ? "取消标记" : "标记为精选")) {
            s.togglePick(for: item.id)
        }.disabled(!s.canMarkPhoto(item))
        Button(L10n.tr(item.rejected ? "取消淘汰" : "淘汰照片")) {
            s.toggleReject(for: item.id)
        }.disabled(!s.canMarkPhoto(item))
        Menu(L10n.tr("颜色标签")) {
            ForEach(ColorLabel.allCases, id: \.self) { lbl in
                Button(L10n.tr(lbl.label)) {
                    if lbl == .none {
                        s.setColorLabel(item.colorLabel, for: item.id)
                    } else {
                        if item.colorLabel != lbl { s.setColorLabel(lbl, for: item.id) }
                    }
                }
            }
        }.disabled(!s.canMarkPhoto(item))
        Divider()
        Button(L10n.tr("创建虚拟副本")) {
            guard s.items.indices.contains(index), s.items[index].id == item.id, s.select(index) else { return }
            s.createVirtualCopy()
        }.disabled(!s.canMarkPhoto(item))
        if item.isVirtualCopy {
            Button(L10n.tr("重命名虚拟副本…")) {
                renamingVCID = item.id
                renameVCText = item.virtualCopyName ?? "副本"
                showRenameVC = true
            }.disabled(!s.canMarkPhoto(item))
            Button(L10n.tr("删除虚拟副本"), role: .destructive) {
                guard s.items.indices.contains(index), s.items[index].id == item.id, s.select(index) else { return }
                s.confirmAndDeleteCurrentVirtualCopy(on: NSApp.keyWindow)
            }.disabled(!s.canMarkPhoto(item))
        }
        Divider()
        BridgePhotoMenuActions(s: s, index: index, item: item)
        Divider()
        Button(L10n.tr("导出 XMP 旁档")) {
            guard s.items.indices.contains(index), s.items[index].id == item.id, s.select(index) else { return }
            s.exportCurrentXMP()
        }.disabled(!s.canMarkPhoto(item))
    }
}

// MARK: - 对比/多图视口与候选解析（V02–V05）

/// 单个对比画面的缩放/平移状态。
struct ComparePaneViewport: Equatable {
    var scale: CGFloat = 1
    var offset: CGSize = .zero
}

/// 双图/多图/修改前后的视口状态机。
/// - 同步缩放打开：所有画面共用 `shared`。
/// - 同步缩放关闭：每个画面按 `paneID` 独立保存，`activePane` 是 2x/4x 的作用对象并画出活动边框（V04）。
/// - 切换候选：跟随「切片保持视口」偏好；未开启时复位（V03）。
struct CompareViewportState: Equatable {
    var syncPanZoom = true
    var shared = ComparePaneViewport()
    var independent: [String: ComparePaneViewport] = [:]
    var activePane: String?

    func viewport(for paneID: String) -> ComparePaneViewport {
        syncPanZoom ? shared : (independent[paneID] ?? shared)
    }

    mutating func put(_ value: ComparePaneViewport, in paneID: String) {
        if syncPanZoom {
            shared = value
        } else {
            activePane = paneID
            independent[paneID] = value
        }
    }

    /// 切换「同步缩放」。关闭时默认聚焦候选画面；重开时保留当前活动画面的视口（V04）。
    mutating func setSync(_ enabled: Bool, defaultActivePane: String) {
        guard enabled != syncPanZoom else { return }
        syncPanZoom = enabled
        if enabled {
            if let id = activePane, let value = independent[id] { shared = value }
            independent.removeAll()
            activePane = nil
        } else {
            if activePane == nil { activePane = defaultActivePane }
        }
    }

    /// 独立模式下点击画面，把 2x/4x 与拖拽的作用对象设为它。
    mutating func selectPane(_ paneID: String) {
        guard !syncPanZoom else { return }
        activePane = paneID
    }

    /// 适合 / 倍率按钮。独立模式下必须落到当前高亮画面，不能再回写共享状态（V04）。
    mutating func setScale(_ scale: CGFloat, reset: Bool = false, defaultActivePane: String) {
        if syncPanZoom {
            shared = ComparePaneViewport(scale: scale, offset: reset ? .zero : shared.offset)
            independent.removeAll()
        } else {
            let id = activePane ?? defaultActivePane
            activePane = id
            let current = independent[id] ?? shared
            independent[id] = ComparePaneViewport(scale: scale, offset: reset ? .zero : current.offset)
        }
    }

    /// 候选/当前照片改变：开启「切换保持视口」时保留两边位置，否则复位（V03）。
    mutating func photoChanged(lockViewport: Bool, defaultActivePane: String) {
        guard !lockViewport else {
            if !syncPanZoom, activePane == nil { activePane = defaultActivePane }
            return
        }
        shared = ComparePaneViewport()
        independent.removeAll()
        activePane = syncPanZoom ? nil : defaultActivePane
    }
}

/// 多图同屏的分页与焦点规则（V01）。
/// 翻页只改页码会留下“看不见的当前片”——键盘 0–5 星级/旗标会改到旧页照片。
/// 这里统一：翻页、筛选、多选池变化后，当前焦点必须落在当前页的可见照片上。
@MainActor
enum SurveyPaging {
    static let pageSize = 4

    /// 候选池：有 ≥2 张可见勾选时只看勾选，否则看当前筛选的全部可见照片。
    static func pool(_ s: AppState) -> [PhotoItem] {
        let visible = s.visiblePhotoIndices
        guard !visible.isEmpty else { return [] }
        let selectedVisible = visible.filter { s.selectedPhotos.contains(s.items[$0].id) }
        if selectedVisible.count >= 2 { return selectedVisible.map { s.items[$0] } }
        return visible.map { s.items[$0] }
    }

    static func pageCount(_ pool: [PhotoItem]) -> Int {
        max(1, (pool.count + pageSize - 1) / pageSize)
    }

    static func clamp(_ page: Int, pool: [PhotoItem]) -> Int {
        min(max(page, 0), pageCount(pool) - 1)
    }

    static func items(in page: Int, pool: [PhotoItem]) -> [PhotoItem] {
        guard !pool.isEmpty else { return [] }
        let start = clamp(page, pool: pool) * pageSize
        let end = min(pool.count, start + pageSize)
        guard start < end else { return [] }
        return Array(pool[start..<end])
    }

    /// 当前片所在的页；当前片不在候选池里时沿用上一页并夹到有效范围。
    static func page(for s: AppState, currentPage: Int) -> Int {
        let pool = pool(s)
        guard !pool.isEmpty else { return 0 }
        if let cur = s.current, let idx = pool.firstIndex(where: { $0.id == cur.id }) {
            return idx / pageSize
        }
        return clamp(currentPage, pool: pool)
    }

    /// 翻页/筛选/多选池变化后，确保“当前”焦点落在当前页（否则键盘星级/旗标会改到看不见的照片）。
    /// 返回需要切换到的照片索引；当前片已在当前页时返回 nil。
    static func focusTarget(for s: AppState, page: Int) -> Int? {
        let pageItems = items(in: page, pool: pool(s))
        guard let first = pageItems.first else { return nil }
        if let cur = s.current, pageItems.contains(where: { $0.id == cur.id }) { return nil }
        return s.items.firstIndex(where: { $0.id == first.id })
    }

    /// View 的统一入口：筛选/多选/当前片变化后，返回应显示的页和需要聚焦的照片索引。
    static func syncTarget(for s: AppState, currentPage: Int) -> (page: Int, focusIndex: Int?) {
        let page = page(for: s, currentPage: currentPage)
        return (page, focusTarget(for: s, page: page))
    }

    /// View 的统一入口：翻页后返回新页和该页首张的索引（把焦点移到该页首张）。
    static func goTarget(for s: AppState, targetPage: Int) -> (page: Int, focusIndex: Int?) {
        let page = clamp(targetPage, pool: pool(s))
        return (page, focusTarget(for: s, page: page))
    }
}

/// 双图对比的“基准 / 候选”解析（V02）。
/// 始终在可见集合里选两张不同的照片；基准被筛选隐藏时自动回退到相邻可见片。
@MainActor
enum ComparePairResolver {
    /// 当前锚点在可见集合里的位置；当前片被筛选隐藏时退到第一张可见片。
    private static func anchorPosition(_ s: AppState, visible: [Int]) -> Int? {
        guard !visible.isEmpty else { return nil }
        if let pos = visible.firstIndex(of: s.currentIndex) { return pos }
        return 0
    }

    /// 左：对比基准。显式基准必须在可见集合内才有效；换排序/筛选后回退到相邻可见片。
    static func primary(for s: AppState) -> PhotoItem? {
        let visible = s.visiblePhotoIndices
        guard let pos = anchorPosition(s, visible: visible) else { return nil }
        if let pid = s.comparePrimaryID,
           let p = visible.firstIndex(where: { s.items[$0].id == pid }),
           p != pos || visible.count == 1 {
            return s.items[visible[p]]
        }
        if visible.count >= 2 {
            // 显式基准与当前重合（←/→ 走到基准）时把基准让给相邻片，仍对比两个不同对象。
            return s.items[visible[pos > 0 ? pos - 1 : 1]]
        }
        return s.items[visible[pos]]
    }

    /// 右：候选。基准与当前相同（走到基准或显式把当前设为基准）时，取最近的另一张可见片。
    static func candidate(for s: AppState, primary: PhotoItem?) -> PhotoItem? {
        let visible = s.visiblePhotoIndices
        guard let pos = anchorPosition(s, visible: visible) else { return nil }
        let current = s.items[visible[pos]]
        guard let p = primary, p.id == current.id else { return current }
        guard visible.count >= 2 else { return nil }
        let nextPos = pos + 1 < visible.count ? pos + 1 : pos - 1
        return s.items[visible[nextPos]]
    }

    static func pair(for s: AppState) -> (primary: PhotoItem?, candidate: PhotoItem?) {
        let p = primary(for: s)
        return (p, candidate(for: s, primary: p))
    }

    /// 「上一候选 / 下一候选」：候选导航跳过基准，返回目标在 items 中的索引。
    static func stepCandidate(for s: AppState, delta: Int) -> Int? {
        let visible = s.visiblePhotoIndices
        guard visible.count >= 2, let pos = anchorPosition(s, visible: visible) else { return nil }
        let primaryID = primary(for: s)?.id
        var p = pos
        for _ in 0..<visible.count {
            p = (p + delta + visible.count) % visible.count
            let item = s.items[visible[p]]
            if item.id != primaryID { return visible[p] }
        }
        return nil
    }
}

/// 多图对比 / 同屏选片 / 修改前后视图（C / N）：支持双图锁定对比、2~4 张同屏选片（Survey）、捏合缩放与同步平移。
/// 对比倍率按钮（V05）：全部是相对「适合窗口」的倍数，不再出现与「适合」等价的 “1x”。
enum CompareZoomPreset: CaseIterable {
    case fit, relative2, relative4

    var scale: CGFloat {
        switch self {
        case .fit: return 1
        case .relative2: return 2
        case .relative4: return 4
        }
    }
    var resetsOffset: Bool { self == .fit }
    var title: String {
        switch self {
        case .fit: return L10n.tr("适合")
        case .relative2: return L10n.tr("适合 ×2")
        case .relative4: return L10n.tr("适合 ×4")
        }
    }
    var help: String {
        switch self {
        case .fit: return L10n.tr("把画面缩放到刚好适合窗口（相对倍率 1×），并清除平移")
        case .relative2: return L10n.tr("相对「适合窗口」放大 2 倍；不是原图 100% 像素")
        case .relative4: return L10n.tr("相对「适合窗口」放大 4 倍；不是原图 100% 像素")
        }
    }
}

struct CompareCanvasView: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @State private var viewport = CompareViewportState()
    @State private var gestureScaleBase: CGFloat?
    @State private var dragStart: CGSize?
    @State private var surveyPage: Int = 0
    /// 对比子模式的「滞后副本」：视图身份靠它切换，transition 才有播放时机。
    @State private var animatedCompareMode: CompareSubMode = .beforeAfter
    @Environment(\.workspaceAccessibility) private var accessOptions
    var embeddedInBridge: Bool = false

    /// 关闭同步缩放时的默认活动画面（V04：默认聚焦候选并画出活动边框）。
    private var defaultActivePaneID: String {
        switch s.compareSubMode {
        case .beforeAfter: return "edited"
        case .sideBySide: return "side-candidate"
        case .survey:
            let list = surveyItems
            if let cur = s.current, let slot = list.firstIndex(where: { $0.id == cur.id }) {
                return "survey-slot-\(slot)"
            }
            return "survey-slot-0"
        }
    }

    private func pane(_ id: String) -> ComparePaneViewport { viewport.viewport(for: id) }
    private func put(_ value: ComparePaneViewport, in id: String) { viewport.put(value, in: id) }
    private func setScale(_ scale: CGFloat, reset: Bool = false) {
        viewport.setScale(scale, reset: reset, defaultActivePane: defaultActivePaneID)
    }
    private func paneDrag(_ id: String, size: CGSize) -> some Gesture {
        DragGesture().onChanged { v in
            var view = pane(id)
            let start = dragStart ?? view.offset
            dragStart = start
            let x = size.width * 0.48, y = size.height * 0.48
            view.offset = CGSize(width: min(x * view.scale, max(-x * view.scale, start.width + v.translation.width)),
                                 height: min(y * view.scale, max(-y * view.scale, start.height + v.translation.height)))
            put(view, in: id)
        }.onEnded { _ in dragStart = nil }
    }
    private func paneZoom(_ id: String) -> some Gesture {
        MagnificationGesture().onChanged { value in
            var view = pane(id)
            let base = gestureScaleBase ?? view.scale
            gestureScaleBase = base
            view.scale = min(max(base * value, 0.5), 8)
            put(view, in: id)
        }.onEnded { _ in gestureScaleBase = nil }
    }
    private func paneBorder(_ id: String) -> some View {
        Rectangle().stroke(!viewport.syncPanZoom && viewport.activePane == id ? WorkspaceTokens.accent : Color.clear, lineWidth: 3)
            .allowsHitTesting(false)
    }

    private var surveyPool: [PhotoItem] { SurveyPaging.pool(s) }

    private var totalSurveyPages: Int { SurveyPaging.pageCount(surveyPool) }

    private var clampedSurveyPage: Int { SurveyPaging.clamp(surveyPage, pool: surveyPool) }

    private var surveyItems: [PhotoItem] { SurveyPaging.items(in: clampedSurveyPage, pool: surveyPool) }

    /// 只在多图同屏模式生效：翻页、筛选、多选池变化后把焦点落到当前页首张（V01）。
    private func syncSurveyPageToCurrentIfNeeded() {
        guard s.compareSubMode == .survey else { return }
        let target = SurveyPaging.syncTarget(for: s, currentPage: surveyPage)
        if surveyPage != target.page { surveyPage = target.page }
        if let focus = target.focusIndex, s.select(focus) {
            // s.select 触发 onChange(current) 后会回到这里；此时当前片已在页内，属无操作。
        }
    }

    /// 翻页并同步焦点到该页首张（V01：键盘星级/旗标作用于当前页看得见的照片）。
    private func goSurveyPage(_ target: Int) {
        let next = SurveyPaging.goTarget(for: s, targetPage: target)
        surveyPage = next.page
        if let focus = next.focusIndex {
            _ = s.select(focus)
        }
    }

    private func setPrimaryCandidate(_ item: PhotoItem) {
        s.comparePrimaryID = item.id
        if s.current?.id == item.id {
            let visible = s.visiblePhotoIndices
            if let pos = visible.firstIndex(where: { s.items[$0].id == item.id }) {
                if pos + 1 < visible.count {
                    s.select(visible[pos + 1])
                } else if pos > 0 {
                    s.select(visible[pos - 1])
                }
            } else if let firstOther = visible.first(where: { s.items[$0].id != item.id }) {
                s.select(firstOther)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    WorkspaceGlassSegmentedControl(selection: $s.compareSubMode, options: CompareSubMode.allCases) { m in
                        Text(L10n.tr(m.label))
                    }
                    .controlSize(.small)
                    .frame(width: 248)

                    if s.compareSubMode == .sideBySide {
                        Button(L10n.tr("左右交换")) {
                            let pair = ComparePairResolver.pair(for: s)
                            let left = pair.primary
                            let right = pair.candidate
                            if let r = right { s.comparePrimaryID = r.id }
                            if let l = left, let idx = s.items.firstIndex(where: { $0.id == l.id }) {
                                s.select(idx)
                            }
                        }
                        .controlSize(.mini).lineLimit(1)
                        .disabled(ComparePairResolver.pair(for: s).primary == nil)

                        Button(L10n.tr("上一候选")) {
                            if let prev = ComparePairResolver.stepCandidate(for: s, delta: -1) { s.select(prev) }
                        }
                        .controlSize(.mini).lineLimit(1)
                        .disabled(ComparePairResolver.stepCandidate(for: s, delta: -1) == nil)

                        Button(L10n.tr("下一候选")) {
                            if let next = ComparePairResolver.stepCandidate(for: s, delta: 1) { s.select(next) }
                        }
                        .controlSize(.mini).lineLimit(1)
                        .disabled(ComparePairResolver.stepCandidate(for: s, delta: 1) == nil)
                    } else if s.compareSubMode == .survey && surveyPool.count > 4 {
                        let startNum = clampedSurveyPage * 4 + 1
                        let endNum = min(surveyPool.count, startNum + surveyItems.count - 1)
                        Button {
                            goSurveyPage(clampedSurveyPage - 1)
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .controlSize(.mini)
                        .disabled(clampedSurveyPage <= 0)
                        Text("\(startNum)–\(endNum) / \(surveyPool.count)")
                            .font(.monospacedDigit(.system(size: 10.5))())
                            .foregroundStyle(.secondary)
                        Button {
                            goSurveyPage(clampedSurveyPage + 1)
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .controlSize(.mini)
                        .disabled(clampedSurveyPage >= totalSurveyPages - 1)
                        if s.visibleSelectedPhotos.count >= 2 {
                            Text(String(format: L10n.tr("评分 / 旗标按键作用于已选 %d 张（本页 %d 张）"),
                                        s.visibleSelectedPhotos.count,
                                        surveyItems.filter { s.selectedPhotos.contains($0.id) }.count))
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .help(L10n.tr("多选跨页时，键盘评级与旗标会作用于全部可见勾选照片；当前页内已用「已选」标出属于该范围的照片"))
                        }
                    }

                    Spacer(minLength: 8)

                    Toggle(L10n.tr("同步缩放"), isOn: Binding(
                        get: { viewport.syncPanZoom },
                        set: { viewport.setSync($0, defaultActivePane: defaultActivePaneID); dragStart = nil; gestureScaleBase = nil }
                    ))
                        .toggleStyle(.checkbox)
                        .font(.system(size: 10.5)).lineLimit(1)

                    // V05：倍率一律是相对「适合窗口」的倍数，不再用与「适合」等价的“1x”冒充 100% 像素。
                    ForEach(CompareZoomPreset.allCases, id: \.self) { preset in
                        Button(preset.title) { setScale(preset.scale, reset: preset.resetsOffset) }
                            .controlSize(.mini).lineLimit(1)
                            .help(preset.help)
                    }
                    if !embeddedInBridge {
                        Button(L10n.tr("返回单张")) { s.canvasDisplayMode = .single }.controlSize(.mini).lineLimit(1)
                    }
                }
                .frame(minWidth: 560)
                .padding(.horizontal, 12).padding(.vertical, 6)
            }
            .environment(\.workspaceInsideGlassSurface, true)
            .workspaceGlassSurface(cornerRadius: 10)
            .padding(.horizontal, 8).padding(.vertical, 4)

            GeometryReader { geo in
                Group {
                    // 对比模式的三种形态（前后 / 并排 / 多图）之间交叉淡入。
                    // 硬切会让「换了一种比较方式」这件事显得像跳帧。
                    //
                    // transition 必须挂在**每个 case 内的视图**上：
                    // 挂在外层 Group 上不会播 —— Group 的身份从不改变，
                    // 没有视图被插入或移除，transition 无从触发。
                    switch animatedCompareMode {
                    case .beforeAfter:
                        beforeAfterBody(size: geo.size)
                            .transition(.opacity)
                    case .sideBySide:
                        sideBySideBody(size: geo.size)
                            .transition(.opacity)
                    case .survey:
                        surveyBody(size: geo.size)
                            .transition(.opacity)
                    }
                }
            }
            .background(StudioStyle.canvas)
            .onAppear { animatedCompareMode = s.compareSubMode; syncSurveyPageToCurrentIfNeeded(); prefetchCompareFrames() }
            .onChange(of: s.source != nil) { _, ready in
                if ready && s.compareSubMode == .beforeAfter { s.refreshBefore() }
            }
            .onChange(of: s.current?.id) { _, _ in
                viewport.photoChanged(lockViewport: s.workspaceSession?.lockViewportOnSwitch == true,
                                      defaultActivePane: defaultActivePaneID)
                dragStart = nil; gestureScaleBase = nil
                syncSurveyPageToCurrentIfNeeded()
                prefetchCompareFrames()
            }
            .onChange(of: s.comparePrimaryID) { _, _ in
                if !viewport.syncPanZoom { viewport.activePane = defaultActivePaneID }
                dragStart = nil; gestureScaleBase = nil
                prefetchCompareFrames()
            }
            .onChange(of: s.compareSubMode) { _, next in
                viewport.independent.removeAll()
                viewport.activePane = viewport.syncPanZoom ? nil : defaultActivePaneID
                dragStart = nil; gestureScaleBase = nil
                syncSurveyPageToCurrentIfNeeded(); prefetchCompareFrames()
                // 用滞后的状态在动画事务里提交视图身份，transition 才会真的播。
                // 直接在 onChange 里改 s.compareSubMode 是来不及的 ——
                // 状态此刻已经变了，transition 的播放时机早已错过。
                guard !accessOptions.reduceMotion else { animatedCompareMode = next; return }
                withAnimation(WorkspaceMotion.Spring.panel) {
                    animatedCompareMode = next
                }
            }
            .onChange(of: s.visiblePhotoIndices) { _, _ in
                syncSurveyPageToCurrentIfNeeded()
                prefetchCompareFrames()
            }
            .onChange(of: s.selectedPhotos) { _, _ in
                if !viewport.syncPanZoom { viewport.activePane = defaultActivePaneID }
                syncSurveyPageToCurrentIfNeeded(); prefetchCompareFrames()
            }
            .onChange(of: surveyPage) { _, _ in prefetchCompareFrames() }
        }
    }

    private func prefetchCompareFrames() {
        switch s.compareSubMode {
        case .beforeAfter:
            if s.source == nil { s.ensureCurrentSourceLoaded() }
            s.refreshBefore()
        case .sideBySide:
            let pair = ComparePairResolver.pair(for: s)
            for item in [pair.primary, pair.candidate].compactMap({ $0 }) {
                if item.id == s.current?.id {
                    if s.source == nil { s.ensureCurrentSourceLoaded() }
                } else {
                    s.ensureMultiViewFrame(for: item)
                }
            }
        case .survey:
            for item in surveyItems {
                if item.id == s.current?.id && s.source == nil { s.ensureCurrentSourceLoaded() }
                s.ensureMultiViewFrame(for: item)
            }
        }
    }

    private func liveFrame(for item: PhotoItem) -> PreviewFrame? {
        if item.id == s.current?.id { return s.previewFrame?.key.photoID == item.id ? s.previewFrame : nil }
        return s.multiViewFrames[item.id]
    }

    @ViewBuilder
    private func beforeAfterBody(size: CGSize) -> some View {
        let halfW = max(1, (size.width - 2) / 2)
        let h = max(1, size.height)
        HStack(spacing: 2) {
            rawFramePane(title: L10n.tr("修改前原图"),
                         frame: s.beforeFrame?.key.photoID == s.current?.id ? s.beforeFrame : nil,
                         size: CGSize(width: halfW, height: h),
                         isLiveMetal: false)
            Rectangle().fill(Color.white.opacity(0.25)).frame(width: 2)
            rawFramePane(title: L10n.tr("当前调整"),
                         frame: s.previewFrame?.key.photoID == s.current?.id ? s.previewFrame : nil,
                         size: CGSize(width: halfW, height: h),
                         isLiveMetal: true)
        }
    }

    @ViewBuilder
    private func sideBySideBody(size: CGSize) -> some View {
        let halfW = max(1, (size.width - 2) / 2)
        let h = max(1, size.height)
        // V02：始终解析为两张不同的可见照片（走到基准、换排序/筛选后也一样）。
        let pair = ComparePairResolver.pair(for: s)
        let left = pair.primary
        let right = pair.candidate
        HStack(spacing: 2) {
            if let left {
                itemPane(item: left, badge: L10n.tr("对比基准"),
                         size: CGSize(width: halfW, height: h), isPrimary: true,
                         paneID: "side-primary")
            } else {
                Spacer().frame(width: halfW, height: h)
            }
            Rectangle().fill(Color.white.opacity(0.25)).frame(width: 2)
            if let right {
                itemPane(item: right,
                         badge: right.id == s.current?.id ? L10n.tr("候选当前") : L10n.tr("对比候选"),
                         size: CGSize(width: halfW, height: h), isPrimary: false,
                         paneID: "side-candidate")
            } else if left != nil {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 22))
                        .foregroundStyle(.secondary)
                    Text(L10n.tr("当前仅有一张可见照片可供对比"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(width: halfW, height: h)
                .background(StudioStyle.canvas)
            } else {
                Spacer().frame(width: halfW, height: h)
            }
        }
    }

    @ViewBuilder
    private func surveyBody(size: CGSize) -> some View {
        let list = surveyItems
        if list.count <= 2 {
            let colW = max(1, (size.width - 2) / CGFloat(max(1, list.count)))
            HStack(spacing: 2) {
                ForEach(Array(list.enumerated()), id: \.element.id) { slot, item in
                    itemPane(item: item, badge: item.id == s.current?.id ? L10n.tr("当前") : nil,
                             size: CGSize(width: colW, height: max(1, size.height)),
                             isPrimary: s.comparePrimaryID == item.id,
                             paneID: "survey-slot-\(slot)")
                }
            }
        } else {
            let colW = max(1, (size.width - 2) / 2)
            let rowH = max(1, (size.height - 2) / 2)
            VStack(spacing: 2) {
                HStack(spacing: 2) {
                    itemPane(item: list[0], badge: list[0].id == s.current?.id ? L10n.tr("当前") : nil,
                             size: CGSize(width: colW, height: rowH), isPrimary: s.comparePrimaryID == list[0].id,
                             paneID: "survey-slot-0")
                    itemPane(item: list[1], badge: list[1].id == s.current?.id ? L10n.tr("当前") : nil,
                             size: CGSize(width: colW, height: rowH), isPrimary: s.comparePrimaryID == list[1].id,
                             paneID: "survey-slot-1")
                }
                HStack(spacing: 2) {
                    itemPane(item: list[2], badge: list[2].id == s.current?.id ? L10n.tr("当前") : nil,
                             size: CGSize(width: colW, height: rowH), isPrimary: s.comparePrimaryID == list[2].id,
                             paneID: "survey-slot-2")
                    if list.count > 3 {
                        itemPane(item: list[3], badge: list[3].id == s.current?.id ? L10n.tr("当前") : nil,
                                 size: CGSize(width: colW, height: rowH), isPrimary: s.comparePrimaryID == list[3].id,
                                 paneID: "survey-slot-3")
                    } else {
                        StudioStyle.canvas.frame(width: colW, height: rowH)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func itemPane(item: PhotoItem, badge: String?, size: CGSize, isPrimary: Bool, paneID: String) -> some View {
        let isCur = item.id == s.current?.id
        let frame = liveFrame(for: item)
        let view = pane(paneID)
        let imgH = max(1, size.height - 30)
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                StudioStyle.canvas
                if let frame {
                    let fit = DisplayTransform.rect(bitmap: frame.bitmapSize,
                                                    in: CGRect(origin: .zero, size: CGSize(width: size.width, height: imgH)),
                                                    fill: false)
                    let effScale = view.scale
                    let effOffset = view.offset
                    let candidateRect = CGRect(
                        x: size.width / 2 - (fit.width * effScale) / 2 + effOffset.width,
                        y: imgH / 2 - (fit.height * effScale) / 2 + effOffset.height,
                        width: fit.width * effScale,
                        height: fit.height * effScale
                    )
                    let scaledRect = CanvasViewport.bounded(candidateRect, in: CGRect(x: 0, y: 0, width: size.width, height: imgH))
                    MetalCanvasView(
                        metalImage: frame.metalImage,
                        fallbackCG: frame.image,
                        viewportSize: CGSize(width: size.width, height: imgH),
                        imageRect: scaledRect,
                        edrEnabled: s.edrEnabled,
                        clippingWarning: s.showClippingWarning
                    )
                } else if s.multiViewFailedIDs.contains(item.id) {
                    if let cg = item.thumb {
                        Image(decorative: cg, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: size.width, height: imgH)
                    } else {
                        VStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.system(size: 18))
                                .foregroundStyle(.secondary)
                            Text(item.displayName).font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        .frame(width: size.width, height: imgH)
                    }
                } else {
                    if let placeholder = s.cachedFastCullPreview(for: item.url) ?? item.thumb {
                        ZStack(alignment: .topTrailing) {
                            Image(decorative: placeholder, scale: 1)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: size.width, height: imgH)
                                .opacity(0.82)
                            ProgressView()
                                .controlSize(.small)
                                .padding(6)
                                .workspaceGlassCapsule()
                                .padding(10)
                        }
                    } else {
                        VStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(item.displayName).font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        .frame(width: size.width, height: imgH)
                    }
                }

                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .workspaceGlassCapsule()
                        .padding(8)
                }
            }
            .frame(width: size.width, height: imgH)
            .clipped()
            .contentShape(Rectangle())
            .overlay { paneBorder(paneID) }
            .gesture(paneDrag(paneID, size: size))
            .simultaneousGesture(paneZoom(paneID))
            .onTapGesture {
                if !viewport.syncPanZoom { viewport.selectPane(paneID) }
                else if let idx = s.items.firstIndex(where: { $0.id == item.id }) { s.select(idx) }
            }
            .task(id: "\(item.id.uuidString)-\(s.multiViewFrames[item.id] == nil ? 0 : 1)-\(s.multiViewFailedIDs.contains(item.id) ? 1 : 0)") {
                if item.id == s.current?.id {
                    if s.source == nil && s.previewFrame?.key.photoID != item.id {
                        s.ensureCurrentSourceLoaded()
                    }
                } else if s.multiViewFrames[item.id] == nil && !s.multiViewFailedIDs.contains(item.id) {
                    s.ensureMultiViewFrame(for: item)
                }
            }

            HStack(spacing: 5) {
                if s.compareSubMode == .survey, s.selectedPhotos.contains(item.id) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(WorkspaceTokens.accent)
                        .help(L10n.tr("已选：键盘评级与旗标会作用于它"))
                }
                Text(item.displayName)
                    .font(.system(size: 10.5, weight: isCur ? .semibold : .regular))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                ForEach(1...5, id: \.self) { star in
                    Button {
                        s.setRating(item.rating == star ? 0 : star, for: item.id)
                    } label: {
                        Image(systemName: star <= item.rating ? "star.fill" : "star")
                            .font(.system(size: 9.5))
                            .foregroundStyle(star <= item.rating ? WorkspaceTokens.rating : .secondary.opacity(0.45))
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .disabled(!s.canMarkPhoto(item))
                    .accessibilityLabel(L10n.starAccessibilityLabel(star: star, selected: star <= item.rating, itemName: item.displayName))
                }
                Button { s.togglePick(for: item.id) } label: {
                    Image(systemName: item.picked ? "flag.fill" : "flag")
                        .font(.system(size: 10))
                        .foregroundStyle(item.picked ? WorkspaceTokens.success : .secondary)
                }.buttonStyle(WorkspacePlainButtonStyle()).disabled(!s.canMarkPhoto(item))
                    .accessibilityLabel(L10n.tr(item.picked ? "取消精选" : "标为精选") + " · " + item.displayName)
                Button { s.toggleReject(for: item.id) } label: {
                    Image(systemName: item.rejected ? "xmark.circle.fill" : "xmark.circle")
                        .font(.system(size: 10))
                        .foregroundStyle(item.rejected ? WorkspaceTokens.error : .secondary)
                }.buttonStyle(WorkspacePlainButtonStyle()).disabled(!s.canMarkPhoto(item))
                    .accessibilityLabel(L10n.tr(item.rejected ? "取消淘汰" : "淘汰照片") + " · " + item.displayName)
                if !isPrimary {
                    Button(L10n.tr("设为基准")) { setPrimaryCandidate(item) }
                        .lineLimit(1)
                        .controlSize(.mini)
                }
            }
            .padding(.horizontal, 8)
            .frame(width: size.width, height: 30)
            .background(.bar)
        }
        .overlay(
            Rectangle().stroke(isCur ? WorkspaceTokens.accent.opacity(0.8) : Color.clear, lineWidth: 1.5)
        )
    }

    @ViewBuilder
    private func rawFramePane(title: String, frame: PreviewFrame?, size: CGSize, isLiveMetal: Bool) -> some View {
        let paneID = isLiveMetal ? "edited" : "original"
        let view = pane(paneID)
        let syncScale = view.scale, syncOffset = view.offset
        ZStack(alignment: .topLeading) {
            StudioStyle.canvas
            if let frame {
                let fit = DisplayTransform.rect(bitmap: frame.bitmapSize,
                                                in: CGRect(origin: .zero, size: size), fill: false)
                let candidateRect = CGRect(
                    x: size.width / 2 - (fit.width * syncScale) / 2 + syncOffset.width,
                    y: size.height / 2 - (fit.height * syncScale) / 2 + syncOffset.height,
                    width: fit.width * syncScale,
                    height: fit.height * syncScale
                )
                let scaledRect = CanvasViewport.bounded(candidateRect, in: CGRect(origin: .zero, size: size))
                if isLiveMetal {
                    MetalCanvasView(
                        metalImage: frame.metalImage,
                        fallbackCG: frame.image,
                        viewportSize: size,
                        imageRect: scaledRect,
                        edrEnabled: s.edrEnabled,
                        clippingWarning: s.showClippingWarning
                    )
                } else {
                    Image(decorative: frame.image, scale: 1)
                        .resizable()
                        .frame(width: scaledRect.width, height: scaledRect.height)
                        .position(x: scaledRect.midX, y: scaledRect.midY)
                        .frame(width: size.width, height: size.height)
                        .clipped()
                }
            } else {
                ProgressView().frame(width: size.width, height: size.height)
            }
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .workspaceGlassCapsule()
                .padding(8)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .contentShape(Rectangle())
        .overlay { paneBorder(paneID) }
        .gesture(paneDrag(paneID, size: size))
        .simultaneousGesture(paneZoom(paneID))
        .onTapGesture { if !viewport.syncPanZoom { viewport.selectPane(paneID) } }
    }
}

/// 锁定参考图（Shift+R）与当前活跃图实时并排/上下调色对齐视图。
struct ReferenceCanvasView: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @State private var verticalSplit = false
    @State private var scale: CGFloat = 1.0
    @State private var gestureScaleBase: CGFloat?
    @State private var offset: CGSize = .zero
    @State private var dragStart: CGSize = .zero
    @State private var showRefPicker = false
    @State private var refSearchText = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Text(L10n.tr("参考视图"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                    Button {
                        showRefPicker.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Text(s.referenceDisplayName ?? L10n.tr("尚未锁定参考图"))
                                .font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9))
                        }
                        .foregroundStyle(WorkspaceTokens.primaryText)
                        .workspaceGlassMenuChrome(compact: true)
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .popover(isPresented: $showRefPicker, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Button(L10n.tr("将当前设为参考")) {
                                    s.setReferencePhoto(s.current?.url, copyID: s.current?.virtualCopyID)
                                    showRefPicker = false
                                }
                                .controlSize(.small)
                                .disabled(s.current == nil)
                                Button(L10n.tr("从文件选取外部参考图…")) {
                                    showRefPicker = false
                                    pickExternalReference()
                                }
                                .controlSize(.small)
                            }
                            if !s.items.isEmpty {
                                HStack(spacing: 4) {
                                    Image(systemName: "magnifyingglass")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                    TextField(L10n.tr("搜索参考照片"), text: $refSearchText)
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 11.5))
                                    if !refSearchText.isEmpty {
                                        Button { refSearchText = "" } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.system(size: 11))
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(WorkspacePlainButtonStyle())
                                    }
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                                let needle = refSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
                                let candidates = needle.isEmpty
                                    ? s.items
                                    : s.items.filter { $0.displayName.localizedStandardContains(needle) }
                                ScrollView {
                                    if candidates.isEmpty {
                                        Text(L10n.tr("无匹配照片"))
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                            .frame(maxWidth: .infinity, minHeight: 48)
                                    } else {
                                    LazyVStack(alignment: .leading, spacing: 2) {
                                        ForEach(candidates) { it in
                                            let isRef = s.referencePhotoURL?.standardizedFileURL == it.url.standardizedFileURL
                                                && s.referenceCopyID == it.virtualCopyID
                                            Button {
                                                s.setReferencePhoto(it.url, copyID: it.virtualCopyID)
                                                showRefPicker = false
                                            } label: {
                                                HStack(spacing: 6) {
                                                    if let cg = it.thumb {
                                                        Image(decorative: cg, scale: 1)
                                                            .resizable().scaledToFill()
                                                            .frame(width: 28, height: 22)
                                                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                                                    } else {
                                                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                                                            .fill(Color.primary.opacity(0.08))
                                                            .frame(width: 28, height: 22)
                                                    }
                                                    Image(systemName: isRef ? "checkmark" : "")
                                                        .font(.system(size: 10, weight: .semibold))
                                                        .foregroundStyle(WorkspaceTokens.accent)
                                                        .frame(width: 12)
                                                    Text(it.displayName)
                                                        .font(.system(size: 11.5))
                                                        .lineLimit(1)
                                                        .truncationMode(.middle)
                                                    Spacer()
                                                    if it.isVirtualCopy {
                                                        Text("VC")
                                                            .font(.system(size: 9.5, weight: .bold))
                                                            .padding(.horizontal, 4).padding(.vertical, 1)
                                                            .background(WorkspaceTokens.accent.opacity(0.2), in: Capsule())
                                                    }
                                                }
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 3)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .background(isRef ? WorkspaceTokens.accent.opacity(0.12) : Color.clear,
                                                            in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                            }
                                            .buttonStyle(WorkspacePlainButtonStyle())
                                        }
                                    }
                                    }
                                }
                                .frame(height: min(240, max(56, CGFloat(candidates.count) * 32)))
                            }
                        }
                        .padding(10)
                        .frame(width: 300)
                        .workspacePopoverSurface()
                    }

                    Spacer(minLength: 8)

                    Button { verticalSplit.toggle() } label: {
                        Image(systemName: verticalSplit ? "rectangle.split.1x2" : "rectangle.split.2x1")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .controlSize(.mini)
                    .help(L10n.tr("切换左右/上下对照布局"))

                    Button(L10n.tr("适合")) { scale = 1.0; offset = .zero; dragStart = .zero }.controlSize(.mini).lineLimit(1)
                    Button(L10n.tr("适合 ×2")) { scale = 2.0 }.controlSize(.mini).lineLimit(1)
                    Button(L10n.tr("匹配参考色调")) {
                        let refURL = s.referencePhotoURL
                        let refCID = s.referenceCopyID
                        Task { @MainActor in
                            _ = await s.runColorMatchAsync(referenceURL: refURL, referenceCopyID: refCID, useLockedReference: true)
                        }
                    }
                    .controlSize(.mini).lineLimit(1)
                    .disabled(s.source == nil || s.referencePhotoURL == nil || s.referenceFrame == nil || s.cropMode || s.syncRunning || s.editingLocked)
                    Button(L10n.tr("将当前设为参考")) { s.setReferencePhoto(s.current?.url, copyID: s.current?.virtualCopyID) }
                        .controlSize(.mini).lineLimit(1)
                        .disabled(s.current == nil)
                    Button(L10n.tr("返回单张")) { s.canvasDisplayMode = .single }
                        .controlSize(.mini).lineLimit(1)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
            }
            .environment(\.workspaceInsideGlassSurface, true)
            .workspaceGlassSurface(cornerRadius: 10)
            .padding(.horizontal, 8).padding(.vertical, 4)

            GeometryReader { geo in
                let paneSize = verticalSplit
                    ? CGSize(width: max(1, geo.size.width), height: max(1, (geo.size.height - 2) / 2))
                    : CGSize(width: max(1, (geo.size.width - 2) / 2), height: max(1, geo.size.height))
                Group {
                    if verticalSplit {
                        VStack(spacing: 2) {
                            refPane(size: paneSize)
                            Rectangle().fill(Color.white.opacity(0.25)).frame(height: 2)
                            curPane(size: paneSize)
                        }
                    } else {
                        HStack(spacing: 2) {
                            refPane(size: paneSize)
                            Rectangle().fill(Color.white.opacity(0.25)).frame(width: 2)
                            curPane(size: paneSize)
                        }
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture()
                        .onChanged { v in
                            offset = CGSize(width: dragStart.width + v.translation.width,
                                            height: dragStart.height + v.translation.height)
                        }
                        .onEnded { _ in dragStart = offset }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { value in
                            let base = gestureScaleBase ?? scale
                            if gestureScaleBase == nil { gestureScaleBase = scale }
                            scale = min(max(base * value, 0.5), 8.0)
                        }
                        .onEnded { _ in gestureScaleBase = nil }
                )
            }
            .background(StudioStyle.canvas)
            .onAppear {
                if s.referencePhotoURL == nil { s.setReferencePhoto(s.current?.url, copyID: s.current?.virtualCopyID) }
            }
            .onChange(of: s.current?.id) { _, _ in
                scale = 1.0
                offset = .zero
                dragStart = .zero
                gestureScaleBase = nil
            }
        }
    }

    private func pickExternalReference() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.allowedContentTypes = [.image]
        if p.runModal() == .OK, let u = p.url {
            s.setReferencePhoto(u, copyID: nil)
        }
    }

    @ViewBuilder
    private func refPane(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            StudioStyle.canvas
            if let ref = s.referenceFrame {
                let fit = DisplayTransform.rect(bitmap: ref.bitmapSize, in: CGRect(origin: .zero, size: size), fill: false)
                let rect = CGRect(x: size.width / 2 - (fit.width * scale) / 2 + offset.width,
                                  y: size.height / 2 - (fit.height * scale) / 2 + offset.height,
                                  width: fit.width * scale, height: fit.height * scale)
                MetalCanvasView(
                    metalImage: ref.metalImage,
                    fallbackCG: ref.image,
                    viewportSize: size,
                    imageRect: CanvasViewport.bounded(rect, in: CGRect(origin: .zero, size: size)),
                    edrEnabled: s.edrEnabled,
                    clippingWarning: false
                )
            } else if s.referenceLoadFailed {
                Label(L10n.tr("参考图加载失败，请重新选择"), systemImage: "exclamationmark.triangle")
                    .frame(width: size.width, height: size.height)
            } else if s.referencePhotoURL != nil {
                ProgressView().frame(width: size.width, height: size.height)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "photo.badge.checkmark").font(.system(size: 26))
                    Text(L10n.tr("点上方按钮或右键照片「设为参考图」，即可跨片对照色彩与影调"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).padding(.horizontal, 20)
                }.frame(width: size.width, height: size.height)
            }
            Text(L10n.tr("参考锁定"))
                .font(.system(size: 10.5, weight: .medium))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .workspaceGlassCapsule()
                .padding(8)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    @ViewBuilder
    private func curPane(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            StudioStyle.canvas
            if let cur = s.previewFrame, cur.key.photoID == s.current?.id {
                let fit = DisplayTransform.rect(bitmap: cur.bitmapSize, in: CGRect(origin: .zero, size: size), fill: false)
                let rect = CGRect(x: size.width / 2 - (fit.width * scale) / 2 + offset.width,
                                  y: size.height / 2 - (fit.height * scale) / 2 + offset.height,
                                  width: fit.width * scale, height: fit.height * scale)
                MetalCanvasView(
                    metalImage: cur.metalImage,
                    fallbackCG: cur.image,
                    viewportSize: size,
                    imageRect: CanvasViewport.bounded(rect, in: CGRect(origin: .zero, size: size)),
                    edrEnabled: s.edrEnabled,
                    clippingWarning: s.showClippingWarning
                )
            }
            Text(L10n.tr("当前正在编辑"))
                .font(.system(size: 10.5, weight: .medium))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .workspaceGlassCapsule()
                .padding(8)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}

/// 污点修复画布矢量与可交互叠加层（显示目标圈、连接线，支持点击选中、直接拖移目标或黄色采样源点）。
struct RetouchOverlay: View {
    let spots: [RetouchSpot]
    let selectedSpotID: UUID?
    var draftSpotID: UUID? = nil
    let frameSize: CGSize
    var transform: RetouchSpaceTransform? = nil
    var onSelect: ((UUID) -> Void)? = nil
    var onBeginDrag: (() -> Void)? = nil
    var onLiveUpdate: ((RetouchSpot) -> Void)? = nil
    var onEndDrag: (() -> Void)? = nil

    @State private var dragBaseSpot: RetouchSpot?
    @State private var dragStartPt: CGPoint?
    @State private var srcDragID: UUID?
    @State private var srcStartPt: CGPoint?

    private func toView(_ pt: CGPoint, preGeo: Bool) -> CGPoint {
        if preGeo, let transform { return transform.preSpaceToView(pt) }
        return pt
    }

    private func toViewRadius(_ r: Double, preGeo: Bool) -> Double {
        if preGeo, let transform { return transform.preSpaceRadiusToView(r) }
        return r
    }

    private func toStored(_ viewNorm: CGPoint, preGeo: Bool, clamp: Bool) -> CGPoint {
        if preGeo, let transform { return transform.viewToPreSpace(viewNorm, clamp: clamp) }
        guard clamp else { return viewNorm }
        return CGPoint(x: min(max(viewNorm.x, 0), 1), y: min(max(viewNorm.y, 0), 1))
    }

    private func strokePolyline(_ pts: [CGPoint]) -> Path {
        var path = Path()
        guard let first = pts.first else { return path }
        path.move(to: first)
        for pt in pts.dropFirst() { path.addLine(to: pt) }
        return path
    }

    private func drawHollowStroke(in ctx: inout GraphicsContext, line: Path, radius r: CGFloat, color: Color, edgeWidth: CGFloat, shadow: Bool = true) {
        ctx.drawLayer { layer in
            if shadow {
                layer.stroke(line, with: .color(.black.opacity(0.28)),
                             style: StrokeStyle(lineWidth: r * 2 + edgeWidth + 1.0, lineCap: .round, lineJoin: .round))
            }
            layer.stroke(line, with: .color(color),
                         style: StrokeStyle(lineWidth: r * 2 + edgeWidth, lineCap: .round, lineJoin: .round))
            layer.blendMode = .destinationOut
            layer.stroke(line, with: .color(.black),
                         style: StrokeStyle(lineWidth: max(0.5, r * 2 - edgeWidth), lineCap: .round, lineJoin: .round))
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                let se = min(size.width, size.height)
                for spot in spots where spot.enabled {
                    let isDraft = spot.id == draftSpotID
                    let isSel = spot.id == selectedSpotID
                    let r = max(4, CGFloat(toViewRadius(spot.radius, preGeo: spot.preGeometrySpace)) * se)
                    let viewPts = spot.points.compactMap { pair -> CGPoint? in
                        guard pair.count >= 2 else { return nil }
                        let vp = toView(CGPoint(x: pair[0], y: pair[1]), preGeo: spot.preGeometrySpace)
                        return CGPoint(x: vp.x * size.width, y: (1 - vp.y) * size.height)
                    }
                    guard let firstPt = viewPts.first else { continue }

                    if isDraft {
                        // 涂抹过程中仅以整体图层 0.28 透明度平铺预览范围（来回涂抹不会叠加变不透明）并画单层最外框
                        ctx.drawLayer { layer in
                            layer.opacity = 0.28
                            if viewPts.count == 1 {
                                layer.fill(Path(ellipseIn: CGRect(x: firstPt.x - r, y: firstPt.y - r, width: r * 2, height: r * 2)),
                                           with: .color(WorkspaceTokens.accent))
                            } else {
                                layer.stroke(strokePolyline(viewPts), with: .color(WorkspaceTokens.accent),
                                             style: StrokeStyle(lineWidth: r * 2, lineCap: .round, lineJoin: .round))
                            }
                        }
                        if viewPts.count == 1 {
                            let circle = Path(ellipseIn: CGRect(x: firstPt.x - r, y: firstPt.y - r, width: r * 2, height: r * 2))
                            ctx.stroke(circle, with: .color(.white.opacity(0.90)), lineWidth: 1.4)
                        } else {
                            drawHollowStroke(in: &ctx, line: strokePolyline(viewPts), radius: r,
                                             color: .white.opacity(0.90), edgeWidth: 1.4, shadow: false)
                            if let tip = viewPts.last {
                                let tipRing = Path(ellipseIn: CGRect(x: tip.x - r, y: tip.y - r, width: r * 2, height: r * 2))
                                ctx.stroke(tipRing, with: .color(.white.opacity(0.55)), style: StrokeStyle(lineWidth: 0.9, dash: [3, 3]))
                            }
                        }
                        continue
                    }

                    let strokeColor: Color = isSel ? WorkspaceTokens.accent : .white.opacity(0.68)
                    let edgeWidth: CGFloat = isSel ? 1.5 : 1.0
                    if viewPts.count == 1 {
                        let circle = Path(ellipseIn: CGRect(x: firstPt.x - r, y: firstPt.y - r, width: r * 2, height: r * 2))
                        ctx.stroke(circle, with: .color(.black.opacity(0.28)), lineWidth: edgeWidth + 1.0)
                        ctx.stroke(circle, with: .color(strokeColor), lineWidth: edgeWidth)
                    } else {
                        drawHollowStroke(in: &ctx, line: strokePolyline(viewPts), radius: r,
                                         color: strokeColor, edgeWidth: edgeWidth)
                    }

                    if let sx = spot.sourceX, let sy = spot.sourceY, isSel {
                        let sv = toView(CGPoint(x: sx, y: sy), preGeo: spot.preGeometrySpace)
                        let srcPt = CGPoint(x: sv.x * size.width, y: (1 - sv.y) * size.height)
                        var link = Path()
                        link.move(to: srcPt)
                        link.addLine(to: firstPt)
                        ctx.stroke(link, with: .color(.yellow.opacity(0.85)),
                                   style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                        if viewPts.count == 1 {
                            let srcRing = Path(ellipseIn: CGRect(x: srcPt.x - r, y: srcPt.y - r, width: r * 2, height: r * 2))
                            ctx.stroke(srcRing, with: .color(.yellow), lineWidth: 1.4)
                        } else {
                            let shifted = strokePolyline(viewPts).applying(CGAffineTransform(translationX: srcPt.x - firstPt.x, y: srcPt.y - firstPt.y))
                            drawHollowStroke(in: &ctx, line: shifted, radius: r,
                                             color: .yellow.opacity(0.85), edgeWidth: 1.4, shadow: false)
                        }
                    }
                }
            }
            .frame(width: frameSize.width, height: frameSize.height)
            .allowsHitTesting(false)

            // 未选中污点仅保留紧凑中心小圆点供单击选中（不挂拖动避免附近补画误抢手势）；
            // 已选中污点提供中心拖动柄与黄色源点拖动柄，统一使用外层坐标系保证坐标零漂移。
            ForEach(spots.filter { $0.enabled && !$0.points.isEmpty && $0.id != draftSpotID }) { spot in
                let isSel = spot.id == selectedSpotID
                let firstViewNorm = toView(CGPoint(x: spot.points[0][0], y: spot.points[0][1]), preGeo: spot.preGeometrySpace)
                let firstPt = CGPoint(x: firstViewNorm.x * frameSize.width,
                                      y: (1 - firstViewNorm.y) * frameSize.height)

                if isSel {
                    Circle()
                        .fill(Color.white.opacity(0.001))
                        .overlay {
                            Circle()
                                .fill(WorkspaceTokens.accent)
                                .frame(width: 10, height: 10)
                                .overlay(Circle().stroke(.white, lineWidth: 1.3))
                        }
                        .frame(width: 18, height: 18)
                        .position(firstPt)
                        .gesture(
                            DragGesture(minimumDistance: 2, coordinateSpace: .named("retouchOverlay"))
                                .onChanged { v in
                                    guard onLiveUpdate != nil else { return }
                                    if dragBaseSpot == nil || dragStartPt != v.startLocation {
                                        dragStartPt = v.startLocation
                                        dragBaseSpot = spot
                                        onSelect?(spot.id)
                                        onBeginDrag?()
                                    }
                                    guard let base = dragBaseSpot else { return }
                                    let startView = CGPoint(x: v.startLocation.x / max(frameSize.width, 1),
                                                            y: 1 - v.startLocation.y / max(frameSize.height, 1))
                                    let curView = CGPoint(x: v.location.x / max(frameSize.width, 1),
                                                          y: 1 - v.location.y / max(frameSize.height, 1))
                                    let p0 = toStored(startView, preGeo: base.preGeometrySpace, clamp: false)
                                    let p1 = toStored(curView, preGeo: base.preGeometrySpace, clamp: false)
                                    let dnx = Double(p1.x - p0.x)
                                    let dny = Double(p1.y - p0.y)
                                    var next = base
                                    next.points = base.points.map { pair in
                                        [min(max(pair[0] + dnx, 0), 1), min(max(pair[1] + dny, 0), 1)]
                                    }
                                    onLiveUpdate?(next)
                                }
                                .onEnded { _ in
                                    dragBaseSpot = nil
                                    dragStartPt = nil
                                    onEndDrag?()
                                }
                        )
                } else {
                    Circle()
                        .fill(Color.white.opacity(0.001))
                        .overlay {
                            Circle()
                                .fill(.white.opacity(0.72))
                                .frame(width: 8, height: 8)
                                .overlay(Circle().stroke(.black.opacity(0.45), lineWidth: 1.0))
                        }
                        .frame(width: 14, height: 14)
                        .position(firstPt)
                        .onTapGesture {
                            onSelect?(spot.id)
                        }
                }

                if isSel, let sx = spot.sourceX, let sy = spot.sourceY {
                    let sv = toView(CGPoint(x: sx, y: sy), preGeo: spot.preGeometrySpace)
                    let srcPt = CGPoint(x: sv.x * frameSize.width,
                                        y: (1 - sv.y) * frameSize.height)
                    Circle()
                        .fill(Color.white.opacity(0.001))
                        .overlay {
                            Circle()
                                .fill(Color.yellow.opacity(0.24))
                                .overlay(Circle().stroke(.yellow, lineWidth: 1.4))
                                .frame(width: 14, height: 14)
                        }
                        .frame(width: 20, height: 20)
                        .position(srcPt)
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .named("retouchOverlay"))
                                .onChanged { v in
                                    guard onLiveUpdate != nil else { return }
                                    if srcDragID != spot.id || srcStartPt != v.startLocation {
                                        srcDragID = spot.id
                                        srcStartPt = v.startLocation
                                        onBeginDrag?()
                                    }
                                    let curView = CGPoint(x: v.location.x / max(frameSize.width, 1),
                                                          y: 1 - v.location.y / max(frameSize.height, 1))
                                    let stored = toStored(curView, preGeo: spot.preGeometrySpace, clamp: true)
                                    var next = spot
                                    next.sourceX = Double(stored.x)
                                    next.sourceY = Double(stored.y)
                                    onLiveUpdate?(next)
                                }
                                .onEnded { _ in
                                    srcDragID = nil
                                    srcStartPt = nil
                                    onEndDrag?()
                                }
                        )
                }
            }
        }
        .coordinateSpace(name: "retouchOverlay")
        .frame(width: frameSize.width, height: frameSize.height)
        .clipped()
    }
}
