import SwiftUI

struct SettingsView: View {
    @Environment(LibraryStore.self) private var store
    @State private var cacheSizeText: String = "计算中..."
    @State private var showCategoryManager: Bool = false

    var body: some View {
        @Bindable var bindableStore = store

        NavigationStack {
            List {
                Section("知识库管理") {
                    Button {
                        showCategoryManager = true
                    } label: {
                        HStack {
                            Label("自定义分类管理", systemImage: "folder.badge.gearshape")
                            Spacer()
                            Text("\(store.categories.count) 个分类")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    NavigationLink {
                        RuleManagerView()
                    } label: {
                        HStack {
                            Label("在线书源管理", systemImage: "globe")
                            Spacer()
                            Text("\(store.rules.filter(\.enabled).count) / \(store.rules.count) 启用")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("默认阅读偏好") {
                    Picker("阅读主题", selection: $bindableStore.settings.novelTheme) {
                        ForEach(NovelTheme.allCases) { theme in
                            Text(theme.displayName).tag(theme)
                        }
                    }
                    .onChange(of: store.settings.novelTheme) { _, _ in store.saveSettings() }

                    Toggle("默认使用衬线体 (宋体风格)", isOn: $bindableStore.settings.useSerifFont)
                        .onChange(of: store.settings.useSerifFont) { _, _ in store.saveSettings() }
                }

                Section("数据统计与缓存") {
                    HStack {
                        Label("书库藏书", systemImage: "books.vertical")
                        Spacer()
                        Text("\(store.items.count) 本")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Label("章节、OCR 与图片缓存", systemImage: "internaldrive")
                        Spacer()
                        Text(cacheSizeText)
                            .foregroundStyle(.secondary)
                    }
                    Button(role: .destructive) {
                        store.clearCache()
                        refreshCacheSize()
                    } label: {
                        Label("清理缓存", systemImage: "trash")
                    }
                }

                Section("关于 InkVerse") {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("2.1.0 (中国内地源 · OCR 检索版)")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("支持格式")
                        Spacer()
                        Text("PDF / EPUB / TXT / MD / DOCX / HTML / RTF / FB2")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
            .navigationTitle("设置")
            .onAppear {
                refreshCacheSize()
            }
            .sheet(isPresented: $showCategoryManager) {
                CategoryManagerView()
            }
        }
    }

    private func refreshCacheSize() {
        let bytes = store.calculateCacheSizeBytes()
        cacheSizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
