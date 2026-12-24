import Foundation
import Security

enum AvionAuth {
    static let tokenFileURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Avion", isDirectory: true)
        .appendingPathComponent(".api_token")

    static let token: String = {
        let url = tokenFileURL
        if let existing = try? String(contentsOf: url, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            return existing
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let generated: String
        if status == errSecSuccess {
            generated = Data(bytes).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        } else {
            generated = UUID().uuidString.replacingOccurrences(of: "-", with: "")
                + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: url.path,
            contents: generated.data(using: .utf8),
            attributes: [.posixPermissions: 0o600]
        )
        return generated
    }()

    static func attach(to request: inout URLRequest) {
        request.setValue(token, forHTTPHeaderField: "X-Avion-Token")
    }

    static func appendTokenQuery(to urlString: String) -> String {
        let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token
        let sep = urlString.contains("?") ? "&" : "?"
        return "\(urlString)\(sep)token=\(encoded)"
    }
}
