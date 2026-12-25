import Foundation

/// Resolve a public Hugging Face model page to a fixed set of model files.
enum ModelSource {
    enum SourceError: LocalizedError {
        case invalidURL, unavailable, unsupported, gated, notFound
        var errorDescription: String? {
            switch self {
            case .invalidURL: return "Enter a public Hugging Face model URL, such as https://huggingface.co/owner/model."
            case .unavailable: return "Couldn’t read the model from Hugging Face. Check the link and try again."
            case .unsupported: return "Choose a compatible MLX SafeTensors checkpoint (Qwen4, Qwen2/3, Llama, Mistral, Gemma 2/3, LFM2, Mixtral, or Phi-3) with a tokenizer."
            case .gated: return "This model requires Hugging Face access approval or sign-in and cannot be downloaded without an account."
            case .notFound: return "This model was not found on Hugging Face. Check the repository name and try again."
            }
        }
    }

    struct SearchResult: Identifiable, Equatable {
        let repo: String
        let downloads: Int
        let likes: Int
        let tags: [String]
        var id: String { repo }
        var name: String { String(repo.split(separator: "/").last ?? Substring(repo)) }
        var author: String { String(repo.split(separator: "/").first ?? "") }
        var url: URL { URL(string: "https://huggingface.co/\(repo)")! }
    }

    private struct RawSearchItem: Decodable {
        let id: String
        let downloads: Int?
        let likes: Int?
        let tags: [String]?
        let isPrivate: Bool?
        let gated: GatedValue?

        enum CodingKeys: String, CodingKey {
            case id, downloads, likes, tags, gated
            case isPrivate = "private"
        }

        enum GatedValue: Decodable {
            case bool(Bool)
            case string(String)
            var isGated: Bool {
                switch self {
                case .bool(let b): return b
                case .string(let s): return !s.isEmpty && s.lowercased() != "false"
                }
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let b = try? c.decode(Bool.self) { self = .bool(b); return }
                if let s = try? c.decode(String.self) { self = .string(s); return }
                self = .bool(false)
            }
        }
    }

    private struct Revision: Decodable { let sha: String }
    struct Entry: Decodable {
        struct LFS: Decodable { let oid: String }
        let type: String
        let path: String
        let size: Int64
        let oid: String
        let lfs: LFS?
    }
    static let supportedModelTypes: Set<String> = [
        "qwen4_moe", "qwen4_moe_text",
        "qwen3", "qwen3_moe", "qwen2", "qwen2_moe",
        "llama", "mistral", "mistral3", "ministral3", "mixtral",
        "gemma2", "gemma3", "gemma3_text",
        "lfm2", "phi3",
    ]

    private struct Config: Decodable {
        struct TextConfig: Decodable { let model_type: String? }
        let model_type: String?
        let text_config: TextConfig?
        var resolvedModelType: String? { text_config?.model_type ?? model_type }
    }

    static func isSupportedConfig(_ data: Data) -> Bool {
        guard let config = try? JSONDecoder().decode(Config.self, from: data),
              let modelType = config.resolvedModelType else {
            return false
        }
        return supportedModelTypes.contains(modelType)
    }

