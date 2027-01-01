import XCTest
import UIKit
import UniformTypeIdentifiers
@testable import Juji

/// 橘记逻辑单元测试（0.4.5 自动测试试点）。
/// 全部用临时目录注入，不碰真实数据；测试目标不进 Release IPA。
@MainActor
final class JujiTests: XCTestCase {
    private var tempDir: URL!
    private var store: NoteStore!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("juji-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir,
                                                withIntermediateDirectories: true)
        store = NoteStore(documentsURL: tempDir)
    }

    override func tearDown() async throws {
        store = nil
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func day(_ offset: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: offset, to: Date())!
    }

    private func stat(on date: Date) -> DailyStat? {
        store.effectiveStatsDays.first { $0.day == StatsMath.dayKey(for: date) }
    }

    private var totalWords: Int {
        store.effectiveStatsDays.reduce(0) { $0 + $1.wordDelta }
    }
    private var totalCreated: Int {
        store.effectiveStatsDays.reduce(0) { $0 + $1.createdCount }
    }

    /// 建一篇有内容的普通笔记并返回其 ID。
    private func makeNote(body: String) -> UUID {
        var note = store.createNote()
        note.body = body
        store.update(note)
        return note.id
    }

    // MARK: - 统计按日记日期计入

    func testDiaryStatsBucketByDiaryDate() {
        let id = makeNote(body: "补记的日记内容") // 7 字，今天编辑
        XCTAssertEqual(stat(on: Date())?.wordDelta, 7)
        XCTAssertEqual(totalWords, 7)
        XCTAssertEqual(totalCreated, 1)

        // 改到 3 天前：柱子移到那天，今天归零，总量不变（防双计）
        store.setDiaryDate(id: id, date: day(-3), scope: .normal)
        XCTAssertEqual(stat(on: day(-3))?.wordDelta, 7)
        XCTAssertEqual(stat(on: day(-3))?.createdCount, 1)
        XCTAssertEqual(stat(on: Date())?.wordDelta ?? 0, 0)
        XCTAssertEqual(totalWords, 7)
        XCTAssertEqual(totalCreated, 1)

        // 再改到 10 天前：柱子跟着移动
        store.setDiaryDate(id: id, date: day(-10), scope: .normal)
        XCTAssertEqual(stat(on: day(-10))?.wordDelta, 7)
        XCTAssertEqual(stat(on: day(-3))?.wordDelta ?? 0, 0)
        XCTAssertEqual(totalWords, 7)
    }

    func testCancelDiaryFallsBackToEditDay() {
        let id = makeNote(body: "日记五字正文") // 6 字
        store.setDiaryDate(id: id, date: day(-5), scope: .normal)
        XCTAssertEqual(stat(on: day(-5))?.wordDelta, 6)

        // 取消日记标记：回到编辑日（今天）口径，总量不变
        var note = store.note(id: id)!
        note.isDiary = false
        note.diaryDate = nil
        store.update(note)
        XCTAssertEqual(stat(on: Date())?.wordDelta, 6)
        XCTAssertEqual(stat(on: Date())?.createdCount, 1)
        XCTAssertEqual(stat(on: day(-5))?.wordDelta ?? 0, 0)
        XCTAssertEqual(totalWords, 6)
        XCTAssertEqual(totalCreated, 1)
    }

    func testNormalNoteStatsStayOnEditDay() {
        _ = makeNote(body: "普通笔记")
        XCTAssertEqual(stat(on: Date())?.wordDelta, 4)
        XCTAssertEqual(stat(on: Date())?.createdCount, 1)
    }

    // MARK: - 备份包校验

    func testBackupRestoreRoundTripAndBadPackageRejected() throws {
        _ = makeNote(body: "备份测试笔记")
        store.flush()
        let backupURL = try XCTUnwrap(store.makeBackup(includesPrivate: false))

        // 删掉笔记后恢复，笔记回来
        let id = store.notes[0].id
        store.delete(id: id)
        store.flush()
        XCTAssertTrue(store.notes.isEmpty)
        _ = try store.restoreBackup(from: backupURL)
        XCTAssertEqual(store.notes.count, 1)
        XCTAssertEqual(store.notes.first?.body, "备份测试笔记")

        // 坏包（不是 zip）拒绝，现有数据不动
        let badURL = tempDir.appendingPathComponent("bad.zip")
        try Data("not a zip".utf8).write(to: badURL)
        XCTAssertThrowsError(try store.restoreBackup(from: badURL))
        XCTAssertEqual(store.notes.count, 1)

        // 篡改包（改一个字节破坏 CRC）拒绝，现有数据不动
        var tampered = try Data(contentsOf: backupURL)
        tampered[tampered.count / 2] ^= 0xFF
        let tamperedURL = tempDir.appendingPathComponent("tampered.zip")
        try tampered.write(to: tamperedURL)
        XCTAssertThrowsError(try store.restoreBackup(from: tamperedURL))
        XCTAssertEqual(store.notes.count, 1)
        XCTAssertEqual(store.notes.first?.body, "备份测试笔记")
    }

    // MARK: - 私密加密往返

    func testPrivateVaultRoundTrip() throws {
        var note = Note()
        note.body = "私密账号内容"
        let url = tempDir.appendingPathComponent("private.json.enc")
        try PrivateVault.saveNotes([note], to: url)

        // 落盘是密文，不含明文
        let raw = try Data(contentsOf: url)
        XCTAssertNil(raw.range(of: Data("私密账号内容".utf8)))

        let loaded = try PrivateVault.loadNotes(from: url)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.body, "私密账号内容")

        // 文件不存在 = 空数组，不抛错
        let missing = tempDir.appendingPathComponent("missing.enc")
        XCTAssertEqual(try PrivateVault.loadNotes(from: missing).count, 0)

        // 损坏文件抛错，不返回空冒充
        let corrupt = tempDir.appendingPathComponent("corrupt.enc")
        try Data("JUJIgarbage".utf8).write(to: corrupt)
        XCTAssertThrowsError(try PrivateVault.loadNotes(from: corrupt))
    }

    // MARK: - 搜索不露私密

    func testSearchExcludesPrivateNotes() throws {
        _ = makeNote(body: "普通笔记含关键词苹果")
        // 私密笔记只存加密文件、不进 store.notes，搜索不应命中
        var secret = Note()
        secret.body = "私密笔记含关键词苹果"
        try PrivateVault.saveNotes(
            [secret], to: tempDir.appendingPathComponent("private.json.enc"))

        let results = store.searchNotes(query: "苹果")
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.body, "普通笔记含关键词苹果")
        XCTAssertTrue(store.searchNotes(query: "不存在的词").isEmpty)
        XCTAssertTrue(store.searchNotes(query: "  ").isEmpty)
    }
}

