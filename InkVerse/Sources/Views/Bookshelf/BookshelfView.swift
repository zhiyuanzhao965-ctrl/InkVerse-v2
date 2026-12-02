import SwiftUI
import UniformTypeIdentifiers

struct BookshelfView: View {
    @Environment(LibraryStore.self) private var store

    @State private var selectedFilter: ShelfFilter = .all
    @State private var sortOrder: ShelfSortOrder = .lastRead
    @State private var searchText: String = ""
    @State private var isGridLayout: Bool = true
    @State private var showFileImporter: Bool = false
    @State private var showCategoryManager: Bool = false
    @State private var isImporting: Bool = false
    @State private var importError: String?
    @State private var activeReaderItem: MediaItem?
    @State private var detailItem: MediaItem?

    enum ShelfFilter: Hashable {
        case all
        case favorite
        case uncategorized
        case category(String)
    }

    enum ShelfSortOrder: String, CaseIterable, Identifiable {
        case lastRead = "最近阅读"
        case recentlyAdded = "最近添加"
        case titleAsc = "书名排序"
        var id: String { rawValue }
    }

    private var mostRecentBook: MediaItem? {
        store.items
            .filter { $0.lastReadAt != nil }
            .sorted { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) }
            .first
    }

    private var filteredItems: [MediaItem] {
        let base = store.items.filter { item in
            let matchesFilter: Bool
            switch selectedFilter {
            case .all:
                matchesFilter = true
            case .favorite:
                matchesFilter = item.isFavorite
            case .uncategorized:
                matchesFilter = item.categoryID == nil || store.category(for: item.categoryID) == nil
            case .category(let catID):
                matchesFilter = item.categoryID == catID
            }

            let matchesSearch = searchText.isEmpty
                || item.title.localizedCaseInsensitiveContains(searchText)
                || item.author.localizedCaseInsensitiveContains(searchText)
                || item.summary.localizedCaseInsensitiveContains(searchText)
            return matchesFilter && matchesSearch
        }

        switch sortOrder {
        case .lastRead:
            return base.sorted {
                let d1 = $0.lastReadAt ?? $0.addedAt
                let d2 = $1.lastReadAt ?? $1.addedAt
                return d1 > d2
            }
        case .recentlyAdded:
            return base.sorted { $0.addedAt > $1.addedAt }
        case .titleAsc:
            return base.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    private let gridColumns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        NavigationStack {
            Group {
                if store.items.isEmpty {
                    emptyStateView
                } else {
                    ScrollView {
                        VStack(spacing: 14) {
                            // Continue Reading Hero Card
                            if searchText.isEmpty, selectedFilter == .all, let recent = mostRecentBook {
                                continueReadingCard(for: recent)
                                    .padding(.horizontal)
                            }

                            // Horizontal Custom Category Pill Bar
                            categoryBar

                            if filteredItems.isEmpty {
                                ContentUnavailableView {
                                    Label("当前分类下暂无书籍", systemImage: "folder")
                                } description: {
                                    Text("点击右上角 + 导入新书，或长按其他书籍将其「移动到分类」。")
                                } actions: {
                                    Button("导入到此分类") {
                                        showFileImporter = true
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                                .padding(.top, 36)
                            } else if isGridLayout {
                                LazyVGrid(columns: gridColumns, spacing: 18) {
                                    ForEach(filteredItems) { item in
                                        gridCard(for: item)
                                    }
                                }
                                .padding(.horizontal)
                            } else {
                                LazyVStack(spacing: 10) {
                                    ForEach(filteredItems) { item in
                                        listRow(for: item)
                                    }
                                }
                                .padding(.horizontal)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            }
            .navigationTitle("书库")
            .searchable(text: $searchText, prompt: "搜索书名、作者或简介")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("排序方式", selection: $sortOrder) {
                            ForEach(ShelfSortOrder.allCases) { order in
                                Text(order.rawValue).tag(order)
                            }
                        }
                        Divider()
                        Button {
                            isGridLayout.toggle()
                        } label: {
                            Label(isGridLayout ? "切换为列表视图" : "切换为网格视图", systemImage: isGridLayout ? "list.bullet" : "square.grid.2x2")
                        }
                        Button {
                            showCategoryManager = true
                        } label: {
                            Label("管理自定义分类", systemImage: "folder.badge.gearshape")
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("导入", systemImage: "plus")
                    }
                    .disabled(isImporting)
                }
            }
            .overlay {
                if isImporting {
                    ZStack {
                        Color.black.opacity(0.25).ignoresSafeArea()
                        ProgressView("正在解析文档...")
                            .padding(20)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }
            .sheet(isPresented: $showFileImporter) {
                DocumentPicker(contentTypes: [.item], allowsMultipleSelection: true) { urls in
                    importURLs(urls)
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showCategoryManager) {
                CategoryManagerView()
            }
            .alert("导入失败", isPresented: Binding(
                get: { importError != nil },
                set: { if !$0 { importError = nil } }
            )) {
                Button("好", role: .cancel) { importError = nil }
            } message: {
                Text(importError ?? "")
            }
            .fullScreenCover(item: $activeReaderItem) { item in
                let latest = store.findItem(id: item.id) ?? item
                if latest.origin == .localPDF {
                    PDFReaderView(item: latest)
                } else {
                    NovelReaderView(item: latest)
                }
            }
            .sheet(item: $detailItem) { item in
                NavigationStack {
                    MediaDetailView(item: item) { selectedChapterIndex in
                        var updated = store.findItem(id: item.id) ?? item
                        if updated.origin == .localPDF {
                            updated.lastPageIndex = selectedChapterIndex
                        } else {
                            updated.lastChapterIndex = selectedChapterIndex
                        }
                        store.addOrUpdateItem(updated)
                        detailItem = nil
                        activeReaderItem = updated
                    }
                }
            }
        }
    }

    // MARK: - Subviews

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                categoryPill(
                    title: "全部 (\(store.items.count))",
                    icon: "books.vertical.fill",
                    color: .accentColor,
                    isSelected: selectedFilter == .all
                ) {
                    selectedFilter = .all
                }

                let favCount = store.items.filter(\.isFavorite).count
                categoryPill(
                    title: "收藏 (\(favCount))",
                    icon: "star.fill",
                    color: .orange,
                    isSelected: selectedFilter == .favorite
                ) {
                    selectedFilter = .favorite
                }

                ForEach(store.categories) { cat in
                    let count = store.items.filter { $0.categoryID == cat.id }.count
                    categoryPill(
                        title: "\(cat.name) (\(count))",
                        icon: cat.iconName,
                        color: cat.swiftUIColor,
                        isSelected: selectedFilter == .category(cat.id)
                    ) {
                        selectedFilter = .category(cat.id)
                    }
                }

                let uncatCount = store.items.filter { $0.categoryID == nil || store.category(for: $0.categoryID) == nil }.count
                categoryPill(
                    title: "未分类 (\(uncatCount))",
                    icon: "tray",
                    color: .secondary,
                    isSelected: selectedFilter == .uncategorized
                ) {
                    selectedFilter = .uncategorized
                }

                Button {
                    showCategoryManager = true
                } label: {
                    Label("管理分类", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal)
        }
    }

    private func categoryPill(
        title: String,
        icon: String,
        color: Color,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption2)
                Text(title)
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(isSelected ? .white : .primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                isSelected ? color : Color(.secondarySystemGroupedBackground),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
    }

    private func continueReadingCard(for item: MediaItem) -> some View {
        Button {
            activeReaderItem = item
        } label: {
            HStack(spacing: 14) {
                coverView(for: item)
                    .frame(width: 54, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.15), radius: 3, y: 1)

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("继续阅读")
                            .font(.caption2.bold())
                            .foregroundStyle(Color.accentColor)
                        Spacer()
                        if let cat = store.category(for: item.categoryID) {
                            Label(cat.name, systemImage: cat.iconName)
                                .font(.caption2)
                                .foregroundStyle(cat.swiftUIColor)
                        }
                    }

                    Text(item.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    ProgressView(value: item.progressFraction)
                        .tint(Color.accentColor)

                    HStack {
                        Text(item.progressDescription)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(item.progressFraction * 100))%")
                            .font(.caption2.monospacedDigit().bold())
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label("知识书库还是空的", systemImage: "books.vertical")
        } description: {
            Text("点击右上角 + 导入本地 PDF / EPUB / TXT / MD / DOCX / HTML / RTF / FB2 文档，支持手动建立分类与扫描 PDF OCR 检索。")
        } actions: {
            Button("导入文档 / 书籍") {
                showFileImporter = true
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func gridCard(for item: MediaItem) -> some View {
        Button {
            activeReaderItem = item
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    Color.clear
                        .aspectRatio(2.0 / 3.0, contentMode: .fit)
                        .overlay {
                            coverView(for: item)
                        }
                        .overlay(alignment: .bottom) {
                            if item.lastReadAt != nil {
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Color.black.opacity(0.35)
                                        Color.accentColor
                                            .frame(width: geo.size.width * item.progressFraction)
                                    }
                                }
                                .frame(height: 3.5)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .shadow(color: .black.opacity(0.12), radius: 4, y: 2)

                    Text(item.origin.badgeText)
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(badgeColor(for: item), in: Capsule())
                        .padding(6)
                }

                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                HStack(spacing: 4) {
                    if let cat = store.category(for: item.categoryID) {
                        Circle()
                            .fill(cat.swiftUIColor)
                            .frame(width: 6, height: 6)
                    }
                    Text(item.progressDescription)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            itemContextMenu(for: item)
        }
    }

    private func listRow(for item: MediaItem) -> some View {
        Button {
            activeReaderItem = item
        } label: {
            HStack(spacing: 12) {
                coverView(for: item)
                    .frame(width: 52, height: 74)
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                        Text(item.origin.badgeText)
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(badgeColor(for: item), in: Capsule())
                    }
                    HStack(spacing: 8) {
                        Text(item.author)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let cat = store.category(for: item.categoryID) {
                            Label(cat.name, systemImage: cat.iconName)
                                .font(.caption2)
                                .foregroundStyle(cat.swiftUIColor)
                        }
                    }
                    HStack {
                        Text(item.progressDescription)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            }
            .padding(10)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .contextMenu {
            itemContextMenu(for: item)
        }
    }

    private func badgeColor(for item: MediaItem) -> Color {
        if let cat = store.category(for: item.categoryID) {
            return cat.swiftUIColor
        }
        return item.origin == .localPDF ? .red.opacity(0.85) : .indigo
    }

    @ViewBuilder
    private func coverView(for item: MediaItem) -> some View {
        let localURL = item.localCoverPath.flatMap { store.localFileURL(for: item, relativePath: $0) }
        let headers = store.rule(for: item.ruleSourceID)?.headers ?? [:]

        if localURL != nil || (item.coverURL?.isEmpty == false) {
            CachedHeaderImage(
                urlString: item.coverURL,
                localFileURL: localURL,
                headers: headers,
                contentMode: .fill
            )
        } else {
            let accent = store.category(for: item.categoryID)?.swiftUIColor ?? .indigo
            ZStack {
                LinearGradient(
                    colors: [accent.opacity(0.85), accent.opacity(0.55)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                VStack(spacing: 8) {
                    Image(systemName: item.origin == .localPDF ? "doc.richtext.fill" : "book.closed.fill")
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.9))
                    Text(item.title)
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 8)
                }
            }
        }
    }

    @ViewBuilder
    private func itemContextMenu(for item: MediaItem) -> some View {
        Button {
            detailItem = item
        } label: {
            Label("详情 · 目录", systemImage: "list.bullet.rectangle")
        }

        Menu {
            ForEach(store.categories) { cat in
                Button {
                    store.assignCategory(itemID: item.id, categoryID: cat.id)
                } label: {
                    HStack {
                        Label(cat.name, systemImage: cat.iconName)
                        if item.categoryID == cat.id {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
            Divider()
            Button {
                store.assignCategory(itemID: item.id, categoryID: nil)
            } label: {
                Label("移出分类（未分类）", systemImage: "tray")
            }
        } label: {
            Label("移动到分类", systemImage: "folder")
        }

        Button {
            store.toggleFavorite(itemID: item.id)
        } label: {
            Label(item.isFavorite ? "取消收藏" : "收藏", systemImage: item.isFavorite ? "star.slash" : "star")
        }

        Divider()

        Button(role: .destructive) {
            store.removeItem(item)
        } label: {
            Label("从书库移除", systemImage: "trash")
        }
    }

    private func importURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        isImporting = true
        let booksDir = store.booksDirectory
        let targetCatID: String?
        if case .category(let cid) = selectedFilter {
            targetCatID = cid
        } else {
            targetCatID = nil
        }

        Task {
            var importedCount = 0
            var lastError: String?
            for url in urls {
                do {
                    var item = try await LocalFileImporter.importFile(
                        from: url,
                        booksDirectory: booksDir
                    )
                    if let targetCatID {
                        item.categoryID = targetCatID
                    }
                    store.addOrUpdateItem(item)
                    importedCount += 1
                } catch {
                    lastError = error.localizedDescription
                }
            }
            isImporting = false
            if importedCount > 0 {
                store.showToast("成功导入 \(importedCount) 份文档")
            }
            if let lastError, importedCount == 0 {
                importError = lastError
            }
        }
    }
}
