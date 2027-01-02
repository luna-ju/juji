import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 分享

struct ShareFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - ZIP（stored 无压缩，零第三方依赖）
// 备份/全量导出共用。图片本身已是 JPEG，stored 几乎不亏体积，
// 且格式简单可控；恢复只认本 App 写出的 stored 包，校验不过不替换数据。

enum ZipArchive {
    struct Entry {
        let path: String
        let data: Data
    }

    enum ZipError: LocalizedError {
        case notZip, unsupportedCompression(String), corrupt(String), unsafePath(String)
        var errorDescription: String? {
            switch self {
            case .notZip: return "这不是橘记的备份文件（找不到 zip 目录）。"
            case .unsupportedCompression(let p): return "备份里的 \(p) 用了橘记不支持的压缩方式，无法恢复。"
            case .corrupt(let p): return "备份文件损坏（\(p) 校验不过），没有恢复，现有数据未动。"
            case .unsafePath(let p): return "备份里有不安全的路径（\(p)），已拒绝恢复。"
            }
        }
    }

    static func write(entries: [Entry]) -> Data {
        var out = Data()
        var central = Data()
        for entry in entries {
            let name = Data(entry.path.utf8)
            let crc = crc32(entry.data)
            let offset = UInt32(out.count)
            out.appendLE(UInt32(0x04034b50))       // local file header
            out.appendLE(UInt16(20))               // version needed
            out.appendLE(UInt16(0x0800))           // UTF-8 文件名标志
            out.appendLE(UInt16(0))                // stored
            out.appendLE(UInt16(0)); out.appendLE(UInt16(0)) // 时间/日期
            out.appendLE(crc)
            out.appendLE(UInt32(entry.data.count))
            out.appendLE(UInt32(entry.data.count))
            out.appendLE(UInt16(name.count))
            out.appendLE(UInt16(0))                // extra 长度
            out.append(name)
            out.append(entry.data)

            central.appendLE(UInt32(0x02014b50))   // central directory
            central.appendLE(UInt16(20)); central.appendLE(UInt16(20))
            central.appendLE(UInt16(0x0800))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0)); central.appendLE(UInt16(0))
            central.appendLE(crc)
            central.appendLE(UInt32(entry.data.count))
            central.appendLE(UInt32(entry.data.count))
            central.appendLE(UInt16(name.count))
            central.appendLE(UInt16(0)); central.appendLE(UInt16(0)); central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt32(0))
            central.appendLE(offset)
            central.append(name)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        out.appendLE(UInt32(0x06054b50))           // end of central directory
        out.appendLE(UInt16(0)); out.appendLE(UInt16(0))
        out.appendLE(UInt16(entries.count)); out.appendLE(UInt16(entries.count))
        out.appendLE(UInt32(central.count))
        out.appendLE(centralOffset)
        out.appendLE(UInt16(0))
        return out
    }

    static func read(_ data: Data) throws -> [Entry] {
        let bytes = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func u32(_ i: Int) -> Int {
            Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 24
        }
        // 从尾部找 EOCD
        guard bytes.count >= 22 else { throw ZipError.notZip }
        var eocd = -1
        var i = bytes.count - 22
        while i >= 0 {
            if u32(i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notZip }
        let count = u16(eocd + 10)
        var cursor = u32(eocd + 16)
        var entries: [Entry] = []
        for _ in 0..<count {
            guard cursor + 46 <= bytes.count, u32(cursor) == 0x02014b50 else {
                throw ZipError.corrupt("目录")
            }
            let method = u16(cursor + 10)
            let crc = u32(cursor + 16)
            let size = u32(cursor + 24)
            let nameLen = u16(cursor + 28)
            let extraLen = u16(cursor + 30)
            let commentLen = u16(cursor + 32)
            let localOffset = u32(cursor + 42)
            guard cursor + 46 + nameLen <= bytes.count else { throw ZipError.corrupt("目录") }
            let name = String(decoding: bytes[(cursor + 46)..<(cursor + 46 + nameLen)], as: UTF8.self)
            guard !name.contains(".."), !name.hasPrefix("/"), !name.contains("\\"),
                  !name.contains(":"), !name.contains("\0"), !name.isEmpty,
                  !entries.contains(where: { $0.path == name }) else { throw ZipError.unsafePath(name) }
            guard method == 0 else { throw ZipError.unsupportedCompression(name) }
            // local header
            guard localOffset + 30 <= bytes.count, u32(localOffset) == 0x04034b50 else {
                throw ZipError.corrupt(name)
            }
            let localNameLen = u16(localOffset + 26)
            let localExtraLen = u16(localOffset + 28)
            let dataStart = localOffset + 30 + localNameLen + localExtraLen
            guard dataStart + size <= bytes.count else { throw ZipError.corrupt(name) }
            let payload = Data(bytes[dataStart..<(dataStart + size)])
            guard Int(crc32(payload)) == crc else { throw ZipError.corrupt(name) }
            entries.append(Entry(path: name, data: payload))
            cursor += 46 + nameLen + extraLen + commentLen
        }
        return entries
    }

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        append(UInt8(value & 0xFF)); append(UInt8(value >> 8))
    }
    mutating func appendLE(_ value: UInt32) {
        append(UInt8(value & 0xFF)); append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF)); append(UInt8(value >> 24))
    }
}

