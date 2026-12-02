import PDFKit
import SwiftUI
import Vision

enum PDFReadingMode: String, CaseIterable, Identifiable {
    case verticalContinuous = "连续竖滑"
    case horizontalLTR = "水平翻页 (左→右)"
    case horizontalRTL = "水平翻页 (右→左)"

    var id: String { rawValue }
}

struct PDFOutlineEntry: Identifiable {
    let id = UUID()
    let title: String
    let pageIndex: Int
    let level: Int
}

struct PDFSearchMatch: Identifiable {
    let id = UUID()
    let pageIndex: Int
    let snippet: String
    let isFromOCR: Bool
}

struct PDFReaderView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    let item: MediaItem

    @State private var document: PDFDocument?
    @State private var currentPageIndex: Int
    @State private var totalPages: Int = 1
    @State private var readingMode: PDFReadingMode = .verticalContinuous
    @State private var darkBackground: Bool = false

    @State private var showHUD: Bool = false
    @State private var showOutline: Bool = false
    @State private var outlineTab: Int = 0 // 0: 目录, 1: 书签
    @State private var showSettings: Bool = false
    @State private var showLookupSheet: Bool = false
    @State private var showSearchSheet: Bool = false
    @State private var pdfSearchQuery: String = ""
    @State private var pdfSearchResults: [PDFSearchMatch] = []
    @State private var isSearchingPDF: Bool = false
    @State private var enableOCRSearch: Bool = true
    @State private var ocrProgressText: String = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var outlineEntries: [PDFOutlineEntry] = []

    @State private var jumpTrigger: Int = 0

    init(item: MediaItem) {
        self.item = item
        _currentPageIndex = State(initialValue: max(0, item.lastPageIndex))
    }

    var body: some View {
        ZStack {
            (darkBackground ? Color.black : Color(.systemGroupedBackground))
                .ignoresSafeArea()

            if let document {
                PDFKitRepresentedView(
                    document: document,
                    currentPageIndex: $currentPageIndex,
                    readingMode: readingMode,
                    darkBackground: darkBackground,
                    jumpTrigger: jumpTrigger,
                    onSingleTap: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showHUD.toggle()
                        }
                    }
                )
                .ignoresSafeArea()
            } else {
                ContentUnavailableView(
                    "无法打开 PDF 文件",
                    systemImage: "doc.fill",
                    description: Text("该 PDF 可能已损坏或已从本地移除。")
                )
            }

            if !showHUD && document != nil {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text("\(min(currentPageIndex + 1, totalPages)) / \(totalPages)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.6), in: Capsule())
                            .padding(12)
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
        .preferredColorScheme(darkBackground ? .dark : nil)
        .statusBarHidden(!showHUD)
        .onAppear {
            loadPDF()
        }
        .onChange(of: currentPageIndex) { _, newValue in
            savePDFProgress(page: newValue)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                savePDFProgress(page: currentPageIndex)
            }
        }
        .onDisappear {
            searchTask?.cancel()
            savePDFProgress(page: currentPageIndex)
        }
        .sheet(isPresented: $showOutline) {
            outlineDrawerSheet
        }
        .sheet(isPresented: $showSettings) {
            settingsSheet
                .presentationDetents([.medium])
        }
        .sheet(isPresented: $showLookupSheet) {
            QuickLookupSheet(
                sourceBookID: item.id,
                sourceBookTitle: item.title,
                sourceLocation: "第 \(currentPageIndex + 1) 页"
            )
        }
        .sheet(isPresented: $showSearchSheet) {
            pdfSearchSheet
        }
    }

    private func savePDFProgress(page: Int) {
        let clamped = min(max(0, page), max(0, totalPages - 1))
        let fraction = totalPages > 1 ? Double(clamped) / Double(totalPages - 1) : 0
        store.updateProgress(
            itemID: item.id,
            chapterIndex: 0,
            pageIndex: clamped,
            scrollProgress: fraction
        )
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            Button {
                savePDFProgress(page: currentPageIndex)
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
                Text("第 \(min(currentPageIndex + 1, totalPages)) / \(totalPages) 页")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button { showSearchSheet = true } label: {
                Image(systemName: "magnifyingglass")
                    .padding(6)
            }
            Button { showLookupSheet = true } label: {
                Image(systemName: "text.book.closed")
                    .padding(6)
            }
            Button {
                store.toggleBookmark(
                    bookID: item.id,
                    chapterIndex: 0,
                    pageIndex: currentPageIndex,
                    title: "第 \(currentPageIndex + 1) 页"
                )
            } label: {
                let marked = store.isBookmarked(bookID: item.id, chapterIndex: 0, pageIndex: currentPageIndex)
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
            if totalPages > 1 {
                HStack {
                    Text("\(min(currentPageIndex + 1, totalPages))")
                        .font(.caption.monospacedDigit())
                    Slider(
                        value: Binding(
                            get: { Double(currentPageIndex) },
                            set: { newVal in
                                let target = Int(newVal.rounded())
                                if target != currentPageIndex {
                                    currentPageIndex = target
                                    jumpTrigger += 1
                                }
                            }
                        ),
                        in: 0...Double(max(1, totalPages - 1)),
                        step: 1
                    )
                    Text("\(totalPages)")
                        .font(.caption.monospacedDigit())
                }
            }

            HStack {
                Button { showOutline = true } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "list.bullet")
                        Text("目录/书签").font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                }

                Button {
                    if currentPageIndex > 0 {
                        currentPageIndex -= 1
                        jumpTrigger += 1
                    }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "chevron.left.circle")
                        Text("上一页").font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(currentPageIndex <= 0)

                Button {
                    if currentPageIndex < totalPages - 1 {
                        currentPageIndex += 1
                        jumpTrigger += 1
                    }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "chevron.right.circle")
                        Text("下一页").font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(currentPageIndex >= totalPages - 1)

                Button { showSettings = true } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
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

    private var outlineDrawerSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("面板", selection: $outlineTab) {
                    Text("PDF 目录").tag(0)
                    Text("书签 (\(store.bookmarks(for: item.id).count))").tag(1)
                }
                .pickerStyle(.segmented)
                .padding()

                if outlineTab == 0 {
                    if outlineEntries.isEmpty {
                        ContentUnavailableView(
                            "该 PDF 无内置目录",
                            systemImage: "list.bullet",
                            description: Text("可使用底部滑块或右上角全文/OCR 搜索快速跳转。")
                        )
                    } else {
                        List(outlineEntries) { entry in
                            Button {
                                currentPageIndex = entry.pageIndex
                                jumpTrigger += 1
                                showOutline = false
                                showHUD = false
                            } label: {
                                HStack {
                                    Text(entry.title)
                                        .padding(.leading, CGFloat(min(entry.level, 4) * 14))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text("P.\(entry.pageIndex + 1)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .listStyle(.plain)
                    }
                } else {
                    let bms = store.bookmarks(for: item.id)
                    if bms.isEmpty {
                        ContentUnavailableView("暂无书签", systemImage: "bookmark")
                    } else {
                        List(bms) { bm in
                            Button {
                                currentPageIndex = bm.pageIndex
                                jumpTrigger += 1
                                showOutline = false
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
                    Button("关闭") { showOutline = false }
                }
            }
        }
    }

    // MARK: - PDF Full-Text + Vision OCR Search Sheet

    private var pdfSearchSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        TextField("搜索 PDF 文本或扫描图片文字...", text: $pdfSearchQuery)
                            .textFieldStyle(.roundedBorder)
                            .submitLabel(.search)
                            .onSubmit { runPDFSearch() }

                        if isSearchingPDF {
                            Button("停止") {
                                searchTask?.cancel()
                                isSearchingPDF = false
                                ocrProgressText = ""
                            }
                            .buttonStyle(.bordered)
                        } else {
                            Button("搜索") { runPDFSearch() }
                                .buttonStyle(.borderedProminent)
                                .disabled(pdfSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }

                    Toggle(isOn: $enableOCRSearch) {
                        HStack(spacing: 6) {
                            Image(systemName: "text.viewfinder")
                                .foregroundStyle(Color.accentColor)
                            Text("扫描图片页自动 OCR 识别（支持中英文并缓存）")
                                .font(.caption)
                        }
                    }
                    .toggleStyle(.switch)
                }
                .padding()

                if isSearchingPDF && !ocrProgressText.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(ocrProgressText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                }

                if pdfSearchResults.isEmpty && !isSearchingPDF {
                    ContentUnavailableView(
                        pdfSearchQuery.isEmpty ? "PDF 全文与 OCR 检索" : "未找到匹配内容",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("同时支持文字型 PDF 极速搜索与纯图片扫描 PDF 的本地 Vision OCR 识别，识别结果会自动缓存。")
                    )
                } else {
                    List(pdfSearchResults) { match in
                        Button {
                            currentPageIndex = match.pageIndex
                            jumpTrigger += 1
                            showSearchSheet = false
                            showHUD = false
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text("第 \(match.pageIndex + 1) 页")
                                        .font(.caption.bold())
                                        .foregroundStyle(Color.accentColor)
                                    if match.isFromOCR {
                                        Text("OCR")
                                            .font(.caption2.bold())
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Color.orange, in: Capsule())
                                    }
                                }
                                Text(match.snippet)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("PDF 内查找 (含 OCR)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        searchTask?.cancel()
                        showSearchSheet = false
                    }
                }
            }
        }
    }

    private func runPDFSearch() {
        let q = pdfSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let doc = document else { return }

        searchTask?.cancel()
        isSearchingPDF = true
        pdfSearchResults = []
        ocrProgressText = "正在检索 PDF 文本..."

        let pageCount = doc.pageCount
        let bookID = item.id
        let cacheDir = store.cacheDirectory
        let useOCR = enableOCRSearch

        searchTask = Task.detached(priority: .userInitiated) {
            var matchedPages = Set<Int>()

            for idx in 0..<pageCount {
                if Task.isCancelled { break }
                guard let page = doc.page(at: idx) else { continue }

                let nativeText = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                var searchableText = nativeText
                var usedOCR = false

                if nativeText.count < 15 && useOCR {
                    await MainActor.run {
                        ocrProgressText = "正在 OCR 识别扫描页 \(idx + 1) / \(pageCount)..."
                    }
                    let ocrCacheURL = cacheDir.appendingPathComponent("ocr_\(bookID)_p\(idx).txt")
                    if let cached = try? String(contentsOf: ocrCacheURL, encoding: .utf8), !cached.isEmpty {
                        searchableText = cached
                        usedOCR = true
                    } else if let recognized = Self.recognizeTextOnPage(page), !recognized.isEmpty {
                        try? recognized.write(to: ocrCacheURL, atomically: true, encoding: .utf8)
                        searchableText = recognized
                        usedOCR = true
                    }
                }

                if !searchableText.isEmpty,
                   let range = searchableText.range(of: q, options: .caseInsensitive),
                   !matchedPages.contains(idx) {
                    matchedPages.insert(idx)
                    let start = searchableText.index(range.lowerBound, offsetBy: -22, limitedBy: searchableText.startIndex) ?? searchableText.startIndex
                    let end = searchableText.index(range.upperBound, offsetBy: 48, limitedBy: searchableText.endIndex) ?? searchableText.endIndex
                    let snippet = "...\(String(searchableText[start..<end]).replacingOccurrences(of: "\n", with: " "))..."
                    let match = PDFSearchMatch(pageIndex: idx, snippet: snippet, isFromOCR: usedOCR)
                    await MainActor.run {
                        pdfSearchResults.append(match)
                    }
                }
            }

            await MainActor.run {
                isSearchingPDF = false
                ocrProgressText = ""
            }
        }
    }

    private nonisolated static func recognizeTextOnPage(_ page: PDFPage) -> String? {
        let thumb = page.thumbnail(of: CGSize(width: 1400, height: 1980), for: .mediaBox)
        guard let cgImage = thumb.cgImage else { return nil }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return lines.joined(separator: "\n")
        } catch {
            return nil
        }
    }

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                Section("翻页模式") {
                    Picker("阅读方向", selection: $readingMode) {
                        ForEach(PDFReadingMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                }
                Section("显示") {
                    Toggle("深色背景", isOn: $darkBackground)
                }
            }
            .navigationTitle("PDF 阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showSettings = false }
                }
            }
        }
    }

    private func loadPDF() {
        let relPath = item.chapters.first?.url ?? "document.pdf"
        guard let url = store.localFileURL(for: item, relativePath: relPath),
              let doc = PDFDocument(url: url) else {
            return
        }
        document = doc
        totalPages = max(1, doc.pageCount)
        let savedPage = store.findItem(id: item.id)?.lastPageIndex ?? item.lastPageIndex
        currentPageIndex = min(max(0, savedPage), totalPages - 1)
        outlineEntries = extractOutline(from: doc)
        jumpTrigger += 1
    }

    private func extractOutline(from doc: PDFDocument) -> [PDFOutlineEntry] {
        guard let root = doc.outlineRoot else { return [] }
        var result: [PDFOutlineEntry] = []

        func walk(_ node: PDFOutline, level: Int) {
            for i in 0..<node.numberOfChildren {
                guard let child = node.child(at: i) else { continue }
                if let label = child.label, !label.isEmpty,
                   let page = child.destination?.page {
                    let idx = doc.index(for: page)
                    if idx != NSNotFound {
                        result.append(PDFOutlineEntry(title: label, pageIndex: idx, level: level))
                    }
                }
                walk(child, level: level + 1)
            }
        }

        walk(root, level: 0)
        return result
    }
}

