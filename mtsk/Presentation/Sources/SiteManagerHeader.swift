import SwiftUI

private struct SiteManagerBackButton: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        AppBackButton(title: "返回") { dismiss() }
            .accessibilityIdentifier("source.manager.back.button")
    }
}

/// 站点页顶部导航栏：基于统一 `AppTopBar`，与筛选区共享底色。
struct SiteManagerHeader<MenuContent: View>: View {
    let totalCount: Int
    let enabledCount: Int
    var showingSubscriptions = false
    var subscriptionCount = 0
    var linkedCount = 0
    let onImport: () -> Void
    /// Subscriptions have a single batch action; a menu with one item is noise.
    var onCheckSubscriptions: (() -> Void)? = nil
    var onCancelSubscriptionCheck: (() -> Void)? = nil
    var isCheckingSubscriptions = false
    var canCheckSubscriptions = true
    @ViewBuilder let moreMenu: () -> MenuContent

    var body: some View {
        AppTopBar(
            showsBottomDivider: false,
            background: InkPaper.groupedCanvas,
            leading: {
                SiteManagerBackButton()
            },
            center: {
                VStack(spacing: 1) {
                    Text("书源管理")
                        .font(AppTypography.topBarTitle)
                        .foregroundStyle(InkPaper.primaryStyle)
                    Text(showingSubscriptions ? "\(subscriptionCount) 个订阅 · 关联 \(linkedCount) 个书源" : "共 \(totalCount) 个 · 已启用 \(enabledCount)")
                        .appFont(size: 11)
                        .foregroundStyle(InkPaper.tertiaryStyle)
                        .monospacedDigit()
                }
                .lineLimit(1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("书源管理")
                .accessibilityValue(showingSubscriptions ? "\(subscriptionCount) 个订阅" : "共 \(totalCount) 个，已启用 \(enabledCount)")
                .accessibilityAddTraits(.isHeader)
                .allowsHitTesting(false)
            },
            trailing: {
                HStack(spacing: AppSpacing.xSmall) {
                    AppTopBarIconButton(
                        systemImage: "square.and.arrow.down",
                        accessibilityLabel: "导入书源",
                        accessibilityIdentifier: "source.import.button",
                        action: onImport
                    )

                    if showingSubscriptions, let onCheckSubscriptions {
                        Button {
                            if isCheckingSubscriptions {
                                onCancelSubscriptionCheck?()
                            } else {
                                onCheckSubscriptions()
                            }
                        } label: {
                            Group {
                                if isCheckingSubscriptions {
                                    ProgressView()
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                        .font(.system(size: 17, weight: .medium))
                                        .foregroundStyle(AppPalette.navigationTint)
                                }
                            }
                            .frame(
                                width: AppControlMetrics.minimumTouchTarget,
                                height: AppControlMetrics.minimumTouchTarget
                            )
                            .contentShape(Rectangle())
                        }
                        .disabled(!isCheckingSubscriptions && !canCheckSubscriptions)
                        .accessibilityLabel(isCheckingSubscriptions ? "停止检查订阅" : "检查订阅更新")
                        .accessibilityIdentifier(isCheckingSubscriptions ? "source.feeds.stopCheck" : "source.feeds.checkAll")
                    } else {
                        Menu {
                            moreMenu()
                        } label: {
                            // 新版顶栏的图标都是无衬线描边图标，带圈的 ellipsis 在旁边显得是另一套。
                            Image(systemName: AppSkinLayout.active.siteManager.isInk ? "ellipsis" : "ellipsis.circle")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(AppPalette.navigationTint)
                                .frame(
                                    width: AppControlMetrics.minimumTouchTarget,
                                    height: AppControlMetrics.minimumTouchTarget
                                )
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("更多")
                        .accessibilityIdentifier("source.more.button")
                    }
                }
            }
        )
    }
}
