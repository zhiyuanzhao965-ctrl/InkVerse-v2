import Foundation
import Observation

struct InkVerseBackupPayload: Codable {
    var version: Int = 3
    var exportedAt: Date = Date()
    var items: [MediaItem]
    var rules: [RuleSource]
    var settings: ReaderSettings
    var opdsServers: [OPDSServer]
    var notes: [StudyNote]?
    var bookmarks: [BookmarkItem]?
    var flashcards: [FlashcardItem]?
    var studyStats: StudyStats?
    var categories: [BookCategory]?
}

@Observable
@MainActor
final class LibraryStore {
    var items: [MediaItem] = []
    var categories: [BookCategory] = []
    var rules: [RuleSource] = []
    var settings: ReaderSettings = ReaderSettings()
    var webDAVConfig: WebDAVConfig = WebDAVConfig()
    var opdsServers: [OPDSServer] = []
    var notes: [StudyNote] = []
    var bookmarks: [BookmarkItem] = []
    var flashcards: [FlashcardItem] = []
    var studyStats: StudyStats = StudyStats()

    var toastMessage: String?

    private let fileManager = FileManager.default

    var dataDirectory: URL {
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("InkVerseData", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    var booksDirectory: URL {
        let dir = dataDirectory.appendingPathComponent("Books", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    var cacheDirectory: URL {
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent("InkVerseCache", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var libraryFileURL: URL { dataDirectory.appendingPathComponent("library.json") }
    private var categoriesFileURL: URL { dataDirectory.appendingPathComponent("categories.json") }
    private var rulesFileURL: URL { dataDirectory.appendingPathComponent("rules.json") }
    private var settingsFileURL: URL { dataDirectory.appendingPathComponent("settings.json") }
    private var webDAVFileURL: URL { dataDirectory.appendingPathComponent("webdav.json") }
    private var opdsFileURL: URL { dataDirectory.appendingPathComponent("opds.json") }
    private var notesFileURL: URL { dataDirectory.appendingPathComponent("notes.json") }
    private var bookmarksFileURL: URL { dataDirectory.appendingPathComponent("bookmarks.json") }
    private var flashcardsFileURL: URL { dataDirectory.appendingPathComponent("flashcards.json") }
    private var studyStatsFileURL: URL { dataDirectory.appendingPathComponent("study_stats.json") }

    init() {
        loadAll()
    }

    func loadAll() {
        items = loadJSON([MediaItem].self, from: libraryFileURL) ?? []
        if let savedCats = loadJSON([BookCategory].self, from: categoriesFileURL) {
            categories = savedCats
        } else {
            categories = BookCategory.defaultCategories
            saveCategories()
        }
        if let savedRules = loadJSON([RuleSource].self, from: rulesFileURL) {
            var migrated = savedRules.filter {
                $0.id != "builtin-html-manga-template"
                    && !$0.id.hasPrefix("builtin-gutendex")
            }
            var changed = (migrated.count != savedRules.count)
            for sample in RuleSource.defaultSamples where sample.id.hasPrefix("builtin-cn-") {
                if let idx = migrated.firstIndex(where: { $0.id == sample.id }) {
                    if migrated[idx].exploreURL != sample.exploreURL || migrated[idx].searchURL != sample.searchURL {
                        migrated[idx] = sample
                        changed = true
                    }
                } else {
                    migrated.insert(sample, at: 0)
                    changed = true
                }
            }
            rules = migrated
            if changed { saveRules() }
        } else {
            rules = RuleSource.defaultSamples
            saveRules()
        }
        settings = loadJSON(ReaderSettings.self, from: settingsFileURL) ?? ReaderSettings()
        webDAVConfig = loadJSON(WebDAVConfig.self, from: webDAVFileURL) ?? WebDAVConfig()
        notes = loadJSON([StudyNote].self, from: notesFileURL) ?? []
        bookmarks = loadJSON([BookmarkItem].self, from: bookmarksFileURL) ?? []
        flashcards = loadJSON([FlashcardItem].self, from: flashcardsFileURL) ?? []
        studyStats = loadJSON(StudyStats.self, from: studyStatsFileURL) ?? StudyStats()
        if let savedOPDS = loadJSON([OPDSServer].self, from: opdsFileURL), !savedOPDS.isEmpty {
            opdsServers = savedOPDS
        } else {
            opdsServers = [
                OPDSServer(
                    name: "古登堡计划 · 中文公版书",
                    feedURL: "https://www.gutenberg.org/ebooks/search.opds/?query=l.zh"
                ),
                OPDSServer(
                    name: "古登堡计划 · 全球公版书库",
                    feedURL: "https://www.gutenberg.org/ebooks/search.opds/"
                )
            ]
            saveOPDSServers()
        }
    }

    // MARK: - Bookshelf CRUD

    func addOrUpdateItem(_ item: MediaItem) {
        if let idx = items.firstIndex(where: { $0.id == item.id }) {
            items[idx] = item
        } else if let bookURL = item.bookURL, !bookURL.isEmpty,
                  let idx = items.firstIndex(where: { $0.bookURL == bookURL && $0.ruleSourceID == item.ruleSourceID }) {
            var existing = items[idx]
            existing.chapters = item.chapters.isEmpty ? existing.chapters : item.chapters
            existing.summary = item.summary.isEmpty ? existing.summary : item.summary
            existing.coverURL = item.coverURL ?? existing.coverURL
            items[idx] = existing
        } else {
            items.insert(item, at: 0)
        }
        saveLibrary()
    }

    func removeItem(_ item: MediaItem) {
        items.removeAll { $0.id == item.id }
        if let folder = item.localFolderName {
            let folderURL = booksDirectory.appendingPathComponent(folder, isDirectory: true)
            try? fileManager.removeItem(at: folderURL)
        }
        saveLibrary()
    }

    func updateProgress(itemID: String, chapterIndex: Int, pageIndex: Int = 0, scrollProgress: Double = 0) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[idx].lastChapterIndex = chapterIndex
        items[idx].lastPageIndex = pageIndex
        items[idx].lastScrollProgress = scrollProgress
        items[idx].lastReadAt = Date()
        saveLibrary()
    }

    func toggleFavorite(itemID: String) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[idx].isFavorite.toggle()
        saveLibrary()
    }

    func isInLibrary(bookURL: String, ruleSourceID: String) -> Bool {
        items.contains { $0.bookURL == bookURL && $0.ruleSourceID == ruleSourceID }
    }

    func findItem(id: String) -> MediaItem? {
        items.first { $0.id == id }
    }

    func localFileURL(for item: MediaItem, relativePath: String) -> URL? {
        guard let folder = item.localFolderName else { return nil }
        return booksDirectory.appendingPathComponent(folder, isDirectory: true).appendingPathComponent(relativePath)
    }

    // MARK: - Rules CRUD & Import

    func addOrUpdateRule(_ rule: RuleSource) {
        if let idx = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[idx] = rule
        } else {
            rules.insert(rule, at: 0)
        }
        saveRules()
    }

    func deleteRule(id: String) {
        rules.removeAll { $0.id == id }
        saveRules()
    }

    func toggleRuleEnabled(id: String) {
        guard let idx = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[idx].enabled.toggle()
        saveRules()
    }

    func rule(for id: String?) -> RuleSource? {
        guard let id else { return nil }
        return rules.first { $0.id == id }
    }

    /// Imports either InkVerse `[RuleSource]` / `RuleSource` OR Legado `[LegadoBookSource]` / `LegadoBookSource` JSON
    func importRules(from data: Data) throws -> Int {
        let decoder = JSONDecoder()

        if let list = try? decoder.decode([RuleSource].self, from: data), !list.isEmpty {
            for rule in list { addOrUpdateRule(rule) }
            return list.count
        }
        if let single = try? decoder.decode(RuleSource.self, from: data) {
            addOrUpdateRule(single)
            return 1
        }
        if let legadoList = try? decoder.decode([LegadoBookSource].self, from: data) {
            let converted = legadoList.compactMap { $0.toRuleSource() }
            if !converted.isEmpty {
                for rule in converted { addOrUpdateRule(rule) }
                return converted.count
            }
        }
        if let legadoSingle = try? decoder.decode(LegadoBookSource.self, from: data),
           let converted = legadoSingle.toRuleSource() {
            addOrUpdateRule(converted)
            return 1
        }

        throw NSError(
            domain: "InkVerse.RuleImport",
            code: 400,
            userInfo: [NSLocalizedDescriptionKey: "无法识别规则 JSON 格式（支持 InkVerse 规则与常见 Legado 书源 JSON）"]
        )
    }

    func exportRulesJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(rules),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    // MARK: - Custom Categories Management

    func category(for id: String?) -> BookCategory? {
        guard let id else { return nil }
        return categories.first { $0.id == id }
    }

    func addCategory(_ category: BookCategory) {
        categories.append(category)
        saveCategories()
    }

    func updateCategory(_ category: BookCategory) {
        guard let idx = categories.firstIndex(where: { $0.id == category.id }) else { return }
        categories[idx] = category
        saveCategories()
    }

    func deleteCategory(id: String) {
        categories.removeAll { $0.id == id }
        for i in items.indices where items[i].categoryID == id {
            items[i].categoryID = nil
        }
        saveCategories()
        saveLibrary()
    }

    func assignCategory(itemID: String, categoryID: String?) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[idx].categoryID = categoryID
        saveLibrary()
        if let cat = category(for: categoryID) {
            showToast("已归入「\(cat.name)」")
        } else {
            showToast("已移出分类")
        }
    }

    func updateItemMetadata(itemID: String, title: String, author: String, summary: String, categoryID: String?) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[idx].title = title
        items[idx].author = author
        items[idx].summary = summary
        items[idx].categoryID = categoryID
        saveLibrary()
    }

    // MARK: - Study Notes, Bookmarks, Flashcards & Focus Stats

    func addNote(_ note: StudyNote) {
        notes.insert(note, at: 0)
        saveNotes()
    }

    func updateNote(_ note: StudyNote) {
        guard let idx = notes.firstIndex(where: { $0.id == note.id }) else { return }
        notes[idx] = note
        saveNotes()
    }

    func deleteNote(id: String) {
        notes.removeAll { $0.id == id }
        saveNotes()
    }

    func notes(for bookID: String) -> [StudyNote] {
        notes.filter { $0.bookID == bookID }
    }

    func isBookmarked(bookID: String, chapterIndex: Int, pageIndex: Int = 0) -> Bool {
        bookmarks.contains {
            $0.bookID == bookID && $0.chapterIndex == chapterIndex && $0.pageIndex == pageIndex
        }
    }

    func toggleBookmark(bookID: String, chapterIndex: Int, pageIndex: Int = 0, title: String) {
        if let idx = bookmarks.firstIndex(where: {
            $0.bookID == bookID && $0.chapterIndex == chapterIndex && $0.pageIndex == pageIndex
        }) {
            bookmarks.remove(at: idx)
            showToast("已取消书签")
        } else {
            bookmarks.insert(
                BookmarkItem(bookID: bookID, chapterIndex: chapterIndex, pageIndex: pageIndex, title: title),
                at: 0
            )
            showToast("已添加书签")
        }
        saveBookmarks()
    }

    func bookmarks(for bookID: String) -> [BookmarkItem] {
        bookmarks.filter { $0.bookID == bookID }
    }

    func addFlashcard(_ card: FlashcardItem) {
        flashcards.insert(card, at: 0)
        saveFlashcards()
    }

    func toggleFlashcardMastered(id: String) {
        guard let idx = flashcards.firstIndex(where: { $0.id == id }) else { return }
        flashcards[idx].isMastered.toggle()
        saveFlashcards()
    }

    func deleteFlashcard(id: String) {
        flashcards.removeAll { $0.id == id }
        saveFlashcards()
    }

    var todayFocusMinutes: Int {
        studyStats.lastFocusDayKey == StudyStats.dayKey() ? studyStats.todayFocusMinutes : 0
    }

    func recordFocusSession(minutes: Int) {
        studyStats.recordFocus(minutes: minutes)
        saveStudyStats()
    }

    // MARK: - Backup & Restore (for WebDAV / Local Export)

    func createBackupData() throws -> Data {
        let payload = InkVerseBackupPayload(
            items: items,
            rules: rules,
            settings: settings,
            opdsServers: opdsServers,
            notes: notes,
            bookmarks: bookmarks,
            flashcards: flashcards,
            studyStats: studyStats,
            categories: categories
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(payload)
    }

    func restoreFromBackupData(_ data: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try decoder.decode(InkVerseBackupPayload.self, from: data)

        if let incomingCats = payload.categories {
            for cat in incomingCats where !categories.contains(where: { $0.id == cat.id }) {
                categories.append(cat)
            }
            saveCategories()
        }
        for incoming in payload.items {
            if let idx = items.firstIndex(where: { $0.id == incoming.id }) {
                items[idx].lastChapterIndex = incoming.lastChapterIndex
                items[idx].lastPageIndex = incoming.lastPageIndex
                items[idx].lastScrollProgress = incoming.lastScrollProgress
                items[idx].lastReadAt = incoming.lastReadAt
                items[idx].isFavorite = incoming.isFavorite
                items[idx].categoryID = incoming.categoryID
            } else if incoming.origin == .customRule || incoming.origin == .opds {
                items.append(incoming)
            }
        }
        for incomingRule in payload.rules {
            addOrUpdateRule(incomingRule)
        }
        settings = payload.settings
        for server in payload.opdsServers where !opdsServers.contains(where: { $0.feedURL == server.feedURL }) {
            opdsServers.append(server)
        }
        if let incomingNotes = payload.notes {
            for n in incomingNotes where !notes.contains(where: { $0.id == n.id }) {
                notes.append(n)
            }
            saveNotes()
        }
        if let incomingBookmarks = payload.bookmarks {
            for b in incomingBookmarks where !bookmarks.contains(where: { $0.id == b.id }) {
                bookmarks.append(b)
            }
            saveBookmarks()
        }
        if let incomingCards = payload.flashcards {
            for c in incomingCards where !flashcards.contains(where: { $0.id == c.id }) {
                flashcards.append(c)
            }
            saveFlashcards()
        }
        if let incomingStats = payload.studyStats {
            studyStats.totalFocusMinutes = max(studyStats.totalFocusMinutes, incomingStats.totalFocusMinutes)
            saveStudyStats()
        }

        saveLibrary()
        saveRules()
        saveSettings()
        saveOPDSServers()
    }

    // MARK: - Cache Management

    func calculateCacheSizeBytes() -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    func clearCache() {
        try? fileManager.removeItem(at: cacheDirectory)
        _ = cacheDirectory // recreate
        URLCache.shared.removeAllCachedResponses()
        ImageMemoryCache.shared.clear()
        showToast("已清理缓存")
    }

    func showToast(_ message: String) {
        toastMessage = message
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            if toastMessage == message {
                toastMessage = nil
            }
        }
    }

    // MARK: - Persistence Helpers

    func saveLibrary() { saveJSON(items, to: libraryFileURL) }
    func saveCategories() { saveJSON(categories, to: categoriesFileURL) }
    func saveRules() { saveJSON(rules, to: rulesFileURL) }
    func saveSettings() { saveJSON(settings, to: settingsFileURL) }
    func saveWebDAVConfig() { saveJSON(webDAVConfig, to: webDAVFileURL) }
    func saveOPDSServers() { saveJSON(opdsServers, to: opdsFileURL) }
    func saveNotes() { saveJSON(notes, to: notesFileURL) }
    func saveBookmarks() { saveJSON(bookmarks, to: bookmarksFileURL) }
    func saveFlashcards() { saveJSON(flashcards, to: flashcardsFileURL) }
    func saveStudyStats() { saveJSON(studyStats, to: studyStatsFileURL) }

    private func saveJSON<T: Encodable>(_ value: T, to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(value) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func loadJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }
}
