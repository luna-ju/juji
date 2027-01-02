import Foundation
import Security

enum CatalogSource: String, CaseIterable, Identifiable, Codable {
    case openLibrary, googleBooks, tvmaze, bangumi, anilist, tmdb, trakt, myAnimeList
    var id: String { rawValue }
    var title: String {
        switch self {
        case .openLibrary: return "Open Library"; case .googleBooks: return "Google Books"
        case .tvmaze: return "TVmaze"; case .bangumi: return "Bangumi"; case .anilist: return "AniList"
        case .tmdb: return "TMDB"; case .trakt: return "Trakt"; case .myAnimeList: return "MyAnimeList"
        }
    }
    var needsKey: Bool { [.tmdb, .trakt, .myAnimeList].contains(self) }
    func supports(_ kind: MediaKind) -> Bool {
        switch self {
        case .openLibrary, .googleBooks: return kind == .book
        case .tvmaze: return kind == .series || kind == .anime
        case .bangumi: return kind == .anime || kind == .book
        case .anilist, .myAnimeList: return kind == .anime
        case .tmdb, .trakt: return kind != .book
        }
    }
    var credit: String {
        switch self {
        case .tvmaze: return "TVmaze data · CC BY-SA 4.0 · https://www.tvmaze.com/api"
        case .tmdb: return "This product uses the TMDB API but is not endorsed or certified by TMDB."
        case .openLibrary: return "Open Library / Internet Archive；封面及文本权利归原权利人。"
        default: return "\(title) 资料；封面及文本权利归原权利人，请保留来源。"
        }
    }
}

enum CatalogKeyStore {
    private static let service = "com.killerorange.juji.catalog-keys"
    static func read(_ source: CatalogSource) -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: source.rawValue,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    static func write(_ value: String, source: CatalogSource) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: source.rawValue]
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { SecItemDelete(query as CFDictionary); return }
        let data = Data(trimmed.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query; insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else { throw CatalogError.keychain }
        } else if status != errSecSuccess { throw CatalogError.keychain }
    }
}

enum CatalogError: LocalizedError {
    case message(String), keychain
    var errorDescription: String? {
        switch self { case .message(let text): return text; case .keychain: return "API 配置保存失败，原密钥不变。" }
    }
}

struct CatalogHit: Identifiable {
    let source: CatalogSource
    let remoteID: String
    var record: MediaRecord
    var coverURL: URL?
    var id: String { "\(source.rawValue):\(remoteID)" }
    var mergeKey: String {
        let title = record.title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .filter { !$0.isWhitespace && !$0.isPunctuation }
        return "\(record.kind.rawValue):\(title):\(record.year ?? 0)"
    }
}

struct CatalogGroup: Identifiable {
    var alternatives: [CatalogHit]
    var id: String { alternatives[0].mergeKey }
}

struct CatalogReport: Identifiable {
    let source: CatalogSource
    let hits: [CatalogHit]
    let message: String
    var id: String { source.rawValue }
}