// MARK: - Markdown 导出

enum MarkdownExporter {
    /// 单篇 Markdown。图片用相对路径 images/<noteID>/<文件名> 引用：
    /// 全量导出 zip 里图片按此路径打包，解压后引用有效；
    /// 单篇 .md 不带图片文件，文末会注明。
    static func markdown(for note: Note, tags: [Tag]) -> String {
        var lines: [String] = []
        lines.append("# \(note.displayTitle)")
        lines.append("")
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        var meta = "创建于 \(f.string(from: note.createdAt)) · 更新于 \(f.string(from: note.updatedAt))"
        if note.isDiary {
            let d = DateFormatter(); d.locale = Locale(identifier: "zh_CN"); d.dateFormat = "yyyy-MM-dd"
            meta += " · 日记 \(d.string(from: note.diaryDate ?? note.createdAt))"
        }
        let tagNames = note.tagIDs.compactMap { id in tags.first { $0.id == id }?.name }
        if !tagNames.isEmpty { meta += " · 标签：\(tagNames.joined(separator: "、"))" }
        lines.append("> \(meta)")
        lines.append("")
        if !note.body.isEmpty {
            lines.append(note.body)
            lines.append("")
        }
        if !note.todos.isEmpty {
            lines.append("## 待办")
            lines.append("")
            for todo in note.todos {
                lines.append("- [\(todo.isDone ? "x" : " ")] \(todo.text)")
            }
            lines.append("")
        }
        if !note.imageNames.isEmpty {
            lines.append("## 图片")
            lines.append("")
            for name in note.imageNames {
                lines.append("![](images/\(note.id.uuidString)/\(name))")
                lines.append("")
            }
            lines.append("<!-- 图片为相对路径引用；全量导出 zip 内含 images 文件夹，单篇 .md 不带图片文件 -->")
        }
        return lines.joined(separator: "\n")
    }

    static func fileName(for note: Note) -> String {
        let raw = note.displayTitle
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = raw.components(separatedBy: illegal).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        return (cleaned.isEmpty ? "无标题笔记" : String(cleaned.prefix(40))) + ".md"
    }
}

// MARK: - 备份包

struct BackupManifest: Codable {
    var app: String = "juji"
    var formatVersion: Int = 1
    var createdAt: Date
    var includesPrivate: Bool
    var noteCount: Int
    var imageCount: Int
}

