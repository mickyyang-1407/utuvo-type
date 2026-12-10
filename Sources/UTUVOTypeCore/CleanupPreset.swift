import Foundation

/// 智慧整理模式／範本（對標 Superwhisper Modes 與聲筆自訂指令）。
/// 預設模式（`default`）指示為空字串，確保既有提示詞與輸出把關完全不變。
public struct CleanupPreset: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var nameEn: String
    public var instruction: String
    public let isBuiltIn: Bool

    public static let maxInstructionCharacters = 600

    public init(id: String, name: String, nameEn: String, instruction: String, isBuiltIn: Bool = false) {
        self.id = id
        self.name = name
        self.nameEn = nameEn
        self.instruction = instruction
        self.isBuiltIn = isBuiltIn
    }

    public func localizedName(zh: Bool) -> String {
        if zh { return name.isEmpty ? nameEn : name }
        return nameEn.isEmpty ? name : nameEn
    }

    public static let builtIns: [CleanupPreset] = [
        CleanupPreset(
            id: "default",
            name: "一般聽寫",
            nameEn: "Default",
            instruction: "",
            isBuiltIn: true
        ),
        CleanupPreset(
            id: "email",
            name: "專業書信",
            nameEn: "Email",
            instruction: "整理成簡潔禮貌的電子郵件語氣並適當分段，不要自行補上沒說過的人名或結尾署名。",
            isBuiltIn: true
        ),
        CleanupPreset(
            id: "notes",
            name: "重點條列",
            nameEn: "Bullet Notes",
            instruction: "將說話重點整理成清楚的編號清單或條列筆記，保留所有數字、日期與待辦事項。",
            isBuiltIn: true
        ),
        CleanupPreset(
            id: "chat",
            name: "自然聊天",
            nameEn: "Casual Chat",
            instruction: "整理成簡短自然的對話口吻與標點，不要改成正式書面腔。",
            isBuiltIn: true
        ),
        CleanupPreset(
            id: "social",
            name: "社群貼文",
            nameEn: "Social Post",
            instruction: "整理成節奏俐落、分段清楚的貼文口吻；不要自行加上沒說過的 hashtag 或表情符號。",
            isBuiltIn: true
        )
    ]

    public static func resolve(id: String, customPresets: [CleanupPreset]) -> CleanupPreset {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if let found = (builtIns + customPresets).first(where: { $0.id == trimmed }) {
            return found
        }
        return builtIns[0]
    }

    public static func promptBlock(for instruction: String) -> String {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let clamped = String(trimmed.prefix(maxInstructionCharacters))
        let escaped = clamped
            .replacingOccurrences(of: "<<<", with: "‹‹‹", options: .literal)
            .replacingOccurrences(of: ">>>", with: "›››", options: .literal)
        return "\n本次整理模式指示（仍須嚴守上述不可捏造、不可代答、不可改數字與人稱的規則）：<<<\(escaped)>>>"
    }
}