/// 只在显式搜索/选取时访问网络。ephemeral 会话无 Cookie、无账号、无后台刷新。
enum MediaCatalog {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 14; config.timeoutIntervalForResource = 25
        config.httpShouldSetCookies = false; config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config)
    }()

    static func merged(_ hits: [CatalogHit]) -> [CatalogGroup] {
        let grouped = Dictionary(grouping: hits, by: \.mergeKey)
        return grouped.values.map { group in
            CatalogGroup(alternatives: group.sorted { $0.source.rawValue < $1.source.rawValue })
        }.sorted { $0.alternatives[0].record.title.localizedStandardCompare($1.alternatives[0].record.title) == .orderedAscending }
    }

    static func search(_ query: String, kind: MediaKind, sources: Set<CatalogSource>) async -> [CatalogReport] {
        let trimmed = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        guard !trimmed.isEmpty else { return [] }
        return await withTaskGroup(of: CatalogReport.self) { group in
            for source in sources where source.supports(kind) {
                group.addTask {
                    let key = CatalogKeyStore.read(source)
                    if source.needsKey && key.isEmpty { return CatalogReport(source: source, hits: [], message: "未配置 API 钥匙，本次未请求") }
                    do {
                        let hits = try await fetchSearch(trimmed, kind: kind, source: source, key: key)
                        return CatalogReport(source: source, hits: hits, message: hits.isEmpty ? "连接返回成功，未找到匹配结果" : "本次返回 \(hits.count) 条")
                    } catch is CancellationError {
                        return CatalogReport(source: source, hits: [], message: "已取消")
                    } catch { return CatalogReport(source: source, hits: [], message: error.localizedDescription) }
                }
            }
            var reports: [CatalogReport] = []
            for await report in group { reports.append(report) }
            return reports.sorted { $0.source.rawValue < $1.source.rawValue }
        }
    }

    private static func url(_ base: String, _ query: [String: String] = [:]) throws -> URL {
        guard var parts = URLComponents(string: base) else { throw CatalogError.message("接口地址无效") }
        parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = parts.url else { throw CatalogError.message("接口地址无效") }
        return url
    }

    static func request(_ url: URL, body: [String: Any]? = nil, headers: [String: String] = [:]) throws -> URLRequest {
        guard url.scheme == "https", url.user == nil, url.password == nil else { throw CatalogError.message("仅支持 HTTPS 来源") }
        var request = URLRequest(url: url)
        request.setValue("Juji/0.5.1 (iOS; personal catalog)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.httpMethod = "POST"; request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private static func json(_ request: URLRequest) async throws -> Any {
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw CatalogError.message("未收到 HTTP 响应") }
        guard (200...299).contains(response.statusCode) else {
            let message = response.statusCode == 429 ? "限流，请稍后手动重试" : response.statusCode == 401 || response.statusCode == 403 ? "授权失败或服务拒绝访问，请检查 API 配置/网络" : "HTTP \(response.statusCode)"
            throw CatalogError.message(message)
        }
        guard data.count <= 8 * 1024 * 1024 else { throw CatalogError.message("来源响应过大") }
        return try JSONSerialization.jsonObject(with: data)
    }

    private static func fetchSearch(_ query: String, kind: MediaKind, source: CatalogSource, key: String) async throws -> [CatalogHit] {
        let request: URLRequest
        switch source {
        case .openLibrary:
            request = try self.request(url("https://openlibrary.org/search.json", ["q": query, "limit": "8", "fields": "key,title,author_name,cover_i,first_publish_year,ratings_average,edition_key,number_of_pages_median"]))
        case .googleBooks:
            var parameters = ["q": query, "maxResults": "8", "printType": "books"]
            if !key.isEmpty { parameters["key"] = key }
            request = try self.request(url("https://www.googleapis.com/books/v1/volumes", parameters))
        case .tvmaze:
            request = try self.request(url("https://api.tvmaze.com/search/shows", ["q": query]))
        case .bangumi:
            request = try self.request(url("https://api.bgm.tv/v0/search/subjects", ["limit": "8"]), body: ["keyword": query, "filter": ["type": [kind == .book ? 1 : 2]]])
        case .anilist:
            let graph = "query ($search: String) { Page(perPage: 8) { media(search: $search, type: ANIME) { id title { native romaji english } coverImage { large } startDate { year } description averageScore episodes siteUrl staff(perPage: 6) { edges { role node { name { full native } } } } } } }"
            request = try self.request(url("https://graphql.anilist.co"), body: ["query": graph, "variables": ["search": query]])
        case .tmdb:
            request = try self.request(url("https://api.themoviedb.org/3/search/\(kind == .movie ? "movie" : "tv")", ["query": query, "language": "zh-CN", "include_adult": "false"]), headers: ["Authorization": "Bearer \(key)"])
        case .trakt:
            request = try self.request(url("https://api.trakt.tv/search/\(kind == .movie ? "movie" : "show")", ["query": query, "limit": "8", "extended": "full"]), headers: ["trakt-api-key": key, "trakt-api-version": "2"])
        case .myAnimeList:
            request = try self.request(url("https://api.myanimelist.net/v2/anime", ["q": query, "limit": "8", "fields": "title,main_picture,mean,start_date,synopsis,num_episodes,studios"]), headers: ["X-MAL-CLIENT-ID": key])
        }
        return try parse(try await json(request), kind: kind, source: source)
    }

    /// 解析来源响应；接口尚未在线验证，格式变化会向界面报告错误。
    static func parse(_ value: Any, kind: MediaKind, source: CatalogSource) throws -> [CatalogHit] {
        let root = value as? [String: Any] ?? [:]
        if root["errors"] != nil || root["error"] != nil { throw CatalogError.message("来源返回错误，请检查请求或稍后重试") }
        var rows: [[String: Any]]
        switch source {
        case .openLibrary: guard let array = root["docs"] as? [[String: Any]] else { throw CatalogError.message("Open Library 格式变化") }; rows = array
        case .googleBooks:
            if let array = root["items"] as? [[String: Any]] { rows = array }
            else if root["totalItems"] as? Int == 0 { return [] }
            else { throw CatalogError.message("Google Books 格式变化") }
        case .tvmaze, .trakt: guard let array = value as? [[String: Any]] else { throw CatalogError.message("搜索格式变化") }; rows = array
        case .bangumi, .myAnimeList: guard let array = root["data"] as? [[String: Any]] else { throw CatalogError.message("搜索格式变化") }; rows = array
        case .anilist:
            let data = root["data"] as? [String: Any] ?? [:]
            let page = data["Page"] as? [String: Any] ?? [:]
            guard let array = page["media"] as? [[String: Any]] else { throw CatalogError.message("AniList 格式变化") }; rows = array
        case .tmdb: guard let array = root["results"] as? [[String: Any]] else { throw CatalogError.message("TMDB 格式变化") }; rows = array
        }
        return rows.prefix(8).compactMap { row in
            var record = MediaRecord(); record.kind = kind
            var remoteID = ""; var cover = ""; var year = ""
            func text(_ object: [String: Any], _ key: String) -> String { object[key] as? String ?? "" }
            func dictionary(_ object: [String: Any], _ key: String) -> [String: Any] { object[key] as? [String: Any] ?? [:] }
            func number(_ object: [String: Any], _ key: String) -> Int { (object[key] as? NSNumber)?.intValue ?? 0 }
            func score(_ object: [String: Any], _ key: String, scale: Int) -> String {
                guard let value = object[key] as? NSNumber, value.doubleValue > 0 else { return "" }
                return "\(source.title) \(String(format: "%.1f", value.doubleValue))/\(scale)"
            }
            switch source {
            case .openLibrary:
                remoteID = text(row, "key"); record.title = text(row, "title")
                record.creator = (row["author_name"] as? [String] ?? []).joined(separator: " / ")
                record.year = row["first_publish_year"] as? Int
                let coverID = number(row, "cover_i")
                if coverID > 0 { cover = "https://covers.openlibrary.org/b/id/\(coverID)-L.jpg?default=false" }
                record.totalProgress = number(row, "number_of_pages_median")
                record.sourceURL = "https://openlibrary.org\(remoteID)"
                record.externalRating = score(row, "ratings_average", scale: 5)
            case .googleBooks:
                remoteID = text(row, "id"); let info = dictionary(row, "volumeInfo")
                record.title = text(info, "title"); record.creator = (info["authors"] as? [String] ?? []).joined(separator: " / ")
                record.synopsis = plain(text(info, "description")); record.totalProgress = number(info, "pageCount")
                year = text(info, "publishedDate"); let images = dictionary(info, "imageLinks")
                cover = text(images, "thumbnail"); record.externalRating = score(info, "averageRating", scale: 5)
                record.sourceURL = text(info, "infoLink")
            case .tvmaze:
                let show = dictionary(row, "show"); remoteID = String(number(show, "id")); record.title = text(show, "name")
                cover = text(dictionary(show, "image"), "original"); year = text(show, "premiered")
                record.synopsis = plain(text(show, "summary")); record.sourceURL = text(show, "url")
                record.externalRating = score(dictionary(show, "rating"), "average", scale: 10)
                record.platform = text(dictionary(show, "webChannel"), "name")
                if record.platform.isEmpty { record.platform = text(dictionary(show, "network"), "name") }
                record.tags = show["genres"] as? [String] ?? []
            case .bangumi:
                remoteID = String(number(row, "id")); record.title = text(row, "name_cn")
                if record.title.isEmpty { record.title = text(row, "name") }
                cover = text(dictionary(row, "images"), "large"); year = text(row, "date")
                record.synopsis = plain(text(row, "summary")); record.externalRating = score(dictionary(row, "rating"), "score", scale: 10)
                record.sourceURL = "https://bgm.tv/subject/\(remoteID)"
            case .anilist:
                remoteID = String(number(row, "id")); let titles = dictionary(row, "title")
                record.title = text(titles, "native"); if record.title.isEmpty { record.title = text(titles, "romaji") }
                cover = text(dictionary(row, "coverImage"), "large"); record.year = dictionary(row, "startDate")["year"] as? Int
                record.synopsis = plain(text(row, "description")); record.totalProgress = number(row, "episodes")
                record.externalRating = score(row, "averageScore", scale: 100); record.sourceURL = text(row, "siteUrl")
                let staff = dictionary(row, "staff")["edges"] as? [[String: Any]] ?? []
                record.creator = staff.filter { text($0, "role").localizedCaseInsensitiveContains("director") }.map { text(dictionary(dictionary($0, "node"), "name"), "full") }.joined(separator: " / ")
            case .tmdb:
                remoteID = String(number(row, "id")); record.title = text(row, kind == .movie ? "title" : "name")
                let poster = text(row, "poster_path"); if !poster.isEmpty { cover = "https://image.tmdb.org/t/p/w500\(poster)" }
                year = text(row, kind == .movie ? "release_date" : "first_air_date")
                record.synopsis = text(row, "overview"); record.externalRating = score(row, "vote_average", scale: 10)
                record.sourceURL = "https://www.themoviedb.org/\(kind == .movie ? "movie" : "tv")/\(remoteID)"
            case .trakt:
                let item = dictionary(row, kind == .movie ? "movie" : "show")
                let ids = dictionary(item, "ids"); remoteID = String(number(ids, "trakt"))
                record.title = text(item, "title"); record.year = item["year"] as? Int
                record.synopsis = text(item, "overview"); record.externalRating = score(item, "rating", scale: 10)
                record.sourceURL = "https://trakt.tv/\(kind == .movie ? "movies" : "shows")/\(text(ids, "slug"))"
            case .myAnimeList:
                let node = dictionary(row, "node"); remoteID = String(number(node, "id"))
                record.title = text(node, "title"); cover = text(dictionary(node, "main_picture"), "large")
                if cover.isEmpty { cover = text(dictionary(node, "main_picture"), "medium") }
                record.synopsis = text(node, "synopsis"); year = text(node, "start_date")
                record.externalRating = score(node, "mean", scale: 10); record.totalProgress = number(node, "num_episodes")
                record.creator = (node["studios"] as? [[String: Any]] ?? []).map { text($0, "name") }.joined(separator: " / ")
                record.sourceURL = "https://myanimelist.net/anime/\(remoteID)"
            }
            guard !record.title.isEmpty, !remoteID.isEmpty, remoteID != "0" else { return nil }
            if record.year == nil { record.year = Int(year.prefix(4)) }
            record.credits = [MediaCredit(source: source.title, url: record.sourceURL, notice: source.credit)]
            return CatalogHit(source: source, remoteID: remoteID, record: record, coverURL: secureURL(cover))
        }
    }

    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#039;", with: "'").replacingOccurrences(of: "&nbsp;", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func secureURL(_ text: String) -> URL? {
        guard var parts = URLComponents(string: text), parts.host != nil, parts.user == nil, parts.password == nil,
              parts.scheme == "https" || parts.scheme == "http" else { return nil }
        parts.scheme = "https"
        return parts.url
    }

    static func coverData(_ url: URL) async throws -> Data {
        let request = try request(url)
        // 流式限额，避免大图/错误响应无界下载。仅缓存用户选中的封面。
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              http.mimeType?.hasPrefix("image/") == true else { throw CatalogError.message("封面下载失败，可从相册选择") }
        var data = Data()
        for try await byte in bytes {
            if data.count >= 12 * 1024 * 1024 { throw CatalogError.message("封面超过 12 MiB，请从相册导入") }
            data.append(byte)
        }
        try Task.checkCancellation()
        return data
    }

    static func enriched(_ hit: CatalogHit) async throws -> CatalogHit {
        var enriched = hit
        if hit.source == .openLibrary && hit.remoteID.hasPrefix("/works/") {
            let value = try await json(request(url("https://openlibrary.org\(hit.remoteID).json"))) as? [String: Any] ?? [:]
            let description = value["description"] as? String
            let descriptionObject = value["description"] as? [String: Any]
            enriched.record.synopsis = plain(description ?? (descriptionObject?["value"] as? String) ?? "")
        } else if hit.source == .tmdb {
            let category = hit.record.kind == .movie ? "movie" : "tv"
            let object = try await json(request(url("https://api.themoviedb.org/3/\(category)/\(hit.remoteID)", ["append_to_response": "credits", "language": "zh-CN"]), headers: ["Authorization": "Bearer \(CatalogKeyStore.read(.tmdb))"])) as? [String: Any] ?? [:]
            let credits = object["credits"] as? [String: Any] ?? [:]
            let crew = credits["crew"] as? [[String: Any]] ?? []
            let creators = object["created_by"] as? [[String: Any]] ?? []
            enriched.record.creator = (creators + crew.filter { $0["job"] as? String == "Director" }).compactMap { $0["name"] as? String }.joined(separator: " / ")
            if let count = object["number_of_episodes"] as? Int { enriched.record.totalProgress = count }
        } else if hit.source == .tvmaze {
            let crew = try await json(request(url("https://api.tvmaze.com/shows/\(hit.remoteID)/crew"))) as? [[String: Any]] ?? []
            enriched.record.creator = crew.filter { ($0["type"] as? String ?? "").localizedCaseInsensitiveContains("creator") || ($0["type"] as? String ?? "").localizedCaseInsensitiveContains("director") }.compactMap { ($0["person"] as? [String: Any])?["name"] as? String }.joined(separator: " / ")
        }
        return enriched
    }
}
