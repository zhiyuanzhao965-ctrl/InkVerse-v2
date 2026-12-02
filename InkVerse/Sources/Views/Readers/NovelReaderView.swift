import SwiftUI

struct NovelReaderView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    let item: MediaItem

    @State private var currentChapterIndex: Int
    @State private var currentParagraphIndex: Int
    @State private var pendingRestoreParagraph: Int?
    @State private var totalParagraphs: Int = 1
    @State private var chapterText: String = ""
    @State private var isLoading: Bool = false
    @State private var errorMessage: String?

    @State private var showHUD: Bool = false
    @State private var showTOC: Bool = false
    @State private var tocTab: Int = 0
    @State private var showSettings: Bool = false
    @State private var showLookupSheet: Bool = false
    @State private var showSearchSheet: Bool = false
    @State private var searchKeyword: String = ""
    @State private var tts = TTSManager.shared

    init(item: MediaItem) {
        self.item = item
        let clampedChapter = max(0, min(item.lastChapterIndex, max(0, item.chapters.count - 1)))
        _currentChapterIndex = State(initialValue: clampedChapter)
        _currentParagraphIndex = State(initialValue: max(0, item.lastPageIndex))
        _pendingRestoreParagraph = State(initialValue: item.lastPageIndex > 0 ? item.lastPageIndex : nil)
    }

    private var currentChapter: Chapter? {
        guard item.chapters.indices.contains(currentChapterIndex) else { return nil }
        return item.chapters[currentChapterIndex]
    }

    private var theme: NovelTheme {
        store.settings.novelTheme
    }

    private var isInBookshelf: Bool {
        if store.findItem(id: item.id) != nil { return true }
        if let bookURL = item.bookURL, !bookURL.isEmpty, let srcID = item.ruleSourceID {
            return store.isInLibrary(bookURL: bookURL, ruleSourceID: srcID)
        }
        return false
    }

    var body: some View {
        ZStack {
            theme.backgroundColor.ignoresSafeArea()

            // Main reading area with paragraph-level progress restoration
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: store.settings.paragraphSpacing) {
                        Color.clear.frame(height: 1).id("chapter-top")

                        if let ch = currentChapter {
                            Text(ch.title)
                                .font(readerFont(size: store.settings.fontSize + 4, weight: .bold))
                                .foregroundStyle(theme.textColor)
                                .padding(.bottom, 8)
                        }

                        if isLoading {
                            HStack {
                                Spacer()
                                ProgressView("正在加载章节...")
                                    .tint(theme.textColor)
                                Spacer()
                            }
                            .padding(.vertical, 60)
                        } else if let errorMessage {
                            VStack(spacing: 12) {
                                Text(errorMessage)
                                    .foregroundStyle(.red)
                                Button("重试") {
                                    Task { await loadCurrentChapter() }
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                        } else {
                            let paragraphs = parsedParagraphs

                            ForEach(Array(paragraphs.enumerated()), id: \.offset) { idx, para in
                                Text("　　" + para)
                                    .font(readerFont(size: store.settings.fontSize, weight: .regular))
                                    .foregroundStyle(theme.textColor)
                                    .lineSpacing(store.settings.lineSpacing)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                                    .id("para-\(idx)")
                                    .onAppear {
                                        if pendingRestoreParagraph == nil {
                                            currentParagraphIndex = idx
                                            totalParagraphs = max(1, paragraphs.count)
                                            persistProgress()
                                        }
                                    }
                            }

                            HStack(spacing: 16) {
                                Button {
                                    goToChapter(currentChapterIndex - 1)
                                } label: {
                                    Label("上一章", systemImage: "chevron.left")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .disabled(currentChapterIndex <= 0)

                                Button {
                                    goToChapter(currentChapterIndex + 1)
                                } label: {
                                    Label("下一章", systemImage: "chevron.right")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(currentChapterIndex >= item.chapters.count - 1)
                            }
                            .padding(.top, 28)
                            .padding(.bottom, 44)
                        }
                    }
                    .padding(.horizontal, store.settings.horizontalPadding)
                    .padding(.top, 24)
                }
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showHUD.toggle()
                    }
                }
                .onChange(of: chapterText) { _, newText in
                    guard !newText.isEmpty else { return }
                    let count = parsedParagraphs.count
                    totalParagraphs = max(1, count)
                    if let target = pendingRestoreParagraph, target > 0, target < count {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                            proxy.scrollTo("para-\(target)", anchor: .top)
                            currentParagraphIndex = target
                            pendingRestoreParagraph = nil
                        }
                    } else {
                        pendingRestoreParagraph = nil
                        proxy.scrollTo("chapter-top", anchor: .top)
                    }
                }
            }

            if showHUD {
                VStack {
                    topBar
                    Spacer()
                    bottomBar
                }
                .transition(.opacity)
            }
        }
        .preferredColorScheme(theme.colorScheme)
        .statusBarHidden(!showHUD)
        .task(id: currentChapterIndex) {
            await loadCurrentChapter()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                persistProgress()
            }
        }
        .sheet(isPresented: $showTOC) {
            tocSheet
        }
        .sheet(isPresented: $showSettings) {
            settingsSheet
                .presentationDetents([.medium])
        }
        .sheet(isPresented: $showLookupSheet) {
            QuickLookupSheet(
                sourceBookID: item.id,
                sourceBookTitle: item.title,
                sourceLocation: currentChapter?.title ?? "第 \(currentChapterIndex + 1) 章"
            )
        }
        .sheet(isPresented: $showSearchSheet) {
            inBookSearchSheet
        }
        .onDisappear {
            persistProgress()
            tts.stop()
        }
    }

    private var parsedParagraphs: [String] {
        chapterText
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func persistProgress() {
        let fraction = totalParagraphs > 1
            ? min(max(Double(currentParagraphIndex) / Double(totalParagraphs - 1), 0), 1)
            : 0
        if store.findItem(id: item.id) != nil {
            store.updateProgress(
                itemID: item.id,
                chapterIndex: currentChapterIndex,
                pageIndex: currentParagraphIndex,
                scrollProgress: fraction
            )
        } else if let bookURL = item.bookURL, !bookURL.isEmpty,
                  let existing = store.items.first(where: { $0.bookURL == bookURL && $0.ruleSourceID == item.ruleSourceID }) {
            store.updateProgress(
                itemID: existing.id,
                chapterIndex: currentChapterIndex,
                pageIndex: currentParagraphIndex,
                scrollProgress: fraction
            )
        }
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            Button {
                persistProgress()
                tts.stop()
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.title3.weight(.semibold))
                    .padding(8)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let ch = currentChapter {
                    Text(ch.title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if !isInBookshelf {
                Button {
                    var toSave = item
                    toSave.lastChapterIndex = currentChapterIndex
                    toSave.lastPageIndex = currentParagraphIndex
                    toSave.lastReadAt = Date()
                    store.addOrUpdateItem(toSave)
                    store.showToast("已加入书架")
                } label: {
                    Image(systemName: "plus.circle")
                        .padding(6)
                }
            }
            Button {
                showSearchSheet = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .padding(6)
            }
            Button {
                showLookupSheet = true
            } label: {
                Image(systemName: "text.book.closed")
                    .padding(6)
            }
            Button {
                store.toggleBookmark(
                    bookID: item.id,
                    chapterIndex: currentChapterIndex,
                    title: currentChapter?.title ?? "第 \(currentChapterIndex + 1) 章"
                )
            } label: {
                let marked = store.isBookmarked(bookID: item.id, chapterIndex: currentChapterIndex)
                Image(systemName: marked ? "bookmark.fill" : "bookmark")
                    .padding(6)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, ignoresSafeAreaEdges: .top)
    }

    private var bottomBar: some View {
        VStack(spacing: 12) {
            if tts.isSpeaking {
                HStack(spacing: 12) {
                    Image(systemName: "waveform")
                        .foregroundStyle(Color.accentColor)
                    Text(tts.isPaused ? "听书已暂停" : "正在朗读本章...")
                        .font(.caption)
                    Spacer()
                    Button(tts.isPaused ? "继续" : "暂停") {
                        tts.togglePause()
                    }
                    .font(.caption.bold())
                    Button("停止") {
                        tts.stop()
                    }
                    .font(.caption)
                    .foregroundStyle(.red)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            if item.chapters.count > 1 {
                HStack {
                    Text("\(currentChapterIndex + 1)")
                        .font(.caption.monospacedDigit())
                    Slider(
                        value: Binding(
                            get: { Double(currentChapterIndex) },
                            set: {
                                let target = Int($0.rounded())
                                if target != currentChapterIndex {
                                    currentParagraphIndex = 0
                                    pendingRestoreParagraph = nil
                                    currentChapterIndex = target
                                }
                            }
                        ),
                        in: 0...Double(max(1, item.chapters.count - 1)),
                        step: 1
                    )
                    Text("\(item.chapters.count)")
                        .font(.caption.monospacedDigit())
                }
            }

            HStack {
                Button {
                    showTOC = true
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "list.bullet")
                        Text("目录").font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                }

                Button {
                    toggleTTS()
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tts.isSpeaking ? "headphones.circle.fill" : "headphones")
                        Text(tts.isSpeaking ? "停止" : "听书").font(.caption2)
                    }
                    .foregroundStyle(tts.isSpeaking ? Color.accentColor : .primary)
                    .frame(maxWidth: .infinity)
                }

                Button {
                    goToChapter(currentChapterIndex - 1)
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "backward.frame")
                        Text("上一章").font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(currentChapterIndex <= 0)

                Button {
                    goToChapter(currentChapterIndex + 1)
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "forward.frame")
                        Text("下一章").font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(currentChapterIndex >= item.chapters.count - 1)

                Button {
                    showSettings = true
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "textformat.size")
                        Text("排版").font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, ignoresSafeAreaEdges: .bottom)
    }

    private func toggleTTS() {
        if tts.isSpeaking {
            tts.stop()
        } else {
            let textToRead = chapterText
            guard !textToRead.isEmpty else { return }
            tts.speak(text: textToRead) {
                if currentChapterIndex + 1 < item.chapters.count {
                    goToChapter(currentChapterIndex + 1)
                }
            }
        }
    }

    private var inBookSearchSheet: some View {
        let trimmed = searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches: [(Chapter, String)] = {
            guard !trimmed.isEmpty else { return [] }
            var found: [(Chapter, String)] = []
            for ch in item.chapters {
                if found.count >= 40 { break }
                if ch.title.localizedCaseInsensitiveContains(trimmed) {
                    found.append((ch, ch.title))
                    continue
                }
                if let url = store.localFileURL(for: item, relativePath: ch.url),
                   let content = try? String(contentsOf: url, encoding: .utf8),
                   let range = content.range(of: trimmed, options: .caseInsensitive) {
                    let start = content.index(range.lowerBound, offsetBy: -20, limitedBy: content.startIndex) ?? content.startIndex
                    let end = content.index(range.upperBound, offsetBy: 45, limitedBy: content.endIndex) ?? content.endIndex
                    let snippet = String(content[start..<end]).replacingOccurrences(of: "\n", with: " ")
                    found.append((ch, "...\(snippet)..."))
                } else if ch.index == currentChapterIndex,
                          let range = chapterText.range(of: trimmed, options: .caseInsensitive) {
                    let start = chapterText.index(range.lowerBound, offsetBy: -20, limitedBy: chapterText.startIndex) ?? chapterText.startIndex
                    let end = chapterText.index(range.upperBound, offsetBy: 45, limitedBy: chapterText.endIndex) ?? chapterText.endIndex
                    let snippet = String(chapterText[start..<end]).replacingOccurrences(of: "\n", with: " ")
                    found.append((ch, "...\(snippet)..."))
                }
            }
            return found
        }()

        return NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("输入关键词检索全书章节与正文...", text: $searchKeyword)
                }
                .padding(10)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                .padding()

                if trimmed.isEmpty {
                    ContentUnavailableView("书内全文检索", systemImage: "doc.text.magnifyingglass", description: Text("快速定位人物、术语或知识点所在的章节"))
                } else if matches.isEmpty {
                    ContentUnavailableView("未找到匹配内容", systemImage: "magnifyingglass")
                } else {
                    List(Array(matches.enumerated()), id: \.offset) { _, pair in
                        Button {
                            currentParagraphIndex = 0
                            pendingRestoreParagraph = nil
                            currentChapterIndex = pair.0.index
                            showSearchSheet = false
                            showHUD = false
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(pair.0.title)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.primary)
                                Text(pair.1)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("书内查找")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { showSearchSheet = false }
                }
            }
        }
    }

    private var tocSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("面板", selection: $tocTab) {
                    Text("目录 (\(item.chapters.count))").tag(0)
                    Text("书签 (\(store.bookmarks(for: item.id).count))").tag(1)
                }
                .pickerStyle(.segmented)
                .padding()

                if tocTab == 0 {
                    List(item.chapters) { chapter in
                        Button {
                            currentParagraphIndex = 0
                            pendingRestoreParagraph = nil
                            currentChapterIndex = chapter.index
                            showTOC = false
                            showHUD = false
                        } label: {
                            HStack {
                                Text(chapter.title)
                                    .foregroundStyle(chapter.index == currentChapterIndex ? Color.accentColor : .primary)
                                    .lineLimit(1)
                                Spacer()
                                if chapter.index == currentChapterIndex {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                } else {
                    let bms = store.bookmarks(for: item.id)
                    if bms.isEmpty {
                        ContentUnavailableView("暂无书签", systemImage: "bookmark")
                    } else {
                        List(bms) { bm in
                            Button {
                                currentParagraphIndex = 0
                                pendingRestoreParagraph = nil
                                currentChapterIndex = bm.chapterIndex
                                showTOC = false
                                showHUD = false
                            } label: {
                                HStack {
                                    Image(systemName: "bookmark.fill").foregroundStyle(Color.accentColor)
                                    Text(bm.title).foregroundStyle(.primary)
                                    Spacer()
                                    Text(bm.createdAt, style: .date)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .listStyle(.plain)
                    }
                }
            }
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { showTOC = false }
                }
            }
        }
    }

    private var settingsSheet: some View {
        @Bindable var bindableStore = store
        return NavigationStack {
            Form {
                Section("阅读主题") {
                    HStack(spacing: 12) {
                        ForEach(NovelTheme.allCases) { t in
                            Button {
                                bindableStore.settings.novelTheme = t
                                store.saveSettings()
                            } label: {
                                VStack(spacing: 6) {
                                    Circle()
                                        .fill(t.backgroundColor)
                                        .overlay(
                                            Circle().stroke(
                                                store.settings.novelTheme == t ? Color.accentColor : Color.gray.opacity(0.4),
                                                lineWidth: store.settings.novelTheme == t ? 3 : 1
                                            )
                                        )
                                        .frame(width: 38, height: 38)
                                    Text(t.displayName)
                                        .font(.caption)
                                        .foregroundStyle(.primary)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("字体与间距") {
                    HStack {
                        Text("字号 \(Int(store.settings.fontSize))")
                        Slider(value: $bindableStore.settings.fontSize, in: 13...30, step: 1)
                            .onChange(of: store.settings.fontSize) { _, _ in store.saveSettings() }
                    }
                    HStack {
                        Text("行距 \(Int(store.settings.lineSpacing))")
                        Slider(value: $bindableStore.settings.lineSpacing, in: 4...22, step: 1)
                            .onChange(of: store.settings.lineSpacing) { _, _ in store.saveSettings() }
                    }
                    HStack {
                        Text("边距 \(Int(store.settings.horizontalPadding))")
                        Slider(value: $bindableStore.settings.horizontalPadding, in: 10...36, step: 2)
                            .onChange(of: store.settings.horizontalPadding) { _, _ in store.saveSettings() }
                    }
                    Toggle("使用衬线体 (宋体风格)", isOn: $bindableStore.settings.useSerifFont)
                        .onChange(of: store.settings.useSerifFont) { _, _ in store.saveSettings() }
                }

                Section("语音听书") {
                    HStack {
                        Text(String(format: "语速 %.1fx", store.settings.ttsRate / 0.5))
                        Slider(value: $bindableStore.settings.ttsRate, in: 0.35...0.72, step: 0.03)
                            .onChange(of: store.settings.ttsRate) { _, newVal in
                                tts.rate = Float(newVal)
                                store.saveSettings()
                            }
                    }
                }
            }
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showSettings = false }
                }
            }
        }
    }

    private func readerFont(size: Double, weight: Font.Weight) -> Font {
        .system(size: size, weight: weight, design: store.settings.useSerifFont ? .serif : .default)
    }

    private func goToChapter(_ index: Int) {
        guard item.chapters.indices.contains(index) else { return }
        currentParagraphIndex = 0
        pendingRestoreParagraph = nil
        currentChapterIndex = index
    }

    @MainActor
    private func loadCurrentChapter() async {
        guard let chapter = currentChapter else {
            chapterText = ""
            return
        }

        persistProgress()
        errorMessage = nil

        if let inline = chapter.localText {
            chapterText = inline
            return
        }

        if let localURL = store.localFileURL(for: item, relativePath: chapter.url),
           FileManager.default.fileExists(atPath: localURL.path) {
            if let text = try? String(contentsOf: localURL, encoding: .utf8) {
                chapterText = text
                return
            }
        }

        let cacheKey = "\(item.id)_ch_\(chapter.index).txt"
        let cacheURL = store.cacheDirectory.appendingPathComponent(cacheKey)
        if let cached = try? String(contentsOf: cacheURL, encoding: .utf8), !cached.isEmpty {
            chapterText = cached
            return
        }

        guard let rule = store.rule(for: item.ruleSourceID) else {
            errorMessage = "未找到对应的书源规则"
            return
        }

        isLoading = true
        do {
            let text = try await RuleEngine.shared.fetchNovelChapterText(chapterURL: chapter.url, using: rule)
            try? text.write(to: cacheURL, atomically: true, encoding: .utf8)
            chapterText = text
            isLoading = false
        } catch {
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }
}
