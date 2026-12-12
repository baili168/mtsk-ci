import Foundation

/// 已安装主题的磁盘目录：`Application Support/Themes/<id>/theme.json`（以后还会放图片和字体）。
///
/// 安装先写到同目录下的隐藏临时文件夹，再整体换上去，中途失败不会留下半个主题。
struct ThemeLibrary: Sendable {
    let directory: URL

    static let standard = ThemeLibrary(
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Themes", isDirectory: true)
    )

    struct Entry: Identifiable, Equatable, Sendable {
        let id: String
        /// 解析成功时的信息；失败时为 nil，`issues` 说明原因。
        let summary: ThemeManifest.Summary?
        let issues: [ThemeManifest.Issue]
        var title: String { summary?.name ?? id }
        var isUsable: Bool { summary != nil }
    }

    struct Snapshot: Sendable {
        let entries: [Entry]
        let themes: [String: AppTheme]
    }

    func folder(for id: String) -> URL {
        directory.appendingPathComponent(id, isDirectory: true)
    }

    /// 列出所有已安装主题（含解析失败的，方便在设置里提示）。目录名就是主题 id。
    func entries() -> [Entry] {
        snapshot().entries
    }

    /// 元数据和预览主题共用一次解析，调用方可在后台读取后整体发布。
    func snapshot() -> Snapshot {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        var themes: [String: AppTheme] = [:]
        let entries = folders
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map { folder -> Entry in
                let id = folder.lastPathComponent
                do {
                    let loaded = try load(id: id)
                    themes[id] = loaded.theme
                    return Entry(id: id, summary: loaded.summary, issues: [])
                } catch let error as ThemeManifest.LoadError {
                    return Entry(id: id, summary: nil, issues: error.issues)
                } catch {
                    return Entry(id: id, summary: nil,
                                 issues: [.init(path: ThemeManifest.fileName, message: error.localizedDescription)])
                }
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return Snapshot(entries: entries, themes: themes)
    }

    func load(id: String) throws -> (summary: ThemeManifest.Summary, theme: AppTheme) {
        guard ThemeManifest.isValidID(id) else {
            throw ThemeManifest.LoadError.invalid([.init(path: "id", message: "目录名 \(id) 不是合法的主题 id")])
        }
        let url = folder(for: id).appendingPathComponent(ThemeManifest.fileName)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ThemeManifest.LoadError.invalid([.init(path: ThemeManifest.fileName, message: "读不到文件")])
        }
        let result = try ThemeManifest.parse(data)
        guard result.summary.id == id else {
            throw ThemeManifest.LoadError.invalid([
                .init(path: "id", message: "清单里的 id（\(result.summary.id)）和所在目录名（\(id)）不一致")
            ])
        }
        return result
    }

    // MARK: - 安装 / 删除

    func contains(id: String) -> Bool {
        FileManager.default.fileExists(atPath: folder(for: id).appendingPathComponent(ThemeManifest.fileName).path)
    }

    /// 安装（或替换）一个已校验的主题包。
    @discardableResult
    func install(_ candidate: ThemePackage.Candidate) throws -> URL {
        let fileManager = FileManager.default
        let id = candidate.summary.id
        guard ThemeManifest.isValidID(id) else {
            throw ThemeManifest.LoadError.invalid([.init(path: "id", message: "不是合法的主题 id")])
        }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appendingPathComponent(".installing-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
        do {
            try candidate.manifestData.write(to: staging.appendingPathComponent(ThemeManifest.fileName), options: .atomic)
            let destination = folder(for: id)
            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: staging)
            } else {
                try fileManager.moveItem(at: staging, to: destination)
            }
            return destination
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    /// 删除一个已安装的主题目录。`id` 就是目录名：解析失败的主题目录名可能不是合法 id（例如手动拷进来的
    /// 「My Theme」），也要能删，否则它会一直挂在设置里删不掉。只允许删 Themes 下的直接子目录。
    func remove(id: String) throws {
        guard !id.isEmpty, !id.hasPrefix("."), !id.contains("/"), !id.contains("\\"), id != ".." else { return }
        let url = folder(for: id)
        guard url.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}
