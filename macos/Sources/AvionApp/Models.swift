import Foundation

struct HealthResponse: Decodable, Sendable {
    let ok: Bool
    let sandbox: String
    let vm: String
    let services: [String: ServiceHealth]
    let vision_direct: Bool?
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

struct StepBadge: Identifiable, Sendable {
    let id = UUID()
    let icon: String
    let label: String
    let detail: String?
    let isError: Bool
    let isDone: Bool

    init(icon: String, label: String, detail: String? = nil, isError: Bool = false, isDone: Bool = false) {
        self.icon = icon
        self.label = label
        self.detail = detail
        self.isError = isError
        self.isDone = isDone
    }
}

struct RoutinesResponse: Decodable, Sendable {
    let items: [RoutineItem]
}

struct RoutineItem: Decodable, Identifiable, Sendable {
    var id: String { name }
    let name: String
    let commands: String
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