private struct PDFKitRepresentedView: UIViewRepresentable {
    let document: PDFDocument
    @Binding var currentPageIndex: Int
    let readingMode: PDFReadingMode
    let darkBackground: Bool
    let jumpTrigger: Int
    let onSingleTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.document = document
        pdfView.autoScales = true
        pdfView.displayBox = .mediaBox
        applyMode(to: pdfView)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap))
        tap.cancelsTouchesInView = false
        pdfView.addGestureRecognizer(tap)

        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.pageChanged(_:)),
            name: .PDFViewPageChanged,
            object: pdfView
        )

        let targetPageIndex = currentPageIndex
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            if let page = document.page(at: targetPageIndex) {
                pdfView.go(to: page)
            }
            context.coordinator.hasCompletedInitialJump = true
        }
        return pdfView
    }

    func updateUIView(_ pdfView: PDFView, context: Context) {
        context.coordinator.parent = self
        if pdfView.document !== document {
            pdfView.document = document
        }
        applyMode(to: pdfView)

        if context.coordinator.lastJumpTrigger != jumpTrigger {
            context.coordinator.lastJumpTrigger = jumpTrigger
            let targetIndex = currentPageIndex
            if let page = document.page(at: targetIndex), pdfView.currentPage != page {
                pdfView.go(to: page)
            }
        }
    }

    private func applyMode(to pdfView: PDFView) {
        pdfView.backgroundColor = darkBackground ? .black : .systemGroupedBackground
        switch readingMode {
        case .verticalContinuous:
            pdfView.displayMode = .singlePageContinuous
            pdfView.displayDirection = .vertical
            pdfView.displaysRTL = false
            pdfView.usePageViewController(false)
        case .horizontalLTR:
            pdfView.displayMode = .singlePage
            pdfView.displayDirection = .horizontal
            pdfView.displaysRTL = false
            pdfView.usePageViewController(true)
        case .horizontalRTL:
            pdfView.displayMode = .singlePage
            pdfView.displayDirection = .horizontal
            pdfView.displaysRTL = true
            pdfView.usePageViewController(true)
        }
    }

    final class Coordinator: NSObject {
        var parent: PDFKitRepresentedView
        var lastJumpTrigger: Int = -1
        var hasCompletedInitialJump: Bool = false

        init(_ parent: PDFKitRepresentedView) {
            self.parent = parent
        }

        @objc func handleTap() {
            parent.onSingleTap()
        }

        @objc func pageChanged(_ notification: Notification) {
            guard hasCompletedInitialJump,
                  let pdfView = notification.object as? PDFView,
                  let page = pdfView.currentPage,
                  let doc = pdfView.document else { return }
            let idx = doc.index(for: page)
            if idx != NSNotFound && idx != parent.currentPageIndex {
                DispatchQueue.main.async {
                    self.parent.currentPageIndex = idx
                }
            }
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }
}