enum BackupPackage {
    static func read(from url: URL) throws -> [ZipArchive.Entry] {
        let entries = try ZipArchive.read(Data(contentsOf: url))
        let byPath = Dictionary(uniqueKeysWithValues: entries.map { ($0.path, $0.data) })
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let raw = byPath["manifest.json"],
              let manifest = try? decoder.decode(BackupManifest.self, from: raw),
              manifest.app == "juji", (1...3).contains(manifest.formatVersion),
              let notesData = byPath["notes.json"],
              let library = try? decoder.decode(NoteLibrary.self, from: notesData),
              Set(library.notes.map(\.id)).count == library.notes.count else {
            throw ZipArchive.ZipError.corrupt("manifest.json / notes.json")
        }
        for note in library.notes {
            guard note.imageNames.allSatisfy({ !$0.isEmpty && !$0.contains("/") && !$0.contains("\\") && !$0.contains("..") && !$0.contains(":") }) else {
                throw ZipArchive.ZipError.corrupt("图片引用")
            }
            for name in note.imageNames where byPath["images/\(note.id.uuidString)/\(name)"] == nil {
                throw ZipArchive.ZipError.corrupt("笔记引用的图片缺失：\(name)")
            }
        }
        if let stats = byPath["stats.json"] { _ = try decoder.decode(StatsFile.self, from: stats) }
        if let data = byPath[MediaFile.filename] {
            let media = try decoder.decode(MediaLibrary.self, from: data)
            guard media.isValid, Set(library.notes.map(\.id)).isDisjoint(with: Set(media.records.map(\.id))) else {
                throw ZipArchive.ZipError.corrupt("media.json")
            }
            for record in media.records {
                for name in record.imageNames where byPath["images/\(record.id.uuidString)/\(name)"] == nil {
                    throw ZipArchive.ZipError.corrupt("书影封面缺失")
                }
            }
        } else if manifest.formatVersion >= 3 { throw ZipArchive.ZipError.corrupt("media.json 缺失") }
        if manifest.includesPrivate && byPath["private.json.enc"] == nil {
            throw ZipArchive.ZipError.corrupt("private.json.enc 缺失")
        }
        if manifest.includesPrivate, let encrypted = byPath["private.json.enc"] {
            try PrivateVault.validateNotesEnvelope(encrypted)
        }
        return entries
    }
}

// MARK: - NoteStore 导出 / 备份 / 恢复