    static func repository(_ input: String) throws -> String {
        guard let url = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", url.host == "huggingface.co",
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil else {
            throw SourceError.invalidURL
        }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: false)
        let repo = parts.dropFirst().dropLast(parts.last == "" ? 1 : 0)
        guard parts.first == "", repo.count == 2, repo.allSatisfy({ isName(String($0)) }) else {
            throw SourceError.invalidURL
        }
        return repo.joined(separator: "/")
    }

    /// Accepts either a full public Hugging Face URL or an `owner/model` shorthand.
    static func repositoryOrShorthand(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let repo = try? repository(trimmed) { return repo }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ isName(String($0)) }) else { return nil }
        return parts.joined(separator: "/")
    }

    /// Searches public MLX checkpoints on Hugging Face Hub.
    static func search(query: String, limit: Int = 20) async throws -> [SearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var comps = URLComponents(string: "https://huggingface.co/api/models")!
        var items = [
            URLQueryItem(name: "filter", value: "mlx"),
            URLQueryItem(name: "sort", value: "downloads"),
            URLQueryItem(name: "direction", value: "-1"),
            URLQueryItem(name: "limit", value: "\(max(1, min(limit, 50)))"),
            URLQueryItem(name: "expand[]", value: "gated"),
            URLQueryItem(name: "expand[]", value: "downloads"),
            URLQueryItem(name: "expand[]", value: "likes"),
            URLQueryItem(name: "expand[]", value: "tags"),
            URLQueryItem(name: "expand[]", value: "private"),
        ]
        if !trimmed.isEmpty {
            items.insert(URLQueryItem(name: "search", value: trimmed), at: 0)
        }
        comps.queryItems = items
        guard let url = comps.url else { throw SourceError.unavailable }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let data = try await read(url.absoluteString, session: session, allowPaginationHeader: true)
        return try parseSearchResults(data)
    }

    static func parseSearchResults(_ data: Data) throws -> [SearchResult] {
        let items = try JSONDecoder().decode([RawSearchItem].self, from: data)
        return items.compactMap { item in
            guard item.isPrivate != true, item.gated?.isGated != true else { return nil }
            guard repositoryOrShorthand(item.id) != nil else { return nil }
            return SearchResult(repo: item.id, downloads: item.downloads ?? 0,
                                likes: item.likes ?? 0, tags: item.tags ?? [])
        }
    }

    static func resolve(_ input: String) async throws -> Manifest.Model {
        let repo: String
        if let direct = try? repository(input) {
            repo = direct
        } else if let short = repositoryOrShorthand(input) {
            repo = short
        } else {
            throw SourceError.invalidURL
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let hub = "https://huggingface.co"
        let rev = try JSONDecoder().decode(Revision.self, from: await read("\(hub)/api/models/\(repo)", session: session))
        guard isHex(rev.sha, count: 40) else { throw SourceError.unavailable }
        let tree = try JSONDecoder().decode([Entry].self, from: await read("\(hub)/api/models/\(repo)/tree/\(rev.sha)", session: session))
        let files = try modelFiles(tree)
        let configData = try await read("\(hub)/\(repo)/resolve/\(rev.sha)/config.json", session: session)
        guard isSupportedConfig(configData) else {
            throw SourceError.unsupported
        }
        let total = files.reduce(Int64(0)) { $0 + $1.size }
        let minGiB = ModelFit.estimatedMinWorkingSetGiB(totalBytes: total)
        return Manifest.Model(repo: repo, revision: rev.sha, license: nil, min_working_set_gib: minGiB,
                              files: files, experimental: true)
    }

    static func modelFiles(_ entries: [Entry]) throws -> [Manifest.File] {
        let selected = entries.filter {
            $0.type == "file" && isName($0.path) &&
                ($0.path.hasSuffix(".json") || $0.path.hasSuffix(".safetensors") ||
                 $0.path == "tiktoken.model" || $0.path == "tokenizer.model" ||
                 $0.path == "merges.txt" || $0.path == "chat_template.jinja")
        }
        let names = Set(selected.map(\.path))
        let hasTokenizer = names.contains("tokenizer.json") || names.contains("tiktoken.model")
        guard names.count == selected.count, names.contains("config.json"),
              hasTokenizer, names.contains(where: { $0.hasSuffix(".safetensors") }) else {
            throw SourceError.unsupported
        }
        return try selected.map { entry in
            guard entry.size > 0, entry.size <= (Int64.max - (2 << 30)) / Int64(selected.count),
                  !entry.path.hasSuffix(".safetensors") || entry.lfs != nil else { throw SourceError.unavailable }
            if let lfs = entry.lfs {
                guard isHex(lfs.oid, count: 64) else { throw SourceError.unavailable }
                return Manifest.File(path: entry.path, size: entry.size, sha256: lfs.oid)
            }
            guard isHex(entry.oid, count: 40) else { throw SourceError.unavailable }
            return Manifest.File(path: entry.path, size: entry.size, sha256: "", gitBlobOID: entry.oid)
        }.sorted { $0.path < $1.path }
    }

    private static func read(_ value: String, session: URLSession, allowPaginationHeader: Bool = false) async throws -> Data {
        let request = URLRequest(url: URL(string: value)!, timeoutInterval: 20)
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw SourceError.unavailable }
        if response.statusCode == 401 || response.statusCode == 403 { throw SourceError.gated }
        if response.statusCode == 404 { throw SourceError.notFound }
        guard response.statusCode == 200,
              (allowPaginationHeader || response.value(forHTTPHeaderField: "Link") == nil) else { throw SourceError.unavailable }
        let limit = 4 << 20
        guard response.expectedContentLength <= limit else { throw SourceError.unavailable }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw SourceError.unavailable }
            data.append(byte)
        }
        return data
    }

    private static func isName(_ value: String) -> Bool {
        (1...96).contains(value.utf8.count) && value.first != "." &&
            value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
                (97...122).contains($0) || [45, 46, 95].contains($0) }
    }

    private static func isHex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
