import Foundation

struct WidgetState: Codable, Equatable {
    static let kind = "SuikoujiToday"
    // The widget's normal home directory is inside its sandbox.
    static let file = URL(fileURLWithPath: String(cString: getpwuid(getuid()).pointee.pw_dir))
        .appendingPathComponent("Library/Application Support/随口记/Widget/tasks.json")
    static let list = URL(string:"suikouji://list")!
    static let android = URL(string:"suikouji://android")!

    struct Row: Codable, Identifiable, Equatable {
        let item: Todo
        let key: UUID
        var id: Int { item.id }
        var link: URL { URL(string:"suikouji://done/\(key.uuidString)")! }
    }

    let rows: [Row]
    let total: Int
    let status: String
    let connected: Bool
    let micKey: UUID
    var micLink: URL { URL(string:"suikouji://record/\(micKey.uuidString)")! }

    static func load() throws -> WidgetState {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf:file))
    }
}

struct Todo: Codable, Identifiable, Equatable {
    let id: Int
    let title: String
    let due: String?
    let done: Int
    let urgent: Int
    let updated: Int

    var timeLabel: String {
        guard let due else { return "" }
        let parts = due.split(separator: "T")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyy-MM-dd"
        let date: String
        switch String(parts[0]) {
        case f.string(from: Date()): date = "今天"
        case f.string(from: Date().addingTimeInterval(86400)): date = "明天"
        default: date = String(parts[0].suffix(5)).replacingOccurrences(of: "-", with: "/")
        }
        return parts.count == 2 ? "\(date) \(parts[1])" : date
    }
}
