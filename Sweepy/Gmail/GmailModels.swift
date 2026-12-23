import Foundation

// Shapes of the Gmail REST API's JSON (only the fields Sweepy uses).

struct GRef: Decodable {
    var id: String
    var threadId: String?
}

struct GMessageList: Decodable {
    var messages: [GRef]?
    var nextPageToken: String?
}

struct GHeader: Codable {
    var name: String
    var value: String
}

struct GBody: Codable {
    var size: Int?
    var data: String?
    var attachmentId: String?
}

struct GPart: Codable {
    var partId: String?
    var mimeType: String?
    var filename: String?
    var headers: [GHeader]?
    var body: GBody?
    var parts: [GPart]?
}

struct GMessage: Codable {
    var id: String
    var threadId: String
    var labelIds: [String]?
    var snippet: String?
    var internalDate: String?
    var payload: GPart?

    func header(_ name: String) -> String? {
        payload?.headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    var date: Date {
        guard let ms = internalDate.flatMap(Double.init) else { return .distantPast }
        return Date(timeIntervalSince1970: ms / 1000)
    }
}

struct GThreadRef: Decodable {
    var id: String
    /// Changes whenever anything in the conversation changes (new email, label, read state).
    var historyId: String?
}

struct GThreadList: Decodable {
    var threads: [GThreadRef]?
    var nextPageToken: String?
}

struct GThread: Decodable {
    var id: String
    var messages: [GMessage]?
}

struct GHistoryList: Decodable {
    struct Record: Decodable {
        struct Added: Decodable { var message: GMessage }
        var messagesAdded: [Added]?
    }
    var history: [Record]?
    var nextPageToken: String?
    var historyId: String?
}

struct GLabel: Codable {
    struct Color: Codable { var backgroundColor: String?; var textColor: String? }
    var id: String?
    var name: String
    var labelListVisibility: String?
    var messageListVisibility: String?
    /// "system" (INBOX, SPAM ...) or "user" (labels you made).
    var type: String?
    var color: Color?
}

struct GLabelList: Decodable {
    var labels: [GLabel]?
}

struct GDraft: Codable {
    var id: String?
    var message: GMessage?
}

struct GDraftList: Decodable {
    var drafts: [GDraft]?
    var nextPageToken: String?
}

/// The body for creating or updating a draft.
struct GDraftWrite: Encodable {
    struct Message: Encodable { var raw: String; var threadId: String? }
    var id: String?
    var message: Message
}

struct GFilter: Codable {
    struct Criteria: Codable { var from: String? }
    struct Action: Codable { var addLabelIds: [String]?; var removeLabelIds: [String]? }
    var id: String?
    var criteria: Criteria?
    var action: Action?
}

struct GFilterList: Decodable {
    var filter: [GFilter]?
}

struct GProfile: Decodable {
    var emailAddress: String
    var historyId: String
}

struct GEmpty: Decodable {}

struct GErrorEnvelope: Decodable {
    struct Detail: Decodable {
        struct Reason: Decodable { var reason: String? }
        var code: Int?
        var message: String?
        var errors: [Reason]?
    }
    var error: Detail
}
