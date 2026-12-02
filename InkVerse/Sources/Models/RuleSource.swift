import Foundation

/// Custom Book / Manga Source Rule (inspired by Legado / 异次元)
/// Selector syntax supported by RuleEngine:
/// - CSS selector: `div.item a@text`, `img.cover@src`, `a.title@href`
/// - Regex replace suffix: `##pattern##replacement`
/// - JSON path (when response is JSON): `$.data.items`, `$.title`, `$.id`
/// - Template placeholders in URLs: `{{key}}` (search keyword), `{{page}}` (page number), `{{id}}`
struct RuleSource: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var group: String
    var mediaType: MediaType
    var baseURL: String
    var enabled: Bool
    var headers: [String: String]

    /// Search URL template, e.g. `https://example.com/search?q={{key}}`
    var searchURL: String
    /// Optional explore / browse URL loaded automatically in Discover tab without typing a search query
    var exploreURL: String?
    var searchRule: SearchRule
    var detailRule: DetailRule?
    var tocRule: TOCRule
    var contentRule: ContentRule

    init(
        id: String = UUID().uuidString,
        name: String,
        group: String = "默认分组",
        mediaType: MediaType = .novel,
        baseURL: String,
        enabled: Bool = true,
        headers: [String: String] = [:],
        searchURL: String,
        exploreURL: String? = nil,
        searchRule: SearchRule,
        detailRule: DetailRule? = nil,
        tocRule: TOCRule,
        contentRule: ContentRule
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.mediaType = mediaType
        self.baseURL = baseURL
        self.enabled = enabled
        self.headers = headers
        self.searchURL = searchURL
        self.exploreURL = exploreURL
        self.searchRule = searchRule
        self.detailRule = detailRule
        self.tocRule = tocRule
        self.contentRule = contentRule
    }
}

struct SearchRule: Codable, Hashable {
    var listSelector: String
    var titleSelector: String
    var authorSelector: String?
    var summarySelector: String?
    var coverSelector: String?
    var bookURLSelector: String
    /// Optional URL template if `bookURLSelector` returns an ID instead of full URL, e.g. `https://api.example.com/book/{{value}}`
    var bookURLTemplate: String?
}

struct DetailRule: Codable, Hashable {
    var titleSelector: String?
    var authorSelector: String?
    var summarySelector: String?
    var coverSelector: String?
    var tocURLSelector: String?
    var tocURLTemplate: String?
}

struct TOCRule: Codable, Hashable {
    var listSelector: String
    var titleSelector: String
    var chapterURLSelector: String
    var chapterURLTemplate: String?
    var reverseOrder: Bool?
}

struct ContentRule: Codable, Hashable {
    /// For novels: selector pointing to chapter text container (e.g. `#content@text` or `#content@html`)
    /// For manga: selector pointing to image elements (e.g. `.comic-page img@src` or JSON array path `$.chapter.data`)
    var contentSelector: String
    /// Optional prefix prepended to extracted image filenames (useful for JSON APIs)
    var imageURLPrefixSelector: String?
    /// Optional regex patterns to strip ads or unwanted text
    var replaceRegex: String?
}

// MARK: - Legado JSON Compatibility Adapter

struct LegadoBookSource: Decodable {
    let bookSourceName: String?
    let bookSourceGroup: String?
    let bookSourceType: Int? // 0: text, 2: image/manga
    let bookSourceUrl: String?
    let enabled: Bool?
    let header: String?
    let searchUrl: String?
    let ruleSearch: LegadoSearchRule?
    let ruleBookInfo: LegadoBookInfoRule?
    let ruleToc: LegadoTocRule?
    let ruleContent: LegadoContentRule?

    struct LegadoSearchRule: Decodable {
        let bookList: String?
        let name: String?
        let author: String?
        let intro: String?
        let coverUrl: String?
        let bookUrl: String?
    }

    struct LegadoBookInfoRule: Decodable {
        let name: String?
        let author: String?
        let intro: String?
        let coverUrl: String?
        let tocUrl: String?
    }

    struct LegadoTocRule: Decodable {
        let chapterList: String?
        let chapterName: String?
        let chapterUrl: String?
    }

    struct LegadoContentRule: Decodable {
        let content: String?
        let replaceRegex: String?
    }

    func toRuleSource() -> RuleSource? {
        guard let name = bookSourceName, !name.isEmpty,
              let baseURL = bookSourceUrl, !baseURL.isEmpty,
              let searchUrl = searchUrl, !searchUrl.isEmpty,
              let rs = ruleSearch,
              let listSel = rs.bookList,
              let titleSel = rs.name,
              let bookUrlSel = rs.bookUrl,
              let rt = ruleToc,
              let chList = rt.chapterList,
              let chName = rt.chapterName,
              let chUrl = rt.chapterUrl,
              let rc = ruleContent,
              let contentSel = rc.content
        else { return nil }

        var parsedHeaders: [String: String] = [:]
        if let headerStr = header, let data = headerStr.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            parsedHeaders = dict
        }

        let cleanSearchURL: String
        if searchUrl.hasPrefix("http") {
            cleanSearchURL = searchUrl.components(separatedBy: ",").first ?? searchUrl
        } else {
            let trimmedBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
            let pathPart = searchUrl.components(separatedBy: ",").first ?? searchUrl
            cleanSearchURL = trimmedBase + (pathPart.hasPrefix("/") ? pathPart : "/\(pathPart)")
        }

