import SwiftUI

struct DiscoverView: View {
    @Environment(LibraryStore.self) private var store

    @State private var query: String = ""
    @State private var selectedRuleID: String? = nil
    @State private var results: [SearchResultItem] = []
    @State private var isSearching: Bool = false
    @State private var errorMessage: String?

    @State private var loadingDetailID: String?
    @State private var previewItem: MediaItem?
    @State private var activeReaderItem: MediaItem?

    private var enabledRules: [RuleSource] {
        store.rules.filter(\.enabled)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Menu {
                        Button("全部已启用书源 (\(enabledRules.count))") {
                            selectedRuleID = nil
                            loadExplore()
                        }
                        Divider()
                        ForEach(enabledRules) { rule in
                            Button(rule.name) {
                                selectedRuleID = rule.id
                                loadExplore()
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                            Text(currentRuleLabel)
                                .lineLimit(1)
                        }
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(.secondarySystemBackground), in: Capsule())
                    }
                    Spacer()
                    if isSearching {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button {
                            query.isEmpty ? loadExplore() : performSearch()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.subheadline)
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)

                if enabledRules.isEmpty {
                    ContentUnavailableView(
                        "暂无已启用的书源",
                        systemImage: "exclamationmark.triangle",
                        description: Text("请前往「设置 → 书源管理」导入或启用书源规则。")
                    )
                } else if let errorMessage, results.isEmpty {
                    ContentUnavailableView {
                        Label("加载失败", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("重试") {
                            query.isEmpty ? loadExplore() : performSearch()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else if results.isEmpty && !isSearching {
                    ContentUnavailableView(
                        "聚合发现与搜索",
                        systemImage: "magnifyingglass",
                        description: Text("在上方输入书名或作者，将并发检索已启用的自定义书源。")
                    )
                } else {
                    List(results) { item in
                        Button {
                            openSearchResult(item)
                        } label: {
                            HStack(spacing: 12) {
                                let headers = store.rule(for: item.ruleSourceID)?.headers ?? [:]
                                CachedHeaderImage(
                                    urlString: item.coverURL,
                                    localFileURL: nil,
                                    headers: headers,
                                    contentMode: .fill
                                )
                                .frame(width: 54, height: 74)
                                .clipShape(RoundedRectangle(cornerRadius: 8))

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(item.author)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    if !item.summary.isEmpty {
                                        Text(item.summary)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                    Text(item.ruleSourceName)
                                        .font(.caption2)
                                        .foregroundStyle(Color.accentColor)
                                }

                                Spacer()

                                if loadingDetailID == item.id {
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(loadingDetailID != nil)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("发现")
            .searchable(text: $query, prompt: "搜索书名或作者")
            .onSubmit(of: .search) {
                performSearch()
            }
            .onAppear {
                if results.isEmpty && query.isEmpty {
                    loadExplore()
                }
            }
            .sheet(item: $previewItem) { item in
                NavigationStack {
                    MediaDetailView(item: item, isPreviewFromDiscover: true) { chapterIndex in
                        var readingItem = store.findItem(id: item.id) ?? item
                        readingItem.lastChapterIndex = chapterIndex
                        if store.findItem(id: readingItem.id) != nil {
                            store.updateProgress(itemID: readingItem.id, chapterIndex: chapterIndex)
                        }
                        previewItem = nil
                        activeReaderItem = readingItem
                    }
                }
            }
            .fullScreenCover(item: $activeReaderItem) { item in
                let latest = store.findItem(id: item.id) ?? item
                NovelReaderView(item: latest)
            }
        }
    }

    private var currentRuleLabel: String {
        if let id = selectedRuleID, let rule = enabledRules.first(where: { $0.id == id }) {
            return rule.name
        }
        return "全部启用源 (\(enabledRules.count))"
    }

    private func loadExplore() {
        let targetRules: [RuleSource]
        if let id = selectedRuleID, let single = enabledRules.first(where: { $0.id == id }) {
            targetRules = [single]
        } else {
            targetRules = enabledRules
        }
        let explorable = targetRules.filter { ($0.exploreURL?.isEmpty == false) }
        guard !explorable.isEmpty else { return }

        isSearching = true
        errorMessage = nil

        Task {
            var aggregated: [SearchResultItem] = []
            var firstErr: String?

            await withTaskGroup(of: Result<[SearchResultItem], Error>.self) { group in
                for rule in explorable {
                    group.addTask {
                        do {
                            let list = try await RuleEngine.shared.explore(using: rule)
                            return .success(list)
                        } catch {
                            return .failure(error)
                        }
                    }
                }
                for await outcome in group {
                    switch outcome {
                    case .success(let items):
                        aggregated.append(contentsOf: items)
                    case .failure(let err):
                        if firstErr == nil { firstErr = err.localizedDescription }
                    }
                }
            }

            isSearching = false
            results = aggregated
            if aggregated.isEmpty, let firstErr {
                errorMessage = firstErr
            }
        }
    }

    private func performSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let targetRules: [RuleSource]
        if let id = selectedRuleID, let single = enabledRules.first(where: { $0.id == id }) {
            targetRules = [single]
        } else {
            targetRules = enabledRules
        }
        guard !targetRules.isEmpty else { return }

        isSearching = true
        errorMessage = nil
        results = []

        Task {
            var aggregated: [SearchResultItem] = []
            var firstErr: String?

            await withTaskGroup(of: Result<[SearchResultItem], Error>.self) { group in
                for rule in targetRules {
                    group.addTask {
                        do {
                            let list = try await RuleEngine.shared.search(keyword: trimmed, using: rule)
                            return .success(list)
                        } catch {
                            return .failure(error)
                        }
                    }
                }
                for await outcome in group {
                    switch outcome {
                    case .success(let items):
                        aggregated.append(contentsOf: items)
                    case .failure(let err):
                        if firstErr == nil { firstErr = err.localizedDescription }
                    }
                }
            }

            isSearching = false
            results = aggregated
            if aggregated.isEmpty {
                errorMessage = firstErr ?? "未找到相关结果"
            }
        }
    }

    private func openSearchResult(_ searchItem: SearchResultItem) {
        guard let rule = store.rule(for: searchItem.ruleSourceID) else { return }
        loadingDetailID = searchItem.id
        Task {
            do {
                let detail = try await RuleEngine.shared.fetchDetailAndTOC(for: searchItem, using: rule)
                let media = MediaItem(
                    title: detail.title,
                    author: detail.author,
                    summary: detail.summary,
                    mediaType: .novel,
                    origin: .customRule,
                    coverURL: detail.coverURL,
                    ruleSourceID: rule.id,
                    bookURL: searchItem.bookURL,
                    tocURL: detail.tocURL,
                    chapters: detail.chapters
                )
                loadingDetailID = nil
                previewItem = media
            } catch {
                loadingDetailID = nil
                store.showToast("加载目录失败：\(error.localizedDescription)")
            }
        }
    }
}
