//
//  DecodedCoverImageView.swift
//  mtsk
//
//  Created by Codex on 2026/5/6.
//

import SwiftUI

#if canImport(UIKit)
import UIKit

/// 各封面位最近一次显示的图（泛型视图不能有静态存储属性，放在这里）。
/// 与 `DisplayImageDecoder` 的缓存是同一批对象，但持有引用会延长它们的寿命，所以单独设字节上限，
/// 并在内存压力时随解码缓存一起清空（`MemoryPressureCoordinator`）。
enum RecentCoverImages {
    static let byteLimit = 8 * 1024 * 1024

    static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 120
        cache.totalCostLimit = byteLimit
        return cache
    }()

    static func store(_ image: UIImage, forKey key: String) {
        cache.setObject(image, forKey: key as NSString, cost: cost(of: image))
    }

    /// 位图实际占用：行字节 × 高；拿不到 CGImage 时按像素尺寸 × 4 估算。
    static func cost(of image: UIImage) -> Int {
        if let cgImage = image.cgImage { return cgImage.bytesPerRow * cgImage.height }
        let pixels = image.size.width * image.scale * image.size.height * image.scale
        return Int(pixels.isFinite ? pixels * 4 : 0)
    }

    static func removeAll() {
        cache.removeAllObjects()
    }

    static func key(sourceID: String, coverURL: String?, localPath: String?, width: CGFloat, height: CGFloat) -> String {
        remoteKey(sourceID: sourceID, coverURL: coverURL, width: width, height: height)
            + "|" + (localPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }

    /// 不含本地路径的那部分：书源、网址、尺寸。
    static func remoteKey(sourceID: String, coverURL: String?, width: CGFloat, height: CGFloat) -> String {
        [
            sourceID,
            coverURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            "\(width)x\(height)"
        ].joined(separator: "|")
    }

    /// 封面位从 `previousKey` 换到新的一组参数时，能不能先留着正在显示的图：书源、网址、尺寸都没变，
    /// 只是本地路径不同。书架冷启动先摆的临时行没有封面缓存路径，补全后才带上，图还是同一张；
    /// 清掉会闪回占位、再解码一遍才出图。网址为空时图只来自本地路径，路径不同就是不同的图。
    static func keepsShownImage(
        previousKey: String?,
        sourceID: String,
        coverURL: String?,
        width: CGFloat,
        height: CGFloat
    ) -> Bool {
        guard let previousKey,
              coverURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return false }
        return previousKey.hasPrefix(remoteKey(sourceID: sourceID, coverURL: coverURL, width: width, height: height) + "|")
    }
}

struct DecodedCoverImageView<Placeholder: View>: View {
    let sourceID: String
    let coverURL: String?
    let localPath: String?
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat
    /// 铺开的封面不画书脊（整幅铺满时不是立在纸上的一本书）。
    var showsSpine: Bool = true
    let placeholder: () -> Placeholder

    @EnvironmentObject private var container: DependencyContainer
    @Environment(\.displayScale) private var displayScale
    @State private var loadedImage: UIImage?
    /// `loadedImage` 属于哪个封面位（`recentKey`）：换了封面才清空，同一封面重新加载时不先闪回占位。
    @State private var shownKey: String?
    @State private var loadID = UUID()
    /// 占位已经在屏幕上停留过一会儿：此后到的封面才值得淡入，首帧就有的直接显示。
    @State private var hasRenderedPlaceholder = false

    init(
        sourceID: String,
        coverURL: String?,
        localPath: String? = nil,
        width: CGFloat,
        height: CGFloat,
        cornerRadius: CGFloat,
        showsSpine: Bool = true,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.sourceID = sourceID
        self.coverURL = coverURL
        self.localPath = localPath
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
        self.showsSpine = showsSpine
        self.placeholder = placeholder
        // 从阅读器返回时详情页/发现页的视图会重建，@State 清空，首帧先画占位再异步取图，
        // 看起来像「刷新」了一下。这个封面位最近显示过的图首帧直接用，后台照常再取一次。
        let key = Self.recentKey(sourceID: sourceID, coverURL: coverURL, localPath: localPath, width: width, height: height)
        if let recent = Self.recentImages.object(forKey: key as NSString) {
            _loadedImage = State(initialValue: recent)
            _shownKey = State(initialValue: key)
        }
    }

    private static var recentImages: NSCache<NSString, UIImage> { RecentCoverImages.cache }

    private static func recentKey(sourceID: String, coverURL: String?, localPath: String?, width: CGFloat, height: CGFloat) -> String {
        RecentCoverImages.key(sourceID: sourceID, coverURL: coverURL, localPath: localPath, width: width, height: height)
    }

