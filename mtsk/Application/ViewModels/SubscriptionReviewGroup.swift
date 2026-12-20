import Foundation

/// One subscription's checked snapshot inside the combined review sheet.
struct SubscriptionReviewGroup: Identifiable {
    let feed: SourceSubscription
    let batch: SourceBatchImport

    var id: UUID { feed.id }
    var preview: SourceImportPreview { batch.preview }
    /// Rows this feed owns or can newly claim. The file may also list sources
    /// bound to another subscription; those are not this group's business.
    var visibleItems: [SourceImportPreview.Item] {
        preview.items.filter { $0.status == .new || feed.members[$0.alias] != nil }
    }
}