extension NoteStore {
    private func tempFileURL(_ name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("juji-export", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }

    private static func dateStamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    /// 单篇导出 .md（图片相对路径引用，见 MarkdownExporter 说明）。
    func exportSingleMarkdown(note: Note) -> URL? {
        let url = tempFileURL(MarkdownExporter.fileName(for: note))
        do {
            try MarkdownExporter.markdown(for: note, tags: tags)
                .write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch { return nil }
    }

    /// 全量导出 zip：每篇一个 .md + images/ 图片文件夹。
    /// scope=.normal 默认不含私密；scope=.privateNote 调用方必须已面容解锁并警告过。
    func exportAllMarkdownZip(scope: NoteScope) -> URL? {
        guard scope != .normal || mediaLoadError == nil else { return nil }
        let source = (scope == .privateNote ? sortedPrivateNotes : sortedNotes)
            .filter { !$0.isEmptyContent }
        var entries: [ZipArchive.Entry] = []
        var usedNames: Set<String> = []
        for note in source {
            var name = MarkdownExporter.fileName(for: note)
            if usedNames.contains(name) {
                name = String(name.dropLast(3)) + "-\(note.id.uuidString.prefix(6)).md"
            }
            usedNames.insert(name)
            entries.append(.init(path: name,
                                 data: Data(MarkdownExporter.markdown(for: note, tags: tags).utf8)))
            for imageName in note.imageNames {
                guard let data = try? imageData(noteID: note.id, name: imageName) else { return nil }
                entries.append(.init(path: "images/\(note.id.uuidString)/\(imageName)", data: data))
            }
        }
        if scope == .normal {
            for record in mediaRecords {
                entries.append(.init(path: "书影/\(record.id.uuidString).md", data: Data(record.markdown().utf8)))
                for name in record.imageNames {
                    guard let data = try? imageData(noteID: record.id, name: name) else { return nil }
                    entries.append(.init(path: "书影/images/\(record.id.uuidString)/\(name)", data: data))
                }
            }
        }
        let label = scope == .privateNote ? "橘记私密导出" : "橘记导出"
        let url = tempFileURL("\(label)-\(Self.dateStamp()).zip")
        do {
            try ZipArchive.write(entries: entries).write(to: url, options: [.atomic])
            return url
        } catch { return nil }
    }

    /// 数据备份包（zip，stored）：
    /// manifest.json + notes.json + stats.json + images/ + avatar.jpg(有则带)
    /// + private.json.enc（仅当 includesPrivate 且文件存在，原样打包密文）。
    /// 私密处理二选一结论：密文原样打包、密钥不入备份。
    /// 理由：备份文件丢了也打不开私密；代价是换机/密钥丢失后备份里的私密解不开
    /// （同机覆盖安装恢复不受影响）。界面与恢复结果都会明说这条风险。
    func makeBackup(includesPrivate: Bool) -> URL? {
        do { try prepareBackupData() } catch { return nil }
        // 备份前迁移旧私密图片，失败则整包失败，绝不夹带私密明文。
        if includesPrivate {
            do { try migratePrivateImages() } catch { return nil }
        }
        let fm = FileManager.default
        var entries: [ZipArchive.Entry] = []
        var imageCount = 0
        if let data = try? Data(contentsOf: libraryURL) {
            entries.append(.init(path: "notes.json", data: data))
        }
        if let data = try? Data(contentsOf: statsURL) {
            entries.append(.init(path: "stats.json", data: data))
        }
        guard let mediaData = try? Data(contentsOf: mediaURL) else { return nil }
        entries.append(.init(path: MediaFile.filename, data: mediaData))
        let avatarURL = documentsURL.appendingPathComponent("avatar.jpg")
        if let data = try? Data(contentsOf: avatarURL) {
            entries.append(.init(path: "avatar.jpg", data: data))
        }
        let secretNotes: [Note]
        do { if includesPrivate { secretNotes = try PrivateVault.loadNotes(from: privateURL) } else { secretNotes = [] } }
        catch { return nil }
        var imagePaths = Set<String>()
        let privateIDs = Set(secretNotes.map(\.id))
        let mediaNotes = mediaRecords.map { record -> Note in
            var note = Note(id: record.id); note.imageNames = record.imageNames; return note
        }
        for note in notes.filter({ !$0.isEmptyContent }) + secretNotes + mediaNotes {
            for name in note.imageNames {
                let path = "images/\(note.id.uuidString)/\(name)"
                guard imagePaths.insert(path).inserted else { continue }
                guard let data = try? Data(contentsOf: imageURL(noteID: note.id, name: name)) else { return nil }
                let payload: Data
                if !privateIDs.contains(note.id) && PrivateVault.isEncryptedImage(data) {
                    guard let plaintext = try? PrivateVault.decryptImage(data, identity: "\(note.id.uuidString)/\(name)") else { return nil }
                    payload = plaintext
                } else { payload = data }
                entries.append(.init(path: path, data: payload))
                imageCount += 1
            }
        }
        var hasPrivate = false
        if includesPrivate && fm.fileExists(atPath: privateURL.path) {
            guard let data = try? Data(contentsOf: privateURL) else { return nil }
            entries.append(.init(path: "private.json.enc", data: data))
            hasPrivate = true
        }
        var manifest = BackupManifest(createdAt: Date(), includesPrivate: hasPrivate,
                                      noteCount: visibleNoteCount, imageCount: imageCount)
        manifest.formatVersion = 3 // 新版可读 v1/v2；旧版拒绝，避免丢失书影资料。
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let manifestData = try? encoder.encode(manifest) else { return nil }
        entries.insert(.init(path: "manifest.json", data: manifestData), at: 0)
        let url = tempFileURL("橘记备份-\(Self.dateStamp()).zip")
        do {
            try ZipArchive.write(entries: entries).write(to: url, options: [.atomic])
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "backup.lastAt")
            return url
        } catch { return nil }
    }

    /// 从备份恢复。先全量校验（zip CRC、manifest、notes/stats 可解码），
    /// 再暂存图片、把现有数据挪到回滚目录，最后替换；任一步失败回滚，
    /// 现有数据不被破坏。返回给用户看的结果文案，抛错为可直接显示的错误。
    func restoreBackup(from fileURL: URL) throws -> String {
        let fm = FileManager.default
        let accessing = fileURL.startAccessingSecurityScopedResource()
        defer { if accessing { fileURL.stopAccessingSecurityScopedResource() } }
        let entries = try BackupPackage.read(from: fileURL)
        let byPath = Dictionary(entries.map { ($0.path, $0.data) },
                                uniquingKeysWith: { a, _ in a })

        // 1) 校验，全部通过才动现有数据
        guard let manifestData = byPath["manifest.json"] else {
            throw ZipArchive.ZipError.corrupt("manifest.json 缺失")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let manifest = try? decoder.decode(BackupManifest.self, from: manifestData),
              manifest.app == "juji", (1...3).contains(manifest.formatVersion) else {
            throw ZipArchive.ZipError.corrupt("manifest.json 不是橘记备份")
        }
        guard let notesData = byPath["notes.json"],
              let incomingLibrary = try? decoder.decode(NoteLibrary.self, from: notesData) else {
            throw ZipArchive.ZipError.corrupt("notes.json")
        }
        if let statsData = byPath["stats.json"],
           (try? decoder.decode(StatsFile.self, from: statsData)) == nil {
            throw ZipArchive.ZipError.corrupt("stats.json")
        }

        // 2) 暂存图片到临时目录
        let staging = fm.temporaryDirectory
            .appendingPathComponent("juji-restore-\(UUID().uuidString)", isDirectory: true)
        let stagedImages = staging.appendingPathComponent("images", isDirectory: true)
        try fm.createDirectory(at: stagedImages, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let incomingMedia: MediaLibrary
        if let data = byPath[MediaFile.filename] { incomingMedia = try decoder.decode(MediaLibrary.self, from: data) }
        else {
            guard mediaLoadError == nil else { throw ZipArchive.ZipError.corrupt("现有书影资料未能读取，旧备份无法安全保留") }
            incomingMedia = mediaLibrary
        }
        let noteIDs = Set(incomingLibrary.notes.map(\.id))
        guard noteIDs.isDisjoint(with: Set(incomingMedia.records.map(\.id))) else { throw ZipArchive.ZipError.corrupt("书影与笔记 ID 冲突") }
        var ordinaryImagePaths = Set(incomingLibrary.notes.flatMap { note in
            note.imageNames.map { "images/\(note.id.uuidString)/\($0)" }
        })
        if byPath[MediaFile.filename] != nil {
            for record in incomingMedia.records {
                for name in record.imageNames { ordinaryImagePaths.insert("images/\(record.id.uuidString)/\(name)") }
            }
        }
        for entry in entries where entry.path.hasPrefix("images/") {
            // 旧 v1 “不含私密”包曾错误带上所有图片，忽略其中未被普通笔记引用的图片。
            if !manifest.includesPrivate && !ordinaryImagePaths.contains(entry.path) { continue }
            let dest = staging.appendingPathComponent(entry.path)
            try fm.createDirectory(at: dest.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            try entry.data.write(to: dest, options: [.atomic])
        }
        if byPath[MediaFile.filename] == nil {
            // v1/v2 备份没有书影字段：保留本机已有书影及封面，不能因旧包而删除新数据。
            for record in mediaRecords where !record.imageNames.isEmpty {
                let target = stagedImages.appendingPathComponent(record.id.uuidString, isDirectory: true)
                if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                try fm.copyItem(at: imageDir(noteID: record.id), to: target)
            }
        }

        // 不含私密的包必须同时保留现有私密图片。锁定时不猜私密 ID，
        // 保留所有不属于当前普通笔记的目录；若与传入普通笔记冲突则拒绝。
        if !manifest.includesPrivate, fm.fileExists(atPath: privateURL.path) {
            let normalIDs = Set(notes.map { $0.id.uuidString } + mediaRecords.map { $0.id.uuidString })
            let incoming = try decoder.decode(NoteLibrary.self, from: notesData)
            let incomingIDs = Set(incoming.notes.map { $0.id.uuidString } + incomingMedia.records.map { $0.id.uuidString })
            let directories = (try? fm.contentsOfDirectory(at: imagesRootURL, includingPropertiesForKeys: nil)) ?? []
            for directory in directories where !normalIDs.contains(directory.lastPathComponent) {
                guard !incomingIDs.contains(directory.lastPathComponent) else {
                    throw ZipArchive.ZipError.corrupt("与现有私密图片归属冲突，已停止恢复")
                }
                let target = stagedImages.appendingPathComponent(directory.lastPathComponent)
                if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                try fm.copyItem(at: directory, to: target)
            }
        }

        // 3) 现有数据挪到回滚目录，再替换；失败回滚
        flush()
        lockPrivate()
        let rollback = documentsURL.appendingPathComponent(".rollback", isDirectory: true)
        guard !fm.fileExists(atPath: rollback.path) else {
            throw ZipArchive.ZipError.corrupt("发现上次恢复的回滚目录，请先保留数据交由检查")
        }
        try fm.createDirectory(at: rollback, withIntermediateDirectories: true)
        var moved: [String] = []
        func stash(_ url: URL, _ name: String) throws {
            if fm.fileExists(atPath: url.path) {
                try fm.moveItem(at: url, to: rollback.appendingPathComponent(name))
                moved.append(name)
            }
        }
        let avatarURL = documentsURL.appendingPathComponent("avatar.jpg")
        var stashedAll = false
        do {
            try stash(libraryURL, "notes.json")
            try stash(statsURL, "stats.json")
            try stash(imagesRootURL, "images")
            try stash(privateURL, "private.json.enc")
            try stash(avatarURL, "avatar.jpg")
            try stash(mediaURL, MediaFile.filename)
            stashedAll = true
            try notesData.write(to: libraryURL, options: [.atomic])
            if let mediaData = byPath[MediaFile.filename] {
                try mediaData.write(to: mediaURL, options: [.atomic])
            } else if fm.fileExists(atPath: rollback.appendingPathComponent(MediaFile.filename).path) {
                try fm.copyItem(at: rollback.appendingPathComponent(MediaFile.filename), to: mediaURL)
            }
            if let statsData = byPath["stats.json"] {
                try statsData.write(to: statsURL, options: [.atomic])
            }
            try fm.moveItem(at: stagedImages, to: imagesRootURL)
            if let avatar = byPath["avatar.jpg"] {
                try avatar.write(to: avatarURL, options: [.atomic])
            }
            if manifest.includesPrivate, let enc = byPath["private.json.enc"] {
                try enc.write(to: privateURL, options: [.atomic])
            } else if fm.fileExists(atPath: rollback.appendingPathComponent("private.json.enc").path) {
                // 备份不含私密：保留现有私密文件，不误删
                try fm.copyItem(at: rollback.appendingPathComponent("private.json.enc"),
                                to: privateURL)
            }
        } catch {
            // 回滚：清掉半成品，挪回原数据
            var rollbackFailed = false
            for name in (stashedAll ? ["notes.json", "stats.json", "images", "private.json.enc", "avatar.jpg", MediaFile.filename] : moved) {
                let dest = documentsURL.appendingPathComponent(name)
                let src = rollback.appendingPathComponent(name)
                do {
                    if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                    if fm.fileExists(atPath: src.path) { try fm.moveItem(at: src, to: dest) }
                } catch {
                    rollbackFailed = true
                }
            }
            if !rollbackFailed { try? fm.removeItem(at: rollback) }
            reloadAfterRestore()
            if rollbackFailed { throw ZipArchive.ZipError.corrupt("恢复和回滚未完成，原文件保留在 .rollback，请勿继续编辑") }
            throw error
        }
        do { try fm.removeItem(at: rollback) } catch {
            reloadAfterRestore()
            throw PrivateVaultError.writeFailed("新数据已写入，但回滚目录清理未完成；已暂停读写，请保留 .rollback 交由检查。")
        }
        reloadAfterRestore()

        var result = "恢复完成：普通笔记 \(visibleNoteCount) 篇、书影 \(mediaRecords.count) 条。"
        if byPath[MediaFile.filename] == nil { result += "旧包未含书影，已有书影资料已保留。" }
        if manifest.includesPrivate {
            result += "私密笔记已按加密文件恢复，需本机原密钥才能打开（同机恢复没问题，换机可能打不开）。"
        } else {
            result += "这份备份不含私密，现有私密笔记已保留。"
        }
        return result
    }
}

// MARK: - 恢复入口：界面生命周期不再决定文件选择结果
struct RestoreCandidate: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
    var includesPrivate = false
    var errorMessage: String? = nil
}

/// UIDocumentPicker 自动收起和 delegate 交付是两条独立事件流。
/// 收起只能改变 UI 状态，不能取消一个尚可能交付文件的会话。
struct RestoreSelectionGate {
    enum Phase: Equatable { case waiting, dismissed, reading, ended }
    private(set) var phase: Phase = .waiting
    mutating func disappeared() { if phase == .waiting { phase = .dismissed } }
    mutating func beginReading() -> Bool {
        guard phase == .waiting || phase == .dismissed else { return false }
        phase = .reading; return true
    }
    mutating func end() -> Bool {
        guard phase != .ended else { return false }
        phase = .ended; return true
    }
}

struct BackupPickerPresenter: UIViewControllerRepresentable {
    let request: Int
    let onPick: (URL, String) -> Void
    let onStatus: (String) -> Void
    var onEvent: (String) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIViewController(context: Context) -> RestoreHostController {
        let controller = RestoreHostController()
        controller.onReturn = { [weak coordinator = context.coordinator] in coordinator?.returnedToHost() }
        return controller
    }
    func updateUIViewController(_ controller: RestoreHostController, context: Context) {
        let coordinator = context.coordinator
        coordinator.onPick = onPick; coordinator.onStatus = onStatus; coordinator.onEvent = onEvent
        guard request != coordinator.lastRequest else { return }
        coordinator.lastRequest = request
        guard request > 0 else { return }
        DispatchQueue.main.async { [weak controller] in if let controller { coordinator.open(from: controller) } }
    }

    @MainActor final class Coordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        var lastRequest = 0
        var onPick: ((URL, String) -> Void)?
        var onStatus: ((String) -> Void)?
        var onEvent: ((String) -> Void)?
        private var picker: UIDocumentPickerViewController?
        private var gate = RestoreSelectionGate()
        private var sessionID = UUID()
        private var wasPresented = false
        private var pending: (() -> Void)?

        func open(from controller: UIViewController) {
            guard gate.phase != .reading else { onStatus?("正在读取备份，请稍候。"); return }
            if let picker, picker.presentingViewController != nil { return }
            // 显式重选才使前一会话失效。旧异步文件读取不得串到新会话。
            sessionID = UUID(); gate = RestoreSelectionGate(); pending = nil; wasPresented = false
            guard controller.viewIfLoaded?.window != nil else { onStatus?("设置页尚未显示，请重试。"); return }
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
            picker.allowsMultipleSelection = true
            picker.modalPresentationStyle = .fullScreen
            picker.delegate = self
            self.picker = picker
            onEvent?("present base UIDocumentPicker / copy / multiple / fullScreen")
            controller.present(picker, animated: true) { [weak self, weak picker] in
                guard let self, let picker, self.picker === picker else { return }
                self.wasPresented = picker.presentingViewController != nil
                picker.presentationController?.delegate = self
                self.onEvent?("presented=\(self.wasPresented), delegateMatches=\(picker.delegate === self)")
                self.onStatus?(self.wasPresented ? "请选择一份备份文件。" : "选择器未能显示；可在文件 App 中分享备份给橘记。")
            }
        }

        func returnedToHost() {
            guard wasPresented, picker?.presentingViewController == nil else { return }
            disappeared()
        }
        func disappeared() {
            gate.disappeared()
            onEvent?("picker UI dismissed; phase=\(gate.phase)")
            if gate.phase == .dismissed {
                // 必须继续持有 delegate 和 picker，绝不能在这里 ended 或 picker=nil。
                onStatus?("选择器已关闭，等待文件结果。若未出现确认，可从文件 App 分享备份给橘记。")
            }
        }

        private func finish(_ controller: UIDocumentPickerViewController, action: @escaping () -> Void) {
            guard gate.end() else { return }
            pending = action
            let deliver = { [self] in
                guard let action = pending else { return }
                pending = nil; picker = nil; wasPresented = false
                action()
            }
            if controller.isBeingDismissed, let transition = controller.transitionCoordinator {
                transition.animate(alongsideTransition: nil) { _ in deliver() }
            } else if controller.presentingViewController != nil {
                controller.dismiss(animated: true, completion: deliver)
            } else { deliver() }
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard picker === controller else { onEvent?("ignored stale controller callback"); return }
            guard gate.beginReading() else { onEvent?("ignored duplicate callback"); return }
            onEvent?("delegate selected count=\(urls.count)")
            guard urls.count == 1, let url = urls.first else {
                finish(controller) { [weak self] in self?.onStatus?("请每次选择一份备份，现有数据未改动。") }; return
            }
            onStatus?("正在读取并校验文件…")
            let id = sessionID
            Task {
                let result = await Task.detached(priority: .userInitiated) { Result { try BackupImport.copyToTemporary(url) } }.value
                guard sessionID == id, gate.phase == .reading else {
                    if case .success(let local) = result { try? FileManager.default.removeItem(at: local) }; return
                }
                finish(controller) { [weak self] in
                    switch result {
                    case .success(let local): self?.onPick?(local, url.lastPathComponent)
                    case .failure(let error): self?.onStatus?("读取失败：\(error.localizedDescription)。可从文件 App 分享该备份恢复。")
                    }
                }
            }
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentAt url: URL) {
            documentPicker(controller, didPickDocumentsAt: [url])
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            guard picker === controller, gate.phase != .reading else { return }
            onEvent?("delegate cancelled")
            finish(controller) { [weak self] in self?.onStatus?("已取消恢复，现有数据未改动。") }
        }
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { disappeared() }
    }
}

final class RestoreHostController: UIViewController {
    var onReturn: (() -> Void)?
    override func loadView() { view = UIView(); view.backgroundColor = .clear }
    override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); onReturn?() }
}