    private var recentKey: String {
        Self.recentKey(sourceID: sourceID, coverURL: coverURL, localPath: localPath, width: width, height: height)
    }

    var body: some View {
        Group {
            if let loadedImage {
                if AppBookCoverAppearanceKind.active.usesInkCover && showsSpine {
                    // 新版：真封面也有一道书脊，和占位封面同一种「立在纸上的书」质感；加载完淡入。
                    Image(uiImage: loadedImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: width, height: height)
                        .overlay(InkBookSpine(coverWidth: width))
                        .transition(.opacity)
                } else {
                    Image(uiImage: loadedImage)
                        .resizable()
                        .scaledToFill()
                }
            } else {
                placeholder()
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: taskKey) {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 120_000_000)
                hasRenderedPlaceholder = true
            }
            await loadImage()
        }
    }

    private var taskKey: String {
        [
            sourceID,
            coverURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            localPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            "\(width)x\(height)@\(displayScale)"
        ].joined(separator: "|")
    }

    @MainActor
    private func loadImage() async {
        let currentID = UUID()
        loadID = currentID
        // 同一封面位重新加载时保留正在显示的图（有变化时下面会换掉）；换了封面才清空，回到占位。
        if shownKey != recentKey {
            let recent = Self.recentImages.object(forKey: recentKey as NSString)
            if recent != nil || !RecentCoverImages.keepsShownImage(
                previousKey: shownKey, sourceID: sourceID, coverURL: coverURL, width: width, height: height
            ) {
                loadedImage = recent
            }
            shownKey = recentKey
        }

        let rawCoverURL = coverURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validRawURL = rawCoverURL?.isEmpty == false ? rawCoverURL : nil
        if let local = await imageFromLocalPath(localPath) {
            commit(local, loadID: currentID)
            return
        }
        guard !Task.isCancelled else { return }
        // Fast path: already cached under the plain URL (no source lookup needed).
        if let raw = validRawURL,
           RemoteCoverPipeline.dataFromDataURL(raw) == nil,
           let cachedPath = await container.coverStore.cachedPath(forRemoteURL: CoverRequestReference.strippedURL(raw)),
           let cached = await decodedImage(contentsOfFile: cachedPath) {
            commit(cached, loadID: currentID)
            return
        }

        guard let rawURL = validRawURL else {
            return
        }
        guard let payload = await RemoteCoverPipeline.resolveCoverPayload(
            sourceID: sourceID,
            rawCoverURL: rawURL,
            sourceRepository: container.sourceRepository,
            coverStore: container.coverStore,
            legadoImageDecoder: container.legadoImageDecoder
        ) else {
            return
        }
        switch payload {
        case .data(let imageData, let cacheSalt):
            if let image = await DisplayImageDecoder.shared.image(
                data: imageData,
                identity: sourceID + "|" + (cacheSalt ?? ""),
                size: CGSize(width: width, height: height),
                scale: displayScale,
                rejectsPlaceholder: true
            ) {
                commit(image, loadID: currentID)
            }
        case .cachedFile(let cachedPath, let cacheSalt):
            if let image = await decodedImage(contentsOfFile: cachedPath, cacheSalt: cacheSalt) {
                commit(image, loadID: currentID)
            }
        }
    }

    @MainActor
    private func commit(_ image: UIImage, loadID: UUID) {
        guard !Task.isCancelled, self.loadID == loadID else { return }
        RecentCoverImages.store(image, forKey: recentKey)
        shownKey = recentKey
        // 新版：网络/磁盘取回的封面从占位淡入；内存里已有的（首帧前就拿到）不做动画。经典原样替换。
        if AppSkinBehavior.active.coverFadeIn, !AppMotion.reduceMotionEnabled, loadedImage == nil, hasRenderedPlaceholder {
            withAnimation(.easeOut(duration: 0.28)) { loadedImage = image }
        } else {
            loadedImage = image
        }
    }

    private func imageFromLocalPath(_ path: String?) async -> UIImage? {
        guard let path = path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else {
            return nil
        }
        return await decodedImage(contentsOfFile: path)
    }

    private func decodedImage(contentsOfFile path: String, cacheSalt: String? = nil) async -> UIImage? {
        await DisplayImageDecoder.shared.image(
            contentsOfFile: path,
            identity: sourceID + "|" + (cacheSalt ?? ""),
            size: CGSize(width: width, height: height),
            scale: displayScale,
            rejectsPlaceholder: true
        )
    }
}
#else
struct DecodedCoverImageView<Placeholder: View>: View {
    let sourceID: String
    let coverURL: String?
    let localPath: String?
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat
    var showsSpine: Bool = true
    let placeholder: () -> Placeholder

    var body: some View {
        placeholder()
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}
#endif
