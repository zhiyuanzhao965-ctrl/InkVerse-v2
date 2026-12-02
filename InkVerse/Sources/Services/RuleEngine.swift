import Foundation
import SwiftSoup

enum RuleEngineError: LocalizedError {
    case invalidURL(String)
    case httpError(Int)
    case parseFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let url): return "无效的请求地址：\(url)"
        case .httpError(let code): return "网络请求失败 (HTTP \(code))"
        case .parseFailed(let msg): return "规则解析失败：\(msg)"
        }
    }
}

struct RuleBookDetail {
    var title: String
    var author: String
    var summary: String
    var coverURL: String?
    var tocURL: String
    var chapters: [Chapter]
}

actor RuleEngine {
    static let shared = RuleEngine()

    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: config)
    }

    // MARK: - Search & Explore

    func explore(using rule: RuleSource) async throws -> [SearchResultItem] {
        guard let exploreURL = rule.exploreURL, !exploreURL.isEmpty else { return [] }
        let (data, finalURL) = try await fetchData(urlString: exploreURL, headers: rule.headers)
        return try parseListResponse(data: data, finalURL: finalURL, rule: rule)
    }

    func search(keyword: String, using rule: RuleSource) async throws -> [SearchResultItem] {
        let trimmedKey = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return [] }

        // Multi-page explore filtering mode (for Mainland China public sites whose web search requires login)
        if rule.searchURL.hasPrefix("explore://filter"), let exploreBase = rule.exploreURL, !exploreBase.isEmpty {
            let maxPages = Int(URLComponents(string: rule.searchURL)?.queryItems?.first(where: { $0.name == "pages" })?.value ?? "4") ?? 4
            var combined: [SearchResultItem] = []
            var seenURLs = Set<String>()

            await withTaskGroup(of: [SearchResultItem].self) { group in
                for page in 1...max(1, min(maxPages, 6)) {
                    let pageURL = exploreBase.replacingOccurrences(of: "p=1", with: "p=\(page)")
                    group.addTask {
                        guard let (data, finalURL) = try? await self.fetchData(urlString: pageURL, headers: rule.headers),
                              let items = try? await self.parseListResponse(data: data, finalURL: finalURL, rule: rule) else {
                            return []
                        }
                        return items
                    }
                }
                for await batch in group {
                    for item in batch where !seenURLs.contains(item.bookURL) {
                        seenURLs.insert(item.bookURL)
                        combined.append(item)
                    }
                }
            }

            return combined.filter { item in
                item.title.localizedCaseInsensitiveContains(trimmedKey)
                    || item.author.localizedCaseInsensitiveContains(trimmedKey)
                    || item.summary.localizedCaseInsensitiveContains(trimmedKey)
            }
        }

        let encodedKey = trimmedKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmedKey
        let urlString = rule.searchURL
            .replacingOccurrences(of: "{{key}}", with: encodedKey)
            .replacingOccurrences(of: "{{page}}", with: "1")

        let (data, finalURL) = try await fetchData(urlString: urlString, headers: rule.headers)
        return try parseListResponse(data: data, finalURL: finalURL, rule: rule)
    }

    private func parseListResponse(data: Data, finalURL: String, rule: RuleSource) throws -> [SearchResultItem] {
        let sr = rule.searchRule

        // JSON mode if listSelector starts with "$."
        if sr.listSelector.hasPrefix("$") {
            guard let jsonObj = try? JSONSerialization.jsonObject(with: data) else {
                throw RuleEngineError.parseFailed("返回的不是合法 JSON")
            }
            let list = extractJSONArray(from: jsonObj, path: sr.listSelector)
            return list.compactMap { item -> SearchResultItem? in
                let title = extractJSONString(from: item, path: sr.titleSelector) ?? ""
                guard !title.isEmpty else { return nil }
                let author = sr.authorSelector.flatMap { extractJSONString(from: item, path: $0) } ?? "未知作者"
                let summary = sr.summarySelector.flatMap { extractJSONString(from: item, path: $0) } ?? ""
                let cover = sr.coverSelector.flatMap { extractJSONString(from: item, path: $0) }
                let rawBookVal = extractJSONString(from: item, path: sr.bookURLSelector) ?? ""
                guard !rawBookVal.isEmpty else { return nil }
                let bookURL = applyTemplateOrResolve(rawBookVal, template: sr.bookURLTemplate, baseURL: finalURL)
                return SearchResultItem(
                    title: title,
                    author: author,
                    summary: summary,
                    coverURL: cover.map { resolveURL($0, base: finalURL) },
                    bookURL: bookURL,
                    mediaType: rule.mediaType,
                    ruleSourceID: rule.id,
                    ruleSourceName: rule.name
                )
            }
        }

        // HTML mode via SwiftSoup
        let html = decodeHTML(data)
        let doc = try SwiftSoup.parse(html, finalURL)
        let elements = try doc.select(sr.listSelector).array()

        return elements.compactMap { el -> SearchResultItem? in
            let title = extractHTMLValue(from: el, rule: sr.titleSelector)
            guard !title.isEmpty else { return nil }
            let author = sr.authorSelector.map { extractHTMLValue(from: el, rule: $0) } ?? "未知作者"
            let summary = sr.summarySelector.map { extractHTMLValue(from: el, rule: $0) } ?? ""
            let rawCover = sr.coverSelector.map { extractHTMLValue(from: el, rule: $0) }
            let rawBookURL = extractHTMLValue(from: el, rule: sr.bookURLSelector)
            guard !rawBookURL.isEmpty else { return nil }

            let bookURL = applyTemplateOrResolve(rawBookURL, template: sr.bookURLTemplate, baseURL: finalURL)
            let resolvedCover = (rawCover?.isEmpty == false) ? resolveURL(rawCover!, base: finalURL) : nil

            return SearchResultItem(
                title: title,
                author: author.isEmpty ? "未知作者" : author,
                summary: summary,
                coverURL: resolvedCover,
                bookURL: bookURL,
                mediaType: rule.mediaType,
                ruleSourceID: rule.id,
                ruleSourceName: rule.name
            )
        }
    }

    // MARK: - Detail & Table of Contents

    func fetchDetailAndTOC(for searchItem: SearchResultItem, using rule: RuleSource) async throws -> RuleBookDetail {
        var title = searchItem.title
        var author = searchItem.author
        var summary = searchItem.summary
        var coverURL = searchItem.coverURL
        var tocURL = searchItem.bookURL

        // Special direct-text / direct-page fallback (e.g. Gutendex .txt / .txt.utf-8 / .html)
        if rule.mediaType == .novel && (
            tocURL.contains(".txt")
                || tocURL.contains("text/plain")
                || (rule.detailRule == nil && rule.baseURL.contains("gutendex"))
        ) {
            let singleChapter = Chapter(title: "正文", index: 0, url: tocURL)
            return RuleBookDetail(
                title: title,
                author: author,
                summary: summary,
                coverURL: coverURL,
                tocURL: tocURL,
                chapters: [singleChapter]
            )
        }

        let (detailData, detailFinalURL) = try await fetchData(urlString: searchItem.bookURL, headers: rule.headers)

        if let dr = rule.detailRule {
            if let firstSel = dr.titleSelector ?? dr.summarySelector ?? dr.tocURLSelector, firstSel.hasPrefix("$"),
               let jsonObj = try? JSONSerialization.jsonObject(with: detailData) {
                if let s = dr.titleSelector, let v = extractJSONString(from: jsonObj, path: s), !v.isEmpty { title = v }
                if let s = dr.authorSelector, let v = extractJSONString(from: jsonObj, path: s), !v.isEmpty { author = v }
                if let s = dr.summarySelector, let v = extractJSONString(from: jsonObj, path: s), !v.isEmpty { summary = v }
                if let s = dr.coverSelector, let v = extractJSONString(from: jsonObj, path: s), !v.isEmpty {
                    coverURL = resolveURL(v, base: detailFinalURL)
                }
                if let s = dr.tocURLSelector, let v = extractJSONString(from: jsonObj, path: s), !v.isEmpty {
                    tocURL = applyTemplateOrResolve(v, template: dr.tocURLTemplate, baseURL: detailFinalURL)
                }
            } else {
                let html = decodeHTML(detailData)
                if let doc = try? SwiftSoup.parse(html, detailFinalURL) {
                    if let s = dr.titleSelector {
                        let v = extractHTMLValue(from: doc, rule: s)
                        if !v.isEmpty { title = v }
                    }
                    if let s = dr.authorSelector {
                        let v = extractHTMLValue(from: doc, rule: s)
                        if !v.isEmpty { author = v }
                    }
                    if let s = dr.summarySelector {
                        let v = extractHTMLValue(from: doc, rule: s)
                        if !v.isEmpty { summary = v }
                    }
                    if let s = dr.coverSelector {
                        let v = extractHTMLValue(from: doc, rule: s)
                        if !v.isEmpty { coverURL = resolveURL(v, base: detailFinalURL) }
                    }
                    if let s = dr.tocURLSelector {
                        let v = extractHTMLValue(from: doc, rule: s)
                        if !v.isEmpty {
                            tocURL = applyTemplateOrResolve(v, template: dr.tocURLTemplate, baseURL: detailFinalURL)
                        }
                    }
                }
            }
        }

        let tocData: Data
        let tocFinalURL: String
        if tocURL == searchItem.bookURL {
            tocData = detailData
            tocFinalURL = detailFinalURL
        } else {
            let fetched = try await fetchData(urlString: tocURL, headers: rule.headers)
            tocData = fetched.0
            tocFinalURL = fetched.1
        }

        let chapters = try parseTOC(data: tocData, finalURL: tocFinalURL, tocRule: rule.tocRule)
        return RuleBookDetail(
            title: title,
            author: author,
            summary: summary,
            coverURL: coverURL,
            tocURL: tocURL,
            chapters: chapters
        )
    }

    private func parseTOC(data: Data, finalURL: String, tocRule: TOCRule) throws -> [Chapter] {
        var result: [Chapter] = []

        if tocRule.listSelector.hasPrefix("$") {
            guard let jsonObj = try? JSONSerialization.jsonObject(with: data) else {
                throw RuleEngineError.parseFailed("目录接口未返回有效 JSON")
            }
            let list = extractJSONArray(from: jsonObj, path: tocRule.listSelector)
            for item in list {
                let name = extractJSONString(from: item, path: tocRule.titleSelector) ?? "第 \(result.count + 1) 章"
                let rawURL = extractJSONString(from: item, path: tocRule.chapterURLSelector) ?? ""
                guard !rawURL.isEmpty else { continue }
                let url = applyTemplateOrResolve(rawURL, template: tocRule.chapterURLTemplate, baseURL: finalURL)
                result.append(Chapter(title: name, index: result.count, url: url))
            }
        } else {
            let html = decodeHTML(data)
            let doc = try SwiftSoup.parse(html, finalURL)
            let elements = try doc.select(tocRule.listSelector).array()
            for el in elements {
                let name = extractHTMLValue(from: el, rule: tocRule.titleSelector)
                let rawURL = extractHTMLValue(from: el, rule: tocRule.chapterURLSelector)
                guard !name.isEmpty, !rawURL.isEmpty else { continue }
                let url = applyTemplateOrResolve(rawURL, template: tocRule.chapterURLTemplate, baseURL: finalURL)
                result.append(Chapter(title: name, index: result.count, url: url))
            }
        }

        if tocRule.reverseOrder == true {
            result.reverse()
            for i in result.indices {
                result[i].index = i
            }
        }
        return result
    }

    // MARK: - Chapter Content (Novel Text)

    func fetchNovelChapterText(chapterURL: String, using rule: RuleSource) async throws -> String {
        let (data, finalURL) = try await fetchData(urlString: chapterURL, headers: rule.headers)
        let cr = rule.contentRule

        // Plain text direct response
        if chapterURL.hasSuffix(".txt") || chapterURL.contains("text/plain") {
            let text = decodeHTML(data)
            return applyReplaceRegex(text, pattern: cr.replaceRegex)
        }

        var text: String
        if cr.contentSelector.hasPrefix("$") {
            guard let jsonObj = try? JSONSerialization.jsonObject(with: data) else {
                throw RuleEngineError.parseFailed("章节内容不是有效 JSON")
            }
            text = extractJSONString(from: jsonObj, path: cr.contentSelector) ?? ""
        } else {
            let html = decodeHTML(data)
            let doc = try SwiftSoup.parse(html, finalURL)
            let raw = extractHTMLValue(from: doc, rule: cr.contentSelector)
            // Convert HTML tags like <br> and <p> to clean newlines
            if raw.contains("<br") || raw.contains("<p") {
                let subDoc = try SwiftSoup.parseBodyFragment(raw)
                _ = try? subDoc.select("br").after("\\n")
                _ = try? subDoc.select("p, div").after("\\n\\n")
                text = ((try? subDoc.text()) ?? raw).replacingOccurrences(of: "\\n", with: "\n")
            } else {
                text = raw
            }
        }

        text = applyReplaceRegex(text, pattern: cr.replaceRegex)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Chapter Content (Manga Image URLs)

    func fetchMangaChapterImages(chapterURL: String, using rule: RuleSource) async throws -> [String] {
        let (data, finalURL) = try await fetchData(urlString: chapterURL, headers: rule.headers)
        let cr = rule.contentRule

        if cr.contentSelector.hasPrefix("$") {
            guard let jsonObj = try? JSONSerialization.jsonObject(with: data) else {
                throw RuleEngineError.parseFailed("漫画章节接口不是有效 JSON")
            }
            let prefix = cr.imageURLPrefixSelector.flatMap { extractJSONString(from: jsonObj, path: $0) } ?? ""
            let arr = extractJSONArray(from: jsonObj, path: cr.contentSelector)
            return arr.compactMap { item -> String? in
                guard let str = item as? String, !str.isEmpty else { return nil }
                return prefix.isEmpty ? resolveURL(str, base: finalURL) : (prefix + str)
            }
        }

        let html = decodeHTML(data)
        let doc = try SwiftSoup.parse(html, finalURL)
        let (cssPart, attrPart, regexPart) = splitSelectorRule(cr.contentSelector)
        let targetAttr = attrPart.isEmpty ? "src" : attrPart
        let elements = try doc.select(cssPart).array()

        var urls: [String] = []
        for el in elements {
            var val = (try? el.attr(targetAttr)) ?? ""
            if val.isEmpty && targetAttr == "src" {
                val = (try? el.attr("data-src")) ?? (try? el.attr("data-original")) ?? ""
            }
            if let regexPart {
                val = applyInlineRegex(val, regexPart: regexPart)
            }
            val = val.trimmingCharacters(in: .whitespacesAndNewlines)
            if !val.isEmpty {
                urls.append(resolveURL(val, base: finalURL))
            }
        }
        return urls
    }

    // MARK: - Networking & Parsing Helpers

    private func fetchData(urlString: String, headers: [String: String]) async throws -> (Data, String) {
        guard let url = URL(string: urlString) else {
            throw RuleEngineError.invalidURL(urlString)
        }
        var request = URLRequest(url: url)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw RuleEngineError.httpError(http.statusCode)
        }
        let finalURL = response.url?.absoluteString ?? urlString
        return (data, finalURL)
    }

    private func decodeHTML(_ data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        let gb18030 = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        if let gbk = String(data: data, encoding: String.Encoding(rawValue: gb18030)) { return gbk }
        return String(decoding: data, as: UTF8.self)
    }

    private func splitSelectorRule(_ rule: String) -> (css: String, attr: String, regexPart: String?) {
        var mainPart = rule
        var regexPart: String?
        if let range = rule.range(of: "##") {
            mainPart = String(rule[..<range.lowerBound])
            regexPart = String(rule[range.upperBound...])
        }
        let parts = mainPart.components(separatedBy: "@")
        let css = parts.first?.trimmingCharacters(in: .whitespaces) ?? ""
        let attr = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "text"
        return (css, attr, regexPart)
    }

    private func extractHTMLValue(from root: Element, rule: String) -> String {
        let candidates = rule.components(separatedBy: "||").map { $0.trimmingCharacters(in: .whitespaces) }
        for candidate in candidates where !candidate.isEmpty {
            let (css, attr, regexPart) = splitSelectorRule(candidate)
            let target: Element? = css.isEmpty ? root : (try? root.select(css).first())
            guard let el = target else { continue }

            var value: String
            switch attr.lowercased() {
            case "", "text":
                value = (try? el.text()) ?? ""
            case "html":
                value = (try? el.html()) ?? ""
            case "outerhtml":
                value = (try? el.outerHtml()) ?? ""
            default:
                value = (try? el.attr(attr)) ?? ""
            }

            if let regexPart {
                value = applyInlineRegex(value, regexPart: regexPart)
            }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return ""
    }

    private func applyInlineRegex(_ input: String, regexPart: String) -> String {
        let pieces = regexPart.components(separatedBy: "##")
        guard let pattern = pieces.first, !pattern.isEmpty else { return input }
        let replacement = pieces.count > 1 ? pieces[1] : ""
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return input }
        return regex.stringByReplacingMatches(
            in: input,
            options: [],
            range: NSRange(input.startIndex..., in: input),
            withTemplate: replacement
        )
    }

    private func applyReplaceRegex(_ input: String, pattern: String?) -> String {
        guard let pattern, !pattern.isEmpty else { return input }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return input }
        return regex.stringByReplacingMatches(
            in: input,
            options: [],
            range: NSRange(input.startIndex..., in: input),
            withTemplate: ""
        )
    }

    private func extractJSONValue(from obj: Any, path: String) -> Any? {
        var cleaned = path.trimmingCharacters(in: .whitespaces)
        if cleaned.hasPrefix("$.") {
            cleaned = String(cleaned.dropFirst(2))
        } else if cleaned.hasPrefix("$") {
            cleaned = String(cleaned.dropFirst())
        }
        guard !cleaned.isEmpty else { return obj }

        let segments = cleaned.components(separatedBy: ".")
        var current: Any? = obj
        for seg in segments {
            if let dict = current as? [String: Any] {
                current = dict[seg]
            } else if let arr = current as? [Any], let index = Int(seg), arr.indices.contains(index) {
                current = arr[index]
            } else {
                return nil
            }
        }
        return current
    }

    private func extractJSONArray(from obj: Any, path: String) -> [Any] {
        (extractJSONValue(from: obj, path: path) as? [Any]) ?? []
    }

    private func extractJSONString(from obj: Any, path: String) -> String? {
        let candidates = path.components(separatedBy: "||").map { $0.trimmingCharacters(in: .whitespaces) }
        for candidate in candidates where !candidate.isEmpty {
            guard let val = extractJSONValue(from: obj, path: candidate) else { continue }
            if let str = val as? String, !str.isEmpty { return str }
            if let num = val as? NSNumber { return num.stringValue }
        }
        return nil
    }

    private func applyTemplateOrResolve(_ value: String, template: String?, baseURL: String) -> String {
        if let template, !template.isEmpty {
            return template.replacingOccurrences(of: "{{value}}", with: value)
        }
        return resolveURL(value, base: baseURL)
    }

    private func resolveURL(_ raw: String, base: String) -> String {
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return raw
        }
        if raw.hasPrefix("//") {
            return "https:" + raw
        }
        guard let baseURL = URL(string: base),
              let resolved = URL(string: raw, relativeTo: baseURL)?.absoluteURL else {
            return raw
        }
        return resolved.absoluteString
    }
}
