import SwiftUI
import ImageIO
import UniformTypeIdentifiers

struct InspirationCredit: Identifiable, Sendable {
    let id: UUID
    let title: String
    let creator: String
    let license: String
    let source: URL
    let terms: URL
}

struct InspirationImage: Identifiable, Sendable {
    let credit: InspirationCredit
    let image: CGImage
    var id: UUID { credit.id }

    // Only the selected reference enters the file-based matching pipeline.
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Phos-Inspiration-" + UUID().uuidString, isDirectory: true)

    func referenceFile() throws -> URL {
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = Self.directory.appendingPathComponent(id.uuidString + ".jpg")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw URLError(.cannotCreateFile) }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw URLError(.cannotWriteToFile) }
        try (data as Data).write(to: url, options: .atomic)
        return url
    }
}

enum InspirationService {
    private struct Response: Decodable {
        struct Item: Decodable {
            let id, title, creator, license, license_version, license_url, foreign_landing_url: String?
            let mature: Bool?
        }
        let results: [Item]
    }

    enum Failure: Error { case limited, unavailable, invalid }
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 3
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 22
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static func searchURL(_ query: String) throws -> URL {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, q.count <= 120 else { throw Failure.invalid }
        var parts = URLComponents(string: "https://api.openverse.org/v1/images/")!
        parts.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "page_size", value: "9"),
                            URLQueryItem(name: "mature", value: "false"), URLQueryItem(name: "license", value: "by,by-sa,cc0,pdm")]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw Failure.invalid }
        return url
    }

    private static func read(_ url: URL, image: Bool) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: 14)
        req.setValue("PhosPhotoEditor/5.0 (https://zenodeng.com/)", forHTTPHeaderField: "User-Agent")
        req.setValue(image ? "*/*" : "application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalid }
        defer { bytes.task.cancel() }
        if http.statusCode == 429 { throw Failure.limited }
        let limit = image ? 4_194_304 : 1_048_576
        guard http.statusCode == 200, http.expectedContentLength <= limit,
              http.mimeType?.hasPrefix(image ? "image/" : "application/json") == true else { throw Failure.unavailable }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw Failure.invalid }
            data.append(byte)
        }
        return data
    }

    static func decode(_ data: Data) throws -> [InspirationCredit] {
        let entries = try JSONDecoder().decode(Response.self, from: data).results
        var seen = Set<UUID>()
        func link(_ raw: String?) -> URL? {
            guard let raw, let url = URL(string: raw), url.scheme == "https", url.host != nil,
                  url.user == nil, url.password == nil else { return nil }
            return url
        }
        return entries.compactMap { item in
            guard item.mature == false, let id = UUID(uuidString: item.id ?? ""),
                  let source = link(item.foreign_landing_url), let terms = link(item.license_url),
                  terms.host == "creativecommons.org", let kind = item.license,
                  ["by","by-sa","cc0","pdm"].contains(kind), seen.insert(id).inserted else { return nil }
            let license = (kind.hasPrefix("by") ? "CC " : "") + kind.uppercased() + " " + (item.license_version ?? "")
            let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return InspirationCredit(id: id, title: title.isEmpty ? "Openverse" : String(title.prefix(160)),
                                     creator: String((item.creator ?? "").prefix(90)), license: license, source: source, terms: terms)
        }.prefix(9).map { $0 }
    }

    static func search(_ query: String) async throws -> [InspirationCredit] {
        try decode(await read(searchURL(query), image: false))
    }

    static func thumbnail(_ credit: InspirationCredit) async throws -> InspirationImage {
        let url = URL(string: "https://api.openverse.org/v1/images/\(credit.id.uuidString.lowercased())/thumb/")!
        let data = try await read(url, image: true)
        try Task.checkCancellation()
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              (32...12000).contains(w), (32...12000).contains(h), w*h <= 32_000_000,
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1000,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw Failure.invalid }
        return InspirationImage(credit: credit, image: cg)
    }
}

@MainActor final class InspirationSearch: ObservableObject {
    @Published var query = ""
    @Published var open = false
    @Published private(set) var busy = false
    @Published private(set) var images: [InspirationImage] = []
    @Published var message = ""
    private var task: Task<Void, Never>?
    func stop() {
        task?.cancel()
        task = nil
        busy = false
    }
    func search(_ text: String) {
        stop()
        query = text
        images = []
        message = ""
        busy = true
        task = Task {
            guard !Task.isCancelled else { return }
            defer { if !Task.isCancelled { busy = false } }
            do {
                let items = try await InspirationService.search(text)
                try Task.checkCancellation()
                if items.isEmpty { message = "没有可用图片，试试英文关键词"; return }
                for start in stride(from: 0, to: items.count, by: 3) {
                    try Task.checkCancellation()
                    let group = items[start..<min(items.count, start + 3)]
                    let loaded = await withTaskGroup(of: InspirationImage?.self) { tasks in
                        for credit in group { tasks.addTask { try? await InspirationService.thumbnail(credit) } }
                        var results = [UUID: InspirationImage]()
                        for await image in tasks { if let image { results[image.id] = image } }
                        return group.compactMap { results[$0.id] }
                    }
                    try Task.checkCancellation()
                    images += loaded
                }
                if images.isEmpty { message = "预览图加载失败，请稍后重试" }
            } catch {
                guard !Task.isCancelled else { return }
                message = (error as? InspirationService.Failure) == .limited ? "搜索过于频繁，请稍后再试" : "无法连接 Openverse，请检查网络后重试"
            }
        }
    }
}

