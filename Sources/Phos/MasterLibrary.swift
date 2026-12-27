import SwiftUI
import AppKit

struct MasterCollection: Decodable, Identifiable, Sendable {
    struct Work: Decodable, Identifiable, Sendable {
        let id: Int
        let title, date, technique, license: String
        let source: URL
    }
    let id, name: String
    let works: [Work]
    static var directory: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Models/PhotoMasters")
    }
    static func load(at directory: URL) throws -> [Self] {
        let data = try Data(contentsOf: directory.appendingPathComponent("catalog.json"))
        let result = try JSONDecoder().decode([Self].self, from: data)
        var ids = Set<Int>()
        guard !result.isEmpty, result.allSatisfy({ artist in
            artist.works.count >= 3 && artist.works.allSatisfy { work in
                work.license == "CC0" && work.source.scheme == "https" && work.source.host == "clevelandart.org" && ids.insert(work.id).inserted
            }
        }) else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }
    static func image(_ work: Work, in directory: URL = directory) -> URL {
        directory.appendingPathComponent(String(work.id) + ".jpg")
    }
}

struct MasterLibraryPane: View {
    typealias Model = ColorMatchEngine.LearnedStyle
    private static let artists = (try? MasterCollection.load(at: MasterCollection.directory)) ?? []
    @State private var open = false
    @State private var artistID = "Atget"
    @State private var custom = false
    @State private var browse = false
    @State private var trained: Model?
    @State private var failed = false
    @AppStorage("phos.masterLibrary.picks.v1") private var picks = ""
    let select: (Model) -> Void

    private var artist: MasterCollection? { Self.artists.first { $0.id == artistID } }
    private var favorites: [MasterCollection.Work] {
        let ids = Set(picks.split(separator: ",").compactMap { Int($0) })
        return Self.artists.flatMap(\.works).filter { ids.contains($0.id) }
    }
    private var samples: [MasterCollection.Work] { custom ? favorites : artist?.works ?? [] }
    private var key: String {
        guard open else { return "" }
        return custom ? "mix-" + picks : artistID
    }

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 8) {
                if Self.artists.isEmpty {
                    Text(L10n.tr("馆藏资源不可用"))
                } else {
                    WorkspaceGlassSegmentedControl(selection: $custom, options: [false, true]) { isCustom in
                        Text(isCustom ? (L10n.tr("我的选集") + " · " + String(favorites.count)) : L10n.tr("摄影师"))
                    }
                    .controlSize(.small)
                    if !custom {
                        Picker("", selection: $artistID) {
                            ForEach(Self.artists) { Text($0.name + " · " + String($0.works.count)).tag($0.id) }
                        }.labelsHidden().controlSize(.small)
                    }
                    if samples.count < 3 {
                        Text(L10n.tr("在摄影师作品下点星标，选满三张后自动学习。"))
                            .fixedSize(horizontal: false, vertical: true)
                    } else if failed {
                        Text(L10n.tr("无法读取馆藏样本，请检查安装包")).foregroundStyle(.secondary)
                    } else if let model = trained, model.members == samples.map({ MasterCollection.image($0) }) {
                        summary(model)
                    } else {
                        HStack { ProgressView().controlSize(.mini); Text(L10n.tr("正在本机学习影调…")) }
                    }
                    if !samples.isEmpty {
                        DisclosureGroup(L10n.tr("查看作品与来源"), isExpanded: $browse) {
                            ForEach(samples) { work in row(work) }
                        }
                    }
                    Text(L10n.tr("克利夫兰艺术博物馆 · CC0 · 仅学习本组选片的色彩与明暗"))
                        .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.top, 6).font(.system(size: 11))
        } label: {
            Label(L10n.tr("摄影大师风格库"), systemImage: "books.vertical")
                .font(.system(size: 12, weight: .semibold))
        }
        .task(id: key) {
            trained = nil
            failed = false
            guard open, samples.count >= 3 else { return }
            let files = samples.map { MasterCollection.image($0) }
            let name = custom ? L10n.tr("我的选集") : artist?.name ?? ""
            do {
                let job = Task.detached(priority: .userInitiated) {
                    try ColorMatchEngine.trainStyle(name: name, images: files)
                }
                let value = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                try Task.checkCancellation()
                trained = value
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private func summary(_ model: Model) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                ForEach(model.palette.indices, id: \.self) { i in
                    let rgb = model.palette[i]
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color(red: rgb[0], green: rgb[1], blue: rgb[2])).frame(height: 18)
                }
            }
            let span = model.lightness[5] - model.lightness[1]
            let contrast = span > 0.58 ? "强对比" : span < 0.32 ? "柔和对比" : "中等对比"
            let temperature = model.warmth > 0.015 ? "偏暖" : model.warmth < -0.015 ? "偏冷" : "中性"
            Text(L10n.tr(contrast) + " · " + L10n.tr(temperature) + " · L50 " + String(format:"%.0f",model.lightness[3]*100))
                .help(L10n.tr("L50 为样本亮度中位数，范围 0–100"))
            Button {
                open = false
                select(model)
            } label: {
                Label(L10n.tr("预览学习结果"), systemImage: "wand.and.stars").frame(maxWidth: .infinity)
            }.buttonStyle(WorkspaceButtonStyle(prominent: true)).controlSize(.small)
        }
    }

    private func row(_ work: MasterCollection.Work) -> some View {
        let starred = favorites.contains { $0.id == work.id }
        return HStack(spacing: 8) {
            MasterWorkThumb(url: MasterCollection.image(work))
                .frame(width: 65, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Link(work.title, destination: work.source).lineLimit(2)
                Text(work.date + " · " + work.technique).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Button {
                var ids = Set(favorites.map(\.id))
                if starred { ids.remove(work.id) } else { ids.insert(work.id) }
                picks = ids.sorted().map { String($0) }.joined(separator: ",")
            } label: {
                Image(systemName: starred ? "star.fill" : "star")
                    .foregroundStyle(starred ? WorkspaceTokens.accent : WorkspaceTokens.secondaryText)
            }.buttonStyle(WorkspacePlainButtonStyle())
            .help(L10n.tr(starred ? "从选集移除" : "加入我的选集"))
            .accessibilityLabel(L10n.tr(starred ? "从选集移除" : "加入我的选集"))
        }.padding(.vertical, 3)
    }
}

private struct MasterWorkThumb: View {
    let url: URL
    @State private var image: NSImage? = nil
    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .overlay(Image(systemName: "photo").font(.system(size: 12)).foregroundStyle(.tertiary))
            }
        }
        .task(id: url) {
            let loaded = await Task.detached(priority: .utility) {
                NSImage(contentsOf: url)
            }.value
            if !Task.isCancelled { image = loaded }
        }
    }
}
