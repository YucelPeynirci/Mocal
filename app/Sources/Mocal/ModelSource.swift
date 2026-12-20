import Foundation

/// Resolve a public Hugging Face model page to a fixed set of model files.
enum ModelSource {
    enum SourceError: LocalizedError {
        case invalidURL, unavailable, unsupported
        var errorDescription: String? {
            switch self {
            case .invalidURL: return "Enter a public Hugging Face model URL, such as https://huggingface.co/owner/model."
            case .unavailable: return "Couldn’t read the model from Hugging Face. Check the link and try again."
            case .unsupported: return "Choose an MLX Qwen4 MoE checkpoint with SafeTensors weights and a tokenizer."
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
    private struct Config: Decodable { let model_type: String }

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

    static func resolve(_ input: String) async throws -> Manifest.Model {
        let repo = try repository(input)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let hub = "https://huggingface.co"
        let rev = try JSONDecoder().decode(Revision.self, from: await read("\(hub)/api/models/\(repo)", session: session))
        guard isHex(rev.sha, count: 40) else { throw SourceError.unavailable }
        let tree = try JSONDecoder().decode([Entry].self, from: await read("\(hub)/api/models/\(repo)/tree/\(rev.sha)", session: session))
        let files = try modelFiles(tree)
        let config = try JSONDecoder().decode(Config.self, from: await read("\(hub)/\(repo)/resolve/\(rev.sha)/config.json", session: session))
        guard ["qwen4_moe", "qwen4_moe_text"].contains(config.model_type) else { throw SourceError.unsupported }
        return Manifest.Model(repo: repo, revision: rev.sha, license: nil, min_working_set_gib: 6,
                              files: files, experimental: true)
    }

    static func modelFiles(_ entries: [Entry]) throws -> [Manifest.File] {
        let selected = entries.filter {
            $0.type == "file" && isName($0.path) &&
                ($0.path.hasSuffix(".json") || $0.path.hasSuffix(".safetensors") || $0.path == "tokenizer.model" ||
                 $0.path == "merges.txt" || $0.path == "chat_template.jinja")
        }
        let names = Set(selected.map(\.path))
        guard names.count == selected.count, names.contains("config.json"),
              names.contains("tokenizer.json"), names.contains(where: { $0.hasSuffix(".safetensors") }) else {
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

    private static func read(_ value: String, session: URLSession) async throws -> Data {
        let request = URLRequest(url: URL(string: value)!, timeoutInterval: 20)
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.value(forHTTPHeaderField: "Link") == nil else { throw SourceError.unavailable }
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
