import Foundation

/// One paper in the research library, with the reading a member wrote about it.
/// Stored with the team, like customers. The rules for finding, merging and asking live in MyteamResearch.
public struct Paper: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var title: String
    public var previousTitle: String?
    public var arxivVersion: String?
    public var subjects: [String]?
    public var topic: String?
    public var authors: [String]
    public var year: Int?
    /// Without its version, e.g. "2612.37085".
    public var arxiv: String?
    public var doi: String?
    /// Where the paper is on the web, when it has neither id or as well.
    public var link: String?
    /// A PDF on this Mac.
    public var pdf: String?
    public var tags: [String]
    /// The member's reading, as markdown. Empty when the paper was only listed or added by hand.
    public var reading: String
    public var added: Date
    /// The task that produced it, e.g. the daily task's title.
    public var task: String?
    /// The member who wrote the reading.
    public var employeeID: String?
    public var employee: String?

    public init(id: UUID = UUID(), title: String, authors: [String] = [], year: Int? = nil, arxiv: String? = nil, doi: String? = nil,
                link: String? = nil, pdf: String? = nil, tags: [String] = [], reading: String = "", added: Date = Date(),
                task: String? = nil, employeeID: String? = nil, employee: String? = nil) {
        self.id = id
        self.title = title
        self.authors = authors
        self.year = year
        self.arxiv = arxiv
        self.doi = doi
        self.link = link
        self.pdf = pdf
        self.tags = tags
        self.reading = reading
        self.added = added
        self.task = task
        self.employeeID = employeeID
        self.employee = employee
    }

    public func validate() throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ClientError("文献缺少标题。") }
    }
}
