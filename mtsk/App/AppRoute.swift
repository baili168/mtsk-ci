//
//  AppRoute.swift
//  mtsk
//
//  Created by Codex on 2026/9/10.
//

import Foundation

enum AppRoute: Hashable, Codable, Sendable {
    case siteManager
    case sourceDetail(alias: String)
    case meSettings(initialDestination: MeDestination? = nil)
    case readingHistory
    case cloudBackup
    case announcement
    case about
    case shelfGroups
    case search(query: String? = nil, scopeID: String? = nil)
    case discoverSourcePicker
    case bookDetail(sourceID: String, detailURL: String, bookID: String? = nil)
    case chapterList(sourceID: String, detailURL: String, bookID: String? = nil)
    case reader(bookID: String, sourceID: String, locator: ReaderLocator? = nil)

    private enum CodingKeys: String, CodingKey {
        case kind
        case alias
        case meDestination
        case query
        case scopeID
        case sourceID
        case detailURL
        case bookID
        case locator
    }

    private enum Kind: String, Codable {
        case siteManager
        case sourceDetail
        case meSettings
        case readingHistory
        case cloudBackup
        case announcement
        case about
        case shelfGroups
        case search
        case discoverSourcePicker
        case bookDetail
        case chapterList
        case reader
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .siteManager:
            self = .siteManager
        case .sourceDetail:
            let alias = try container.decode(String.self, forKey: .alias)
            self = .sourceDetail(alias: alias)
        case .meSettings:
            let rawDestination = try container.decodeIfPresent(String.self, forKey: .meDestination)
            let decodedDestination = Self.decodeMeDestination(rawDestination)
            if decodedDestination == .cloudBackup {
                self = .cloudBackup
            } else if decodedDestination == .about {
                self = .about
            } else {
                self = .meSettings(initialDestination: decodedDestination)
            }
        case .readingHistory:
            self = .readingHistory
        case .cloudBackup:
            self = .cloudBackup
        case .announcement:
            self = .announcement
        case .about:
            self = .about
        case .shelfGroups:
            self = .shelfGroups
        case .search:
            let query = try container.decodeIfPresent(String.self, forKey: .query)
            let scopeID = try container.decodeIfPresent(String.self, forKey: .scopeID)
            self = .search(query: query, scopeID: scopeID)
        case .discoverSourcePicker:
            self = .discoverSourcePicker
        case .bookDetail:
            let sourceID = try container.decode(String.self, forKey: .sourceID)
            let detailURL = try container.decode(String.self, forKey: .detailURL)
            let bookID = try container.decodeIfPresent(String.self, forKey: .bookID)
            self = .bookDetail(sourceID: sourceID, detailURL: detailURL, bookID: bookID)
        case .chapterList:
            let sourceID = try container.decode(String.self, forKey: .sourceID)
            let detailURL = try container.decode(String.self, forKey: .detailURL)
            let bookID = try container.decodeIfPresent(String.self, forKey: .bookID)
            self = .chapterList(sourceID: sourceID, detailURL: detailURL, bookID: bookID)
        case .reader:
            let bookID = try container.decode(String.self, forKey: .bookID)
            let sourceID = try container.decode(String.self, forKey: .sourceID)
            let locator = try container.decodeIfPresent(ReaderLocator.self, forKey: .locator)
            self = .reader(bookID: bookID, sourceID: sourceID, locator: locator)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .siteManager:
            try container.encode(Kind.siteManager, forKey: .kind)
        case .sourceDetail(let alias):
            try container.encode(Kind.sourceDetail, forKey: .kind)
            try container.encode(alias, forKey: .alias)
        case .meSettings(let initialDestination):
            try container.encode(Kind.meSettings, forKey: .kind)
            try container.encodeIfPresent(Self.encodeMeDestination(initialDestination), forKey: .meDestination)
        case .readingHistory:
            try container.encode(Kind.readingHistory, forKey: .kind)
        case .cloudBackup:
            try container.encode(Kind.cloudBackup, forKey: .kind)
        case .announcement:
            try container.encode(Kind.announcement, forKey: .kind)
        case .about:
            try container.encode(Kind.about, forKey: .kind)
        case .shelfGroups:
            try container.encode(Kind.shelfGroups, forKey: .kind)
        case .search(let query, let scopeID):
            try container.encode(Kind.search, forKey: .kind)
            try container.encodeIfPresent(query, forKey: .query)
            try container.encodeIfPresent(scopeID, forKey: .scopeID)
        case .discoverSourcePicker:
            try container.encode(Kind.discoverSourcePicker, forKey: .kind)
        case .bookDetail(let sourceID, let detailURL, let bookID):
            try container.encode(Kind.bookDetail, forKey: .kind)
            try container.encode(sourceID, forKey: .sourceID)
            try container.encode(detailURL, forKey: .detailURL)
            try container.encodeIfPresent(bookID, forKey: .bookID)
        case .chapterList(let sourceID, let detailURL, let bookID):
            try container.encode(Kind.chapterList, forKey: .kind)
            try container.encode(sourceID, forKey: .sourceID)
            try container.encode(detailURL, forKey: .detailURL)
            try container.encodeIfPresent(bookID, forKey: .bookID)
        case .reader(let bookID, let sourceID, let locator):
            try container.encode(Kind.reader, forKey: .kind)
            try container.encode(bookID, forKey: .bookID)
            try container.encode(sourceID, forKey: .sourceID)
            try container.encodeIfPresent(locator, forKey: .locator)
        }
    }

    private static func decodeMeDestination(_ rawValue: String?) -> MeDestination? {
        guard let rawValue else { return nil }
        // A legacy navigation snapshot may still point at the removed RSS
        // manager. Treat it like an absent destination and restore Settings.
        guard rawValue != "rssSubscriptions" else { return nil }
        return MeDestination(rawValue: rawValue)
    }

    private static func encodeMeDestination(_ destination: MeDestination?) -> String? {
        destination?.rawValue
    }
}
