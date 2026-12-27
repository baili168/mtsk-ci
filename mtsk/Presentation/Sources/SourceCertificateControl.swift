import SwiftUI
import UniformTypeIdentifiers

/// The source cannot provide its own certificate. Only a local file selection
/// and a second, explicit confirmation can change the device's trust store.
struct SourceCertificateControl: View {
    let source: StoredSource
    let repository: SQLiteSourceRepository
    let endpoint: String
    @State private var installed: SourceTrustAnchor?
    @State private var pending: SourceTrustAnchor?
    @State private var selecting = false
    @State private var busy = true
    @State private var errorMessage: String?

    var body: some View {
        DisclosureGroup(installed == nil ? "HTTPS 证书 · 系统验证" : "HTTPS 证书 · 已添加本地信任") {
            VStack(alignment: .leading, spacing: 10) {
                Text(endpoint).font(.subheadline).textSelection(.enabled)
                Text("系统验证失败时，可为此书源添加你信任的证书（DER 格式）。仅用于此站点，不随书源分享或备份。书源被替换或删除后需重新添加。")
                    .font(.footnote).foregroundStyle(.secondary)
                if let installed {
                    Text("SHA-256：\(installed.fingerprint)").font(.caption.monospaced()).textSelection(.enabled)
                    Button("移除本地信任", role: .destructive) { save(nil) }
                } else {
                    Button("选择本地证书…") { selecting = true }
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(.red).font(.footnote) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            .disabled(busy)
        }
        .accessibilityIdentifier("source.detail.certificate")
        .task {
            defer { busy = false }
            do { installed = try await repository.trustAnchor(for: source.normalized) }
            catch { errorMessage = "无法读取本地证书，请重新打开详情。" }
        }
        .fileImporter(isPresented: $selecting, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): prepare(url)
            case .failure: errorMessage = "未能读取证书文件。"
            }
        }
        .alert("仅信任此书源的证书？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { candidate in
            Button("取消", role: .cancel) {}
            Button("已核对，添加信任", role: .destructive) { save(candidate) }
        } message: { candidate in
            Text("站点：\(endpoint)\n请通过可靠渠道核对 SHA-256 指纹。错误的证书可能让他人读取登录信息和阅读内容。\n\(candidate.fingerprint)")
        }
    }

    private func prepare(_ url: URL) {
        busy = true
        errorMessage = nil
        let sourceURL = source.source.sourceUrl
        Task { @MainActor in
            defer { busy = false }
            let candidate = await Task.detached(priority: .userInitiated) { () -> SourceTrustAnchor? in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
                defer { try? file.close() }
                guard let data = try? file.read(upToCount: 65_537) else { return nil }
                return SourceTrustAnchor(sourceURL: sourceURL, certificate: data)
            }.value
            if let candidate { pending = candidate }
            else { errorMessage = "证书无效。请选择不超过 64 KiB 的 DER 公钥证书，不要选择私钥。" }
        }
    }

    private func save(_ candidate: SourceTrustAnchor?) {
        busy = true
        errorMessage = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                try await repository.setTrustAnchor(candidate?.certificate, for: source)
                installed = candidate
            } catch { errorMessage = "未能保存，请刷新书源详情后重试。" }
        }
    }
}