enum BackupImport {
    static func copyToTemporary(_ url: URL) throws -> URL {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("juji-restore-pick-\(UUID().uuidString).zip")
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
            result = Result { try FileManager.default.copyItem(at: source, to: destination) }
        }
        if let coordinationError {
            try? FileManager.default.removeItem(at: destination)
            throw coordinationError
        }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        do { try result.get() } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return destination
    }
}

/// 其余操作沿用的通用提示；恢复流程不再依赖全局窗口枚举。
enum NativeAlert {
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
            ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }

    /// 呈现弹窗；顶层 VC 正忙（picker/alert 关闭动画中）时延迟重试，
    /// 最多约 3 秒，避免 present 被系统吞掉又变无反应。
    private static func present(_ alert: UIAlertController, retries: Int = 10) {
        DispatchQueue.main.async {
            guard let top = topViewController(),
                  !top.isBeingDismissed, !top.isBeingPresented else {
                if retries > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        present(alert, retries: retries - 1)
                    }
                }
                return
            }
            top.present(alert, animated: true)
        }
    }

    static func message(title: String = "提示", _ text: String) {
        let alert = UIAlertController(title: title, message: text,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .cancel))
        present(alert)
    }

}

extension NoteStore {
    var inboxURL: URL { documentsURL.appendingPathComponent("Inbox", isDirectory: true) }

