import SwiftUI

/// Reusable in-reader Quick Lookup sheet (Mainland China Baidu Baike + Youdao Dictionary)
struct QuickLookupSheet: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var sourceBookID: String? = nil
    var sourceBookTitle: String = "速查"
    var sourceLocation: String = ""

    @State private var mode: LookupMode = .baike
    @State private var query: String = ""
    @State private var isLoading: Bool = false
    @State private var errorMsg: String?
    @State private var wikiResult: WikiSummaryResult?
    @State private var dictResult: DictionaryResult?

    enum LookupMode: String, CaseIterable, Identifiable {
        case baike = "百度百科"
        case dict = "有道词典"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    Picker("查询模式", selection: $mode) {
                        ForEach(LookupMode.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 8) {
                        TextField(placeholder, text: $query)
                            .textFieldStyle(.roundedBorder)
                            .submitLabel(.search)
                            .onSubmit { runLookup() }

                        Button("查询") {
                            runLookup()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading)
                    }

                    if isLoading {
                        ProgressView("正在查阅...")
                            .padding(.vertical, 28)
                    } else if let errorMsg {
                        ContentUnavailableView("未找到结果", systemImage: "magnifyingglass", description: Text(errorMsg))
                    } else if let wiki = wikiResult {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(wiki.title).font(.title3.bold())
                            if !wiki.subtitle.isEmpty {
                                Text(wiki.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(wiki.extract)
                                .font(.body)
                                .lineSpacing(5)
                                .textSelection(.enabled)

                            Button {
                                UIPasteboard.general.string = "\(wiki.title)\n\(wiki.extract)"
                                store.showToast("已复制词条释义")
                            } label: {
                                Label("复制释义", systemImage: "doc.on.doc")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding()
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    } else if let dict = dictResult {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(dict.word).font(.title2.bold())
                                Spacer()
                                Button {
                                    TTSManager.shared.speak(text: dict.word)
                                } label: {
                                    Image(systemName: "speaker.wave.2.fill")
                                }
                            }
                            ForEach(dict.meanings) { m in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(m.partOfSpeech).font(.caption.bold()).foregroundStyle(Color.accentColor)
                                    ForEach(Array(m.definitions.prefix(3).enumerated()), id: \.offset) { _, def in
                                        Text(def).font(.subheadline).textSelection(.enabled)
                                    }
                                }
                            }
                            Button {
                                UIPasteboard.general.string = "\(dict.word)\n\(dict.compactSummary)"
                                store.showToast("已复制词典释义")
                            } label: {
                                Label("复制释义", systemImage: "doc.on.doc")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding()
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    }
                }
                .padding()
            }
            .navigationTitle("随手速查")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private var placeholder: String {
        switch mode {
        case .baike: return "输入人物 / 典故 / 专业术语"
        case .dict: return "输入英文或中文词汇"
        }
    }

    private func runLookup() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isLoading = true
        errorMsg = nil
        wikiResult = nil
        dictResult = nil

        Task {
            do {
                switch mode {
                case .baike:
                    wikiResult = try await LookupService.shared.lookupBaiduBaike(query: q)
                case .dict:
                    dictResult = try await LookupService.shared.lookupYoudaoDict(q)
                }
                isLoading = false
            } catch {
                isLoading = false
                errorMsg = error.localizedDescription
            }
        }
    }
}