        return RuleSource(
            name: name,
            group: bookSourceGroup ?? "Legado 导入",
            mediaType: .novel,
            baseURL: baseURL,
            enabled: enabled ?? true,
            headers: parsedHeaders,
            searchURL: cleanSearchURL,
            searchRule: SearchRule(
                listSelector: listSel,
                titleSelector: titleSel,
                authorSelector: rs.author,
                summarySelector: rs.intro,
                coverSelector: rs.coverUrl,
                bookURLSelector: bookUrlSel
            ),
            detailRule: ruleBookInfo.map {
                DetailRule(
                    titleSelector: $0.name,
                    authorSelector: $0.author,
                    summarySelector: $0.intro,
                    coverSelector: $0.coverUrl,
                    tocURLSelector: $0.tocUrl
                )
            },
            tocRule: TOCRule(
                listSelector: chList,
                titleSelector: chName,
                chapterURLSelector: chUrl
            ),
            contentRule: ContentRule(
                contentSelector: contentSel,
                replaceRegex: rc.replaceRegex
            )
        )
    }
}

// MARK: - Built-in Demo / Starter Sources

extension RuleSource {
    static let defaultSamples: [RuleSource] = [
        RuleSource(
            id: "builtin-cn-gushiwen-all",
            name: "古诗文网 · 经典全书（内地直连）",
            group: "中国内地公开源",
            mediaType: .novel,
            baseURL: "https://www.gushiwen.cn",
            enabled: true,
            headers: [
                "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
            ],
            searchURL: "explore://filter?pages=5",
            exploreURL: "https://www.gushiwen.cn/guwen/default.aspx?p=1",
            searchRule: SearchRule(
                listSelector: "div.sonspic",
                titleSelector: "div.cont p a b@text || div.cont p a@text",
                authorSelector: "div.book-tag span@text",
                summarySelector: "div.cont p[style*=margin:0px]@text",
                coverSelector: "div.divimg img@src",
                bookURLSelector: "div.cont p a@href",
                bookURLTemplate: nil
            ),
            detailRule: nil,
            tocRule: TOCRule(
                listSelector: "div.bookcont span a",
                titleSelector: "@text",
                chapterURLSelector: "@href"
            ),
            contentRule: ContentRule(
                contentSelector: "div.contson@html"
            )
        ),
        RuleSource(
            id: "builtin-cn-gushiwen-shi",
            name: "古诗文网 · 史部典籍（内地直连）",
            group: "中国内地公开源",
            mediaType: .novel,
            baseURL: "https://www.gushiwen.cn",
            enabled: true,
            headers: [
                "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
            ],
            searchURL: "explore://filter?pages=3",
            exploreURL: "https://www.gushiwen.cn/guwen/default.aspx?p=1&type=%E5%8F%B2%E9%83%A8",
            searchRule: SearchRule(
                listSelector: "div.sonspic",
                titleSelector: "div.cont p a b@text || div.cont p a@text",
                authorSelector: "div.book-tag span@text",
                summarySelector: "div.cont p[style*=margin:0px]@text",
                coverSelector: "div.divimg img@src",
                bookURLSelector: "div.cont p a@href",
                bookURLTemplate: nil
            ),
            detailRule: nil,
            tocRule: TOCRule(
                listSelector: "div.bookcont span a",
                titleSelector: "@text",
                chapterURLSelector: "@href"
            ),
            contentRule: ContentRule(
                contentSelector: "div.contson@html"
            )
        ),
        RuleSource(
            id: "builtin-cn-gushiwen-ji",
            name: "古诗文网 · 集部文学（内地直连）",
            group: "中国内地公开源",
            mediaType: .novel,
            baseURL: "https://www.gushiwen.cn",
            enabled: true,
            headers: [
                "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
            ],
            searchURL: "explore://filter?pages=3",
            exploreURL: "https://www.gushiwen.cn/guwen/default.aspx?p=1&type=%E9%9B%86%E9%83%A8",
            searchRule: SearchRule(
                listSelector: "div.sonspic",
                titleSelector: "div.cont p a b@text || div.cont p a@text",
                authorSelector: "div.book-tag span@text",
                summarySelector: "div.cont p[style*=margin:0px]@text",
                coverSelector: "div.divimg img@src",
                bookURLSelector: "div.cont p a@href",
                bookURLTemplate: nil
            ),
            detailRule: nil,
            tocRule: TOCRule(
                listSelector: "div.bookcont span a",
                titleSelector: "@text",
                chapterURLSelector: "@href"
            ),
            contentRule: ContentRule(
                contentSelector: "div.contson@html"
            )
        ),
        RuleSource(
            id: "builtin-html-novel-template",
            name: "通用 HTML 书源模板 (可复制修改)",
            group: "规则模板",
            mediaType: .novel,
            baseURL: "https://example.com",
            enabled: false,
            headers: [
                "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"
            ],
            searchURL: "https://example.com/search?keyword={{key}}",
            searchRule: SearchRule(
                listSelector: "div.book-item",
                titleSelector: "h3.title a@text",
                authorSelector: "span.author@text",
                summarySelector: "p.desc@text",
                coverSelector: "img.cover@src",
                bookURLSelector: "h3.title a@href"
            ),
            detailRule: DetailRule(
                titleSelector: "h1.book-title@text",
                authorSelector: ".book-author@text",
                summarySelector: ".book-intro@text",
                coverSelector: ".book-cover img@src",
                tocURLSelector: "a.toc-link@href"
            ),
            tocRule: TOCRule(
                listSelector: "ul.chapter-list li a",
                titleSelector: "@text",
                chapterURLSelector: "@href",
                reverseOrder: false
            ),
            contentRule: ContentRule(
                contentSelector: "#chapter-content@html",
                replaceRegex: "请记住本书首发域名.*$"
            )
        )
    ]
}
