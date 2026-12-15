import Foundation

enum SmartField: String, Codable, CaseIterable, Identifiable {
    case title
    case artist
    case album
    case albumArtist
    case genre
    case composer
    case format
    case year

    var id: String { rawValue }

    var title: String {
        switch self {
        case .title: return "Title"
        case .artist: return "Artist"
        case .album: return "Album"
        case .albumArtist: return "Album Artist"
        case .genre: return "Genre"
        case .composer: return "Composer"
        case .format: return "Format"
        case .year: return "Year"
        }
    }

    var isYear: Bool { self == .year }
}

enum SmartOp: String, Codable, CaseIterable, Identifiable {
    case contains
    case isExactly
    case before
    case after

    var id: String { rawValue }

    var title: String {
        switch self {
        case .contains: return "contains"
        case .isExactly: return "is"
        case .before: return "is before"
        case .after: return "is after"
        }
    }

    static func options(for field: SmartField) -> [SmartOp] {
        field.isYear ? [.isExactly, .before, .after] : [.contains, .isExactly]
    }
}

struct SmartRule: Identifiable, Codable, Equatable {
    var id: UUID
    var field: SmartField
    var op: SmartOp
    var value: String

    init(id: UUID = UUID(), field: SmartField = .artist, op: SmartOp = .contains, value: String = "") {
        self.id = id
        self.field = field
        self.op = op
        self.value = value
    }
}

struct Playlist: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var isSmart: Bool
    var matchAll: Bool
    var rules: [SmartRule]
    var trackIDs: [String]

    init(
        id: UUID = UUID(),
        name: String,
        isSmart: Bool = false,
        matchAll: Bool = true,
        rules: [SmartRule] = [],
        trackIDs: [String] = []
    ) {
        self.id = id
        self.name = name
        self.isSmart = isSmart
        self.matchAll = matchAll
        self.rules = rules
        self.trackIDs = trackIDs
    }
}