extension JujiTests {
    func testImageCompressionLimitsActualPixels() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let source = UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 20), format: format).image { context in
            UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 3000, height: 20))
        }
        let data = try XCTUnwrap(NoteStore.prepareImageData(try XCTUnwrap(source.jpegData(compressionQuality: 1))))
        let image = try XCTUnwrap(UIImage(data: data)?.cgImage)
        XCTAssertLessThanOrEqual(max(image.width, image.height), 2048)
    }

    func testExistingRollbackIsNeverDeletedOrOverwritten() throws {
        _ = makeNote(body: "当前笔记")
        let backup = try XCTUnwrap(store.makeBackup(includesPrivate: false))
        let original = try Data(contentsOf: store.libraryURL)
        let rollback = tempDir.appendingPathComponent(".rollback", isDirectory: true)
        try FileManager.default.createDirectory(at: rollback, withIntermediateDirectories: true)
        let sentinel = rollback.appendingPathComponent("notes.json")
        try Data("原始回滚文件".utf8).write(to: sentinel)
        XCTAssertThrowsError(try store.restoreBackup(from: backup))
        store.flush()
        XCTAssertEqual(try Data(contentsOf: store.libraryURL), original)
        XCTAssertEqual(try Data(contentsOf: sentinel), Data("原始回滚文件".utf8))
        let reopened = NoteStore(documentsURL: tempDir)
        XCTAssertTrue(reopened.recoveryBlocked)
    }

    func testDiaryCreatedEmptyThenWrittenMovesAndSurvivesReload() {
        var note = store.createNote()
        store.setDiaryDate(id: note.id, date: day(-4), scope: .normal)
        note = store.note(id: note.id)!
        note.body = "日记"
        store.update(note)
        note.body += "增量"
        store.update(note)
        store.flush()
        store = NoteStore(documentsURL: tempDir)
        XCTAssertEqual(totalWords, 4)
        XCTAssertEqual(totalCreated, 1)
        XCTAssertEqual(stat(on: day(-4))?.wordDelta, 4)
        store.setDiaryDate(id: note.id, date: day(-8), scope: .normal)
        XCTAssertEqual(stat(on: day(-8))?.wordDelta, 4)
        note = store.note(id: note.id)!
        note.isDiary = false
        store.update(note)
        XCTAssertEqual(totalWords, 4)
        XCTAssertEqual(totalCreated, 1)
        XCTAssertEqual(stat(on: Date())?.wordDelta, 4)
        store.delete(id: note.id)
        XCTAssertEqual(totalWords, 4, "删除不回扣")
    }

    func testLegacyEstimatedDiaryDoesNotStealOtherNotesOrInflateTotals() throws {
        var legacy = Note(createdAt: day(-20))
        legacy.body = "历史日记没有逐篇归属"
        legacy.isDiary = true
        legacy.diaryDate = day(-10)
        let flowDay = StatsMath.dayKey(for: day(-20))
        let oldEntry = DiaryStatEntry(noteID: legacy.id,
                                     diaryDay: StatsMath.dayKey(for: day(-10)),
                                     diaryWords: legacy.wordCount, diaryCreatedCount: 1,
                                     flowWordsByDay: [flowDay: legacy.wordCount])
        var oldStats = StatsFile(days: [DailyStat(day: flowDay, wordDelta: 2)], diaryEntries: [oldEntry])
        oldStats.attributionVersion = 1
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(NoteLibrary(notes: [legacy])).write(to: store.libraryURL)
        try encoder.encode(oldStats).write(to: store.statsURL)
        store = NoteStore(documentsURL: tempDir)
        XCTAssertEqual(totalWords, 2, "不得把其他笔记的两字扣走，也不得虚增日记柱")
        XCTAssertTrue(store.hasUnattributedHistory)
        store.setDiaryDate(id: legacy.id, date: day(-12), scope: .normal)
        XCTAssertEqual(totalWords, 2)
        store.flush()
        store = NoteStore(documentsURL: tempDir)
        XCTAssertEqual(totalWords, 2, "迁移必须幂等")
    }

    func testPeriodEndIsExclusive() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        let end = calendar.date(from: DateComponents(year: 2027, month: 1, day: 1))!
        let days = [DailyStat(day: "2026-12-31", wordDelta: 3, createdCount: 1),
                    DailyStat(day: "2027-01-01", wordDelta: 9, createdCount: 2)]
        let interval = DateInterval(start: start, end: end)
        XCTAssertEqual(StatsMath.totalWords(days: days, interval: interval, calendar: calendar), 3)
        XCTAssertEqual(StatsMath.totalCreated(days: days, interval: interval, calendar: calendar), 1)
        XCTAssertEqual(StatsMath.bars(range: .month, interval: interval, days: days, calendar: calendar).reduce(0) { $0 + $1.words }, 3)
    }

    private func noteWithImage(body: String) throws -> (UUID, String, Data) {
        let id = makeNote(body: body)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        let name = try XCTUnwrap(store.saveImage(data: try XCTUnwrap(image.jpegData(compressionQuality: 0.8)), noteID: id))
        var note = store.note(id: id)!
        note.imageNames = [name]
        store.update(note)
        return (id, name, try Data(contentsOf: store.imageURL(noteID: id, name: name)))
    }

    func testPrivateImageTransferAndBackupContainOnlyCiphertext() throws {
        let (id, name, jpeg) = try noteWithImage(body: "私密图片测试")
        XCTAssertNil(store.transferToPrivate(id: id))
        let cipher = try Data(contentsOf: store.imageURL(noteID: id, name: name))
        XCTAssertTrue(PrivateVault.isEncryptedImage(cipher))
        XCTAssertNil(UIImage(data: cipher))
        XCTAssertEqual(try PrivateVault.decryptImage(cipher, identity: "\(id.uuidString)/\(name)"), jpeg)
        XCTAssertThrowsError(try PrivateVault.decryptImage(cipher, identity: "another-note/image"))
        XCTAssertThrowsError(try store.imageData(noteID: id, name: name), "锁屏不能读私密图")
        let noPrivate = try XCTUnwrap(store.makeBackup(includesPrivate: false))
        XCTAssertFalse(try ZipArchive.read(Data(contentsOf: noPrivate)).contains { $0.path.hasPrefix("images/\(id.uuidString)") })
        let backup = try XCTUnwrap(store.makeBackup(includesPrivate: true))
        let entries = try BackupPackage.read(from: backup)
        XCTAssertEqual(entries.first { $0.path == "images/\(id.uuidString)/\(name)" }?.data, cipher)
    }

    func testTransferRetriesAfterImageMigrationFailure() throws {
        let (id, name, jpeg) = try noteWithImage(body: "加密中断后重试")
        let url = store.imageURL(noteID: id, name: name)
        try FileManager.default.removeItem(at: url)
        XCTAssertNotNil(store.transferToPrivate(id: id))
        XCTAssertNotNil(store.note(id: id), "缺图时原件暂留")
        try jpeg.write(to: url)
        XCTAssertNil(store.transferToPrivate(id: id), "磁盘解码后的时间舍入不得阻止同内容重试")
        XCTAssertNil(store.note(id: id))
        XCTAssertTrue(PrivateVault.isEncryptedImage(try Data(contentsOf: url)))
    }

    func testLegacyPrivateImageMigrationIsIdempotent() throws {
        let (id, name, jpeg) = try noteWithImage(body: "旧版私密图片")
        let secret = try XCTUnwrap(store.note(id: id))
        try PrivateVault.saveNotes([secret], to: store.privateURL)
        try store.migratePrivateImages()
        let once = try Data(contentsOf: store.imageURL(noteID: id, name: name))
        try store.migratePrivateImages()
        XCTAssertEqual(try Data(contentsOf: store.imageURL(noteID: id, name: name)), once)
        XCTAssertEqual(try PrivateVault.decryptImage(once, identity: "\(id.uuidString)/\(name)"), jpeg)
        var damaged = once
        damaged[damaged.count - 1] ^= 1
        let url = store.imageURL(noteID: id, name: name)
        try damaged.write(to: url)
        XCTAssertThrowsError(try store.migratePrivateImages())
        XCTAssertEqual(try Data(contentsOf: url), damaged, "损坏密文不覆盖")
        XCTAssertNil(store.makeBackup(includesPrivate: true))
    }

    func testRestoreWithoutPrivatePreservesPrivateImages() throws {
        _ = makeNote(body: "备份里的普通笔记")
        let backup = try XCTUnwrap(store.makeBackup(includesPrivate: false))
        let (id, name, _) = try noteWithImage(body: "备份之后加入的私密图")
        XCTAssertNil(store.transferToPrivate(id: id))
        let secretBefore = try Data(contentsOf: store.privateURL)
        let cipherBefore = try Data(contentsOf: store.imageURL(noteID: id, name: name))
        _ = try store.restoreBackup(from: backup)
        XCTAssertEqual(try Data(contentsOf: store.privateURL), secretBefore)
        XCTAssertEqual(try Data(contentsOf: store.imageURL(noteID: id, name: name)), cipherBefore)
    }

    func testOldBackupV1RemainsReadable() throws {
        _ = makeNote(body: "旧备份兼容")
        let backup = try XCTUnwrap(store.makeBackup(includesPrivate: false))
        var entries = try ZipArchive.read(Data(contentsOf: backup))
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let index = try XCTUnwrap(entries.firstIndex { $0.path == "manifest.json" })
        var manifest = try decoder.decode(BackupManifest.self, from: entries[index].data)
        manifest.formatVersion = 1
        entries[index] = .init(path: "manifest.json", data: try encoder.encode(manifest))
        let v1 = tempDir.appendingPathComponent("v1.zip")
        try ZipArchive.write(entries: entries).write(to: v1)
        store.delete(id: store.notes[0].id)
        _ = try store.restoreBackup(from: v1)
        XCTAssertEqual(store.notes.first?.body, "旧备份兼容")
    }

    func testLegacyNonPrivateBackupDoesNotImportUnreferencedImages() throws {
        _ = makeNote(body: "普通笔记")
        let backup = try XCTUnwrap(store.makeBackup(includesPrivate: false))
        var entries = try ZipArchive.read(Data(contentsOf: backup))
        let leakedPath = "images/\(UUID().uuidString)/old-private.jpg"
        entries.append(.init(path: leakedPath, data: Data("旧版误带的图片".utf8)))
        let oldBackup = tempDir.appendingPathComponent("legacy-extra-images.zip")
        try ZipArchive.write(entries: entries).write(to: oldBackup)
        _ = try store.restoreBackup(from: oldBackup)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent(leakedPath).path))
        XCTAssertEqual(store.visibleNoteCount, 1)
    }

    func testZipRejectsDuplicateAndWindowsPaths() throws {
        for paths in [["notes.json", "notes.json"], ["images\\..\\notes.json"], ["C:/notes.json"], ["../notes.json"]] {
            let data = ZipArchive.write(entries: paths.map { .init(path: $0, data: Data()) })
            XCTAssertThrowsError(try ZipArchive.read(data))
        }
    }

    func testPickerCancelAndEmptySelectionReportExactlyOnce() {
        let coordinator = BackupPickerPresenter.Coordinator()
        var notices: [String] = []
        coordinator.onStatus = { notices.append($0) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        coordinator.documentPickerWasCancelled(picker)
        coordinator.documentPickerWasCancelled(picker)
        XCTAssertEqual(notices.count, 1)
        XCTAssertTrue(notices[0].contains("取消"))
        let empty = BackupPickerPresenter.Coordinator()
        empty.onStatus = { notices.append($0) }
        empty.documentPicker(picker, didPickDocumentsAt: [])
        XCTAssertEqual(notices.count, 2)
        XCTAssertTrue(store.notes.isEmpty)
    }

    func testPickerCopiesSelectionBeforeConfirmationWithoutRestoring() async throws {
        _ = makeNote(body: "待确认的备份")
        let original = try XCTUnwrap(store.makeBackup(includesPrivate: false))
        let coordinator = BackupPickerPresenter.Coordinator()
        let delivered = expectation(description: "文件回调")
        coordinator.onPick = { url, name in
            XCTAssertEqual(name, original.lastPathComponent)
            XCTAssertNotEqual(url, original)
            XCTAssertNoThrow(try BackupPackage.read(from: url))
            try? FileManager.default.removeItem(at: url)
            delivered.fulfill()
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        coordinator.documentPicker(picker, didPickDocumentsAt: [original])
        coordinator.presentationControllerDidDismiss(UIPresentationController(presentedViewController: picker, presenting: nil))
        await fulfillment(of: [delivered], timeout: 10)
        XCTAssertEqual(store.notes.first?.body, "待确认的备份")
    }

    func testPickerReadFailureIsVisibleAndLeavesNotesUntouched() async {
        let id = makeNote(body: "失败时仍保留")
        let coordinator = BackupPickerPresenter.Coordinator()
        let failed = expectation(description: "读取失败有反馈")
        coordinator.onStatus = { text in if text.contains("读取失败") { failed.fulfill() } }
        coordinator.onPick = { _, _ in XCTFail("不存在的文件不应进入覆盖确认") }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        coordinator.documentPicker(picker, didPickDocumentsAt: [tempDir.appendingPathComponent("missing.zip")])
        await fulfillment(of: [failed], timeout: 10)
        XCTAssertEqual(store.note(id: id)?.body, "失败时仍保留")
    }
}
