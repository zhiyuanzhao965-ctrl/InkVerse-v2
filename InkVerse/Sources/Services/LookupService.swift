import Foundation

struct WikiSummaryResult: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String
    let extract: String
    let pageURL: String?
}

struct DictionaryMeaning: Identifiable {
    let id = UUID()
    let partOfSpeech: String
    let definitions: [String]
}

struct DictionaryResult: Identifiable {
    let id = UUID()
    let word: String
    let phonetic: String
    let meanings: [DictionaryMeaning]

    var compactSummary: String {
        meanings.prefix(3).map { m in
            let defs = m.definitions.prefix(2).joined(separator: "；")
            return m.partOfSpeech.isEmpty ? defs : "[\(m.partOfSpeech)] \(defs)"
        }.joined(separator: "\n")
    }
}

enum LookupError: LocalizedError {
    case emptyQuery
    case notFound
    case networkFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyQuery: return "请输入要查询的关键词"
        case .notFound: return "未找到相关词条或释义"
        case .networkFailed(let msg): return "查询失败：\(msg)"
        }
    }
}

actor LookupService {
    static let shared = LookupService()

    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        self.session = URLSession(configuration: cfg)
    }

    /// Queries Baidu Baike public OpenAPI (accessible directly in Mainland China)
    func lookupBaiduBaike(query: String) async throws -> WikiSummaryResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LookupError.emptyQuery }

        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
        guard let url = URL(string: "https://baike.baidu.com/api/openapi/BaikeLemmaCardApi?scope=103&format=json&appid=379020&bk_key=\(encoded)") else {
            throw LookupError.notFound
        }

        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = json["title"] as? String, !title.isEmpty,
              let abstract = json["abstract"] as? String, !abstract.isEmpty else {
            throw LookupError.notFound
        }

        let desc = (json["desc"] as? String) ?? ""
        let pageURL = json["url"] as? String
        return WikiSummaryResult(title: title, subtitle: desc, extract: abstract, pageURL: pageURL)
    }

    /// Queries Youdao public dictionary suggest API (accessible directly in Mainland China)
    func lookupYoudaoDict(_ word: String) async throws -> DictionaryResult {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LookupError.emptyQuery }

        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
        guard let url = URL(string: "https://dict.youdao.com/suggest?num=5&doctype=json&q=\(encoded)") else {
            throw LookupError.notFound
        }

        let (data, _) = try await session.data(from: url)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = json["data"] as? [String: Any],
              let entries = dataObj["entries"] as? [[String: Any]],
              !entries.isEmpty else {
            throw LookupError.notFound
        }

        let meanings: [DictionaryMeaning] = entries.compactMap { entry in
            guard let term = entry["entry"] as? String,
                  let explain = entry["explain"] as? String, !explain.isEmpty else { return nil }
            return DictionaryMeaning(partOfSpeech: term, definitions: [explain])
        }

        guard !meanings.isEmpty else { throw LookupError.notFound }
        return DictionaryResult(word: trimmed, phonetic: "", meanings: meanings)
    }
}
