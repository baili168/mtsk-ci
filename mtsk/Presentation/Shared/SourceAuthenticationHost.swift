//
//  SourceAuthenticationHost.swift
//  mtsk
//
//  主书源工作流（Reader / Search / SourceDetail）的唯一登录/验证呈现入口
//  （根导航或独立模态导航各自一个）。RSS 订阅页保留自有登录页。
//  产品页只向 SourceAuthenticationCoordinator 发 request，不拥有 .sheet；
//  恢复执行也在这里统一触发，凭一次性、带身份的令牌。
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

extension View {
    /// A full-screen cover cannot ask the obscured root controller to present a
    /// second sheet. Keep a single login host in the modal's own presentation tree.
    @MainActor
    func sourceAuthenticationScope(_ coordinator: SourceAuthenticationCoordinator? = nil) -> some View {
        modifier(SourceAuthenticationScope(coordinator: coordinator))
    }
}

@MainActor
private struct SourceAuthenticationScope: ViewModifier {
    @EnvironmentObject private var container: DependencyContainer
    @StateObject private var coordinator: SourceAuthenticationCoordinator

    init(coordinator: SourceAuthenticationCoordinator?) {
        _coordinator = StateObject(wrappedValue: coordinator ?? SourceAuthenticationCoordinator())
    }

    func body(content: Content) -> some View {
        content.environmentObject(coordinator)
            .background {
                SourceAuthenticationHost(coordinator: coordinator,
                    service: container.legadoAccessActionService,
                    toastCenter: container.sourceScriptToastCenter,
                    loginRejections: container.sourceLoginRejections,
                    sourceRepository: container.sourceRepository,
                    onInvalidateSourceCache: { container.invalidateXBSResponseCache(for: $0) })
            }
    }
}

struct SourceAuthenticationHost: View {
    @ObservedObject var coordinator: SourceAuthenticationCoordinator
    let service: LegadoAccessActionService
    var toastCenter: SourceScriptToastCenter? = nil
    var loginRejections: SourceLoginRejectionStore? = nil
    var sourceRepository: SQLiteSourceRepository? = nil
    var onInvalidateSourceCache: (([StoredSource]) -> Void)? = nil

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .sheet(item: coordinator.bindingForSheet()) { payload in
                PreparedSourceLoginSheet(payload: payload, coordinator: coordinator) { source in
                    LegadoSourceLoginSheet(
                        payload: payload,
                        source: source,
                        service: service,
                        coordinator: coordinator,
                        toastCenter: toastCenter,
                        loginRejections: loginRejections,
                        sourceRepository: sourceRepository,
                        onInvalidateSourceCache: onInvalidateSourceCache,
                        onAuthenticated: {
                            guard let resumed = coordinator.completeAuthentication(requestID: payload.requestID) else { return }
                            Task { await runResume(resumed) }
                        }
                    )
                }
                .id(payload.requestID)
                .background {
                    #if canImport(UIKit)
                    SourceLoginSheetLifetimeObserver {
                        // 兜底处理宿主被移除：按钮和下滑已主动取消事务。
                        // 全屏书源浏览器的 onDisappear 不算关闭。
                        coordinator.cancel(requestID: payload.requestID)
                    }
                    .id(payload.requestID)
                    .frame(width: 0, height: 0)
                    #endif
                }
            }
            .alert(item: $coordinator.resumeFailure) { failure in
                Alert(
                    title: Text("登录后恢复失败"),
                    message: Text(failure.message),
                    dismissButton: .default(Text("知道了"))
                )
            }
    }

    @MainActor
    private func runResume(_ resumed: (token: SourceAuthResumeToken, action: AuthResumeAction)) async {
        guard coordinator.notifyResuming(token: resumed.token) else { return }
        let outcome = await XBSRequestCacheContext.$bypassRead.withValue(true) {
            await resumed.action.run(resumed.token)
        }
        coordinator.notifyResumeCompleted(
            token: resumed.token,
            outcome: outcome,
            failureMessage: resumed.action.failureMessage
        )
    }
}

/// Build the execution model once, away from the UI. In particular, XBS may
/// require decoding the original source JSON and rebuilding its partition key.
private struct PreparedSourceLoginSheet<Content: View>: View {
    let payload: SourceLoginSheetPayload
    let coordinator: SourceAuthenticationCoordinator
    @ViewBuilder let content: (LegadoBookSource) -> Content
    @State private var prepared: LegadoBookSource?

    var body: some View {
        Group {
            if let prepared {
                content(prepared)
            } else {
                VStack(spacing: 16) {
                    ProgressView("正在加载登录页面…")
                    Button("关闭") { coordinator.cancel(requestID: payload.requestID) }
                        .accessibilityIdentifier("source.login.close")
                }
            }
        }
        .task(id: payload.requestID) {
            guard prepared == nil else { return }
            let stored = payload.source
            let model = await Task.detached(priority: .userInitiated) {
                LegadoExecutionSourceFactory.makeForAuthentication(from: stored)
            }.value
            guard !Task.isCancelled, coordinator.pending?.id == payload.requestID else { return }
            prepared = model
        }
    }
}

#if canImport(UIKit)
private struct SourceLoginSheetLifetimeObserver: UIViewRepresentable {
    let onRemoved: () -> Void

    final class Coordinator {
        let onRemoved: () -> Void
        init(onRemoved: @escaping () -> Void) { self.onRemoved = onRemoved }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onRemoved: onRemoved) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        // SwiftUI 销毁时的状态更新放到下一轮主线程，避免在视图更新中发布。
        DispatchQueue.main.async { coordinator.onRemoved() }
    }
}
#endif

/// 为详情页、视频、漫画、有声书等业务页提供统一的「登录后恢复」派发入口，避免各视图重复查询书源与鉴权协调器样板代码。
@MainActor
enum SourceAuthRecoveryLauncher {
    static func requestLoginAndResume(
        sourceID: String,
        reason: String,
        kind: AuthResumeKind,
        bookID: String? = nil,
        chapterID: String? = nil,
        container: DependencyContainer,
        onUnavailable: ((String) -> Void)? = nil,
        resume: @escaping @MainActor () async -> Bool
    ) {
        let trimmedID = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            onUnavailable?("未找到对应的书源，请前往「书源管理」手动登录。")
            return
        }
        Task { @MainActor in
            var stored = try? await container.sourceRepository.fetchSource(alias: trimmedID)
            if stored == nil {
                stored = try? await container.sourceRepository.fetchSource(bookSourceUrl: trimmedID)
            }
            guard let stored else {
                onUnavailable?("未找到该书源（\(trimmedID)），可能已被删除。")
                return
            }
            let authSource = LegadoExecutionSourceFactory.makeForAuthentication(from: stored)
            guard container.legadoAccessActionService.hasLoginEntry(for: authSource) || LegadoAccessActionService.manualSiteLoginRequest(for: authSource) != nil else {
                onUnavailable?("该书源未配置登录入口，请检查书源设置或更换书源。")
                return
            }
            container.sourceAuthCoordinator.requestLoginAndResume(
                source: stored,
                reason: reason,
                intent: AuthResumeIntent(
                    context: AuthResumeContext(bookID: bookID, chapterID: chapterID),
                    action: AuthResumeAction(kind: kind) { _ in
                        let ok = await resume()
                        return ok ? .resumed : .failed
                    }
                )
            )
        }
    }
}
