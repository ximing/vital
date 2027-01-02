import Foundation

// MARK: - AI Agent Actions & Task Draft Proposals

private struct AnyJSONSkip: Decodable {
    init(from decoder: Decoder) throws {}
}

struct AgentSubtaskProposal: Codable, Equatable, Identifiable, Sendable {
    let title: String
    let estimateMinutes: Int?

    var id: String { "\(title)|\(estimateMinutes ?? -1)" }

    enum CodingKeys: String, CodingKey {
        case title
        case estimateMinutes
    }

    init(title: String, estimateMinutes: Int? = nil) {
        self.title = title
        self.estimateMinutes = estimateMinutes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decode(String.self, forKey: .title)
        if let intVal = try? container.decode(Int.self, forKey: .estimateMinutes) {
            self.estimateMinutes = intVal
        } else if let dblVal = try? container.decode(Double.self, forKey: .estimateMinutes), dblVal.isFinite {
            self.estimateMinutes = Int(dblVal.rounded())
        } else {
            self.estimateMinutes = nil
        }
    }
}

struct AgentActionPayload: Codable, Equatable, Sendable {
    let draft: String?
    let subtasks: [AgentSubtaskProposal]?
    let deferCount: Int?

    enum CodingKeys: String, CodingKey {
        case draft
        case subtasks
        case deferCount
    }

    init(draft: String? = nil, subtasks: [AgentSubtaskProposal]? = nil, deferCount: Int? = nil) {
        self.draft = draft
        self.subtasks = subtasks
        self.deferCount = deferCount
    }

    init(from decoder: Decoder) throws {
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
            self.draft = nil
            self.subtasks = nil
            self.deferCount = nil
            return
        }
        self.draft = (try? container.decodeIfPresent(String.self, forKey: .draft)) ?? nil
        if var unkeyed = try? container.nestedUnkeyedContainer(forKey: .subtasks) {
            var parsed: [AgentSubtaskProposal] = []
            while !unkeyed.isAtEnd {
                let before = unkeyed.currentIndex
                if (try? unkeyed.decodeNil()) == true {
                    continue
                }
                if let item = try? unkeyed.decode(AgentSubtaskProposal.self) {
                    parsed.append(item)
                } else if unkeyed.currentIndex == before {
                    _ = try? unkeyed.decode(AnyJSONSkip.self)
                    if unkeyed.currentIndex == before {
                        break
                    }
                }
            }
            self.subtasks = parsed
        } else {
            self.subtasks = nil
        }
        if let intVal = try? container.decode(Int.self, forKey: .deferCount) {
            self.deferCount = intVal
        } else if let dblVal = try? container.decode(Double.self, forKey: .deferCount), dblVal.isFinite {
            self.deferCount = Int(dblVal.rounded())
        } else {
            self.deferCount = nil
        }
    }
}

struct AgentAction: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let actionType: String
    let targetType: String
    let targetId: String
    let payload: AgentActionPayload?
    let feedback: String
    let payloadSummary: String?
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case actionType
        case targetType
        case targetId
        case payload
        case feedback
        case payloadSummary
        case createdAt
    }

    init(
        id: String,
        actionType: String,
        targetType: String,
        targetId: String,
        payload: AgentActionPayload? = nil,
        feedback: String,
        payloadSummary: String? = nil,
        createdAt: String? = nil
    ) {
        self.id = id
        self.actionType = actionType
        self.targetType = targetType
        self.targetId = targetId
        self.payload = payload
        self.feedback = feedback
        self.payloadSummary = payloadSummary
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.actionType = try container.decode(String.self, forKey: .actionType)
        self.targetType = try container.decode(String.self, forKey: .targetType)
        self.targetId = try container.decode(String.self, forKey: .targetId)
        self.payload = (try? container.decodeIfPresent(AgentActionPayload.self, forKey: .payload)) ?? nil
        self.feedback = try container.decode(String.self, forKey: .feedback)
        self.payloadSummary = try container.decodeIfPresent(String.self, forKey: .payloadSummary)
        self.createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
    }
}

struct TaskDraftTrigger: Codable, Equatable, Sendable {
    let status: String // "idle" | "queued" | "pending" | "failed"
    let action: AgentAction?
}
