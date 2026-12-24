import Foundation

struct HealthResponse: Decodable, Sendable {
    let ok: Bool
    let sandbox: String
    let vm: String
    let services: [String: ServiceHealth]
}

struct ServiceHealth: Decodable, Sendable {
    let ok: Bool
    let detail: String?
    let error: String?
}

struct StartTaskResponse: Decodable, Sendable {
    let task_id: String
    let sandbox: String
    let message: String
}

struct LogEntry: Identifiable, Sendable {
    let id = UUID()
    let timestamp: String
    let kind: String
    let message: String
}

struct PendingPrompt: Identifiable, Sendable {
    let id: String
    let question: String
}


struct HistoryResponse: Decodable, Sendable {
    let items: [HistoryItem]
}

struct HistoryItem: Decodable, Identifiable, Sendable {
    let id: String
    let kind: String
    let query: String
    let state: String
    let summary: String
    let created_at: String
    let updated_at: String
}


struct GroundTarget: Identifiable, Sendable {
    let id = UUID()
    let label: String
    let xNorm: Double
    let yNorm: Double
    let logicalX: Double
    let logicalY: Double
}
