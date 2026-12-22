import Foundation

/// Derived display data belongs to the bookshelf model, not SwiftUI body evaluation.
@MainActor
final class BookshelfDisplayCache {
    private struct Key: Equatable {
        let revision: UInt64
        let selection: BookshelfShelfSelection
        let mode: BookshelfSortMode
        let pinned: [String]
        let validGroupIDs: Set<String>?
        let calendar: Calendar
    }

    private var key: Key?
    private var result: [BookshelfItemViewData] = []
    private(set) var computationCount = 0

    func value(
        books: [BookshelfItemViewData],
        revision: UInt64,
        selection: BookshelfShelfSelection,
        mode: BookshelfSortMode,
        pinned: [String],
        validGroupIDs: Set<String>? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [BookshelfItemViewData] {
        _ = now
        let next = Key(
            revision: revision,
            selection: selection,
            mode: mode,
            pinned: pinned,
            validGroupIDs: validGroupIDs,
            calendar: calendar
        )
        if key == next { return result }

        let base = books.filter { item in
            let resolvedGroupID = BookshelfCustomGroups.resolvedGroupID(item.groupID, validGroupIDs: validGroupIDs)
            switch selection {
            case .primary:
                return resolvedGroupID == nil
            case .custom(let id):
                return resolvedGroupID == id
            }
        }
        let sorted = base.sorted { lhs, rhs in
            switch mode {
            case .readingTime, .updateTime: return lhs.updatedAt > rhs.updatedAt
            case .addedTime: return lhs.createdAt > rhs.createdAt
            case .mixed:
                // Mixed mode also follows the last reading/update time so the
                // shelf never appears "random" within the same day.
                return lhs.updatedAt > rhs.updatedAt
            }
        }
        result = BookshelfPinStore.applying(pinned, to: sorted)
        key = next
        computationCount += 1
        return result
    }
}