    /// onOpenURL 收到的外部分享文件，拷贝进 Documents/Inbox，
    /// 设置页直接显示已收到文件的恢复按钮，不必再寻找容器深层 Inbox。
    /// 返回给用户看的提示文案。容器内分享目标可能是 LiveContainer 本身，
    /// 此路不保证通，文案不承诺。
    @discardableResult
    func stageIncomingBackup(from url: URL) -> String {
        let fm = FileManager.default
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            try fm.createDirectory(at: inboxURL, withIntermediateDirectories: true)
            var dest = inboxURL.appendingPathComponent(url.lastPathComponent)
            if fm.fileExists(atPath: dest.path) {
                let stamp = Int(Date().timeIntervalSince1970)
                dest = inboxURL.appendingPathComponent(
                    "\(url.deletingPathExtension().lastPathComponent)-\(stamp).\(url.pathExtension)")
            }
            try fm.copyItem(at: url, to: dest)
            incomingBackupURL = dest
            let message = "已收到文件「\(dest.lastPathComponent)」，在设置页点「恢复收到的文件」即可校验。"
            incomingBackupNotice = message
            return message
        } catch {
            let message = "收到文件但保存失败：\(error.localizedDescription)。请改用设置页的恢复入口。"
            incomingBackupNotice = message
            return message
        }
    }
}
