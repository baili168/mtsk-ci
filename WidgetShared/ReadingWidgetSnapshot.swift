import CryptoKit
import Foundation

struct ReadingWidgetLink: Codable, Equatable, Sendable {
    enum Library: String, Codable, Sendable { case online, local }
    let library: Library
    let token: String

    init(library: Library, bookID: String) {
        self.library = library
        token = Self.digest(bookID)
    }

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func validToken(_ token: String) -> Bool {
        token.utf8.count == 64 && token.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private enum CodingKeys: String, CodingKey { case library, token }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        library = try values.decode(Library.self, forKey: .library)
        token = try values.decode(String.self, forKey: .token)
        guard Self.validToken(token) else {
            throw DecodingError.dataCorruptedError(forKey: .token, in: values, debugDescription: "Invalid reading link")
        }
    }

    var url: URL {
        URL(string: "mtsk://continue-reading/\(library.rawValue)/\(token)")!
    }

    init?(url: URL) {
        let path = url.pathComponents
        guard url.scheme?.lowercased() == "mtsk", url.host == "continue-reading",
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil, path.count == 3,
              let library = Library(rawValue: path[1]), Self.validToken(path[2]) else { return nil }
        self.library = library
        token = path[2]
    }
}

#if !SELF_SIGNED_FULL_ACCESS || MTSK_WIDGET_EXTENSION
/// A single atomic file keeps the cover and reading position from different books from mixing.
struct ReadingWidgetSnapshot: Codable, Equatable, Sendable {
    let book: ReadingWidgetLink
    let title: String
    let chapter: String
    let percent: Int?
    let coverKey: String
    var thumbnail: Data?

    static let groupID = "group.com.mantou.mtsk"
    static let filename = "continue-reading-v1.json"
    static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)?
            .appendingPathComponent(filename)
    }

    static func read(from file: URL) throws -> Self? {
        do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    @discardableResult
    static func write(_ value: Self?, to file: URL) throws -> Bool {
        let old = try? read(from: file)
        if let value {
            guard old != value else { return false }
            try JSONEncoder().encode(value).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } else {
            guard FileManager.default.fileExists(atPath: file.path) else { return false }
            try FileManager.default.removeItem(at: file)
        }
        return true
    }
}
#endif