struct InspirationBrowser: View {
    @ObservedObject var search: InspirationSearch
    let selected: UUID?
    let expanded: Bool
    let choose: (URL, InspirationCredit) -> Void
    @FocusState private var editing: Bool

    var body: some View {
        DisclosureGroup(isExpanded: $search.open) {
            VStack(alignment: .leading, spacing: 7) {
                controls
                Text(L10n.tr("仅向 Openverse 发送关键词和预览请求，照片在本机分析。"))
                    .foregroundStyle(.secondary).font(.system(size: 10))
                    .fixedSize(horizontal: false, vertical: true)
                if !search.message.isEmpty {
                    Text(L10n.tr(search.message)).foregroundStyle(.secondary).font(.caption)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 6) {
                    ForEach(search.images) { item in
                        tile(item)
                    }
                }
            }.padding(.top, 5)
        } label: {
            Label(L10n.tr("联网搜索参考图"), systemImage: "globe")
                .font(.system(size: 12, weight: .semibold))
        }
        .onChange(of: search.open) { _, open in
            if open { editing = true } else { search.stop() }
        }
        .onDisappear { search.stop() }
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 5) {
            TextField(L10n.tr("摄影师、场景或色调"), text: $search.query)
                .textFieldStyle(WorkspaceTextFieldStyle())
                .focused($editing)
                .onChange(of: search.query) { _, value in
                    if value.count > 120 { search.query = String(value.prefix(120)) }
                }
                .onSubmit { submit(search.query) }
            if search.busy {
                ProgressView().controlSize(.mini)
                Button(L10n.tr("停止")) { search.stop() }
            } else {
                Button(L10n.tr("搜索")) { submit(search.query) }
                    .disabled(!canSubmit)
            }
        }
        .controlSize(.small)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: expanded || !L10n.isEnglish ? 4 : 2), spacing: 4) {
            ForEach(["东京夜景", "雾林", "黑白街拍", "胶片人像"], id: \.self) { keyword in
                Button(L10n.tr(keyword)) { submit(keyword) }
                    .controlSize(.mini)
            }
        }
    }

    private func select(_ item: InspirationImage) {
        do {
            let file = try item.referenceFile()
            search.open = false
            choose(file, item.credit)
        } catch {
            search.message = "无法保存临时参考图，请检查磁盘空间"
        }
    }

    private func tile(_ item: InspirationImage) -> some View {
        let outline: Color = selected == item.credit.id ? WorkspaceTokens.accent : Color.clear
        let height: CGFloat = expanded ? 108 : 65
        let thumb = Image(decorative: item.image, scale: 1).resizable().scaledToFill()
        let shape = RoundedRectangle(cornerRadius: 6)
        let preview = Color.clear.frame(height: height)
            .overlay(thumb).clipShape(shape).overlay(shape.strokeBorder(outline, lineWidth: 2))
        return VStack(alignment: .leading, spacing: 3) {
            Button(action: { select(item) }) { preview.contentShape(Rectangle()) }
            .buttonStyle(WorkspacePlainButtonStyle())
            .accessibilityLabel(L10n.tr("预览风格") + " " + item.credit.title)
            .help(item.credit.title + " · " + item.credit.creator + " · " + item.credit.license)
            Link(item.credit.creator.isEmpty ? item.credit.title : item.credit.creator, destination: item.credit.source)
                .font(.system(size: 10)).lineLimit(1)
            Link(item.credit.license, destination: item.credit.terms)
                .font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var canSubmit: Bool {
        let q = search.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !q.isEmpty && q.count <= 120
    }

    private func submit(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, q.count <= 120, !search.busy else { return }
        editing = false
        let terms = ["东京夜景": "Tokyo night", "雾林": "misty forest", "黑白街拍": "black and white street photography",
                     "胶片人像": "film portrait", "夜景": "city night", "日落": "sunset", "雪山": "snow mountains"]
        search.search(terms[q] ?? q)
    }
}

struct ReferenceToneSummary: View {
    let result: ColorMatchResult
    var body: some View {
        if let tone = result.referenceTone {
            let light = tone.median < 0.4 ? "低调" : tone.median > 0.7 ? "高调" : "中间调"
            let contrast = tone.spread > 0.58 ? "强对比" : tone.spread < 0.32 ? "柔和对比" : "中等对比"
            let color = tone.chroma < 0.012 ? "近黑白" : tone.chroma < 0.05 ? "低彩度" : "鲜明色彩"
            let temperature = tone.warmth > 0.015 ? "偏暖" : tone.warmth < -0.015 ? "偏冷" : "中性"
            Text([light, contrast, color, temperature].map { L10n.tr($0) }.joined(separator: " · "))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .help(L10n.tr("根据参考图的亮度分布、彩度和中间调冷暖估算"))
        }
    }
}
