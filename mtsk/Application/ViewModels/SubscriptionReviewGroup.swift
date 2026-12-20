import Foundation

/// One subscription's checked snapshot inside the combined review sheet.
struct SubscriptionReviewGroup: Identifiable {
    let feed: SourceSubscription
    let batch: SourceBatchImport

    var id: UUID { feed.id }
    var preview: SourceImportPreview { batch.preview }
}
