import Foundation
import Vision
import Photos
import ImageIO

/// 相似照片/视频 / 连拍聚合。
/// - 特征提取调度在独立后台队列，逐张推进进度；
/// - O(n²) 聚类比对同样在后台执行，不卡主线程。
final class SimilarityService: ObservableObject {
    @Published var similarGroups: [PhotoGroup] = []
    @Published var similarVideoGroups: [PhotoGroup] = []
    @Published var burstGroups: [PhotoGroup] = []
    var progress: Double = 0
    var statusDetail: String = ""

    private let maxConcurrency = 4
    private static let visionQueue = DispatchQueue(
        label: "com.shiguang.phototidy.simvision",
        qos: .userInitiated,
        attributes: .concurrent
    )

    // MARK: - 连拍

    @MainActor
    func buildBurstGroups(from items: [PhotoItem]) {
        var buckets: [String: [PhotoItem]] = [:]
        for item in items {
            if let bid = item.burstIdentifier, !bid.isEmpty {
                buckets[bid, default: []].append(item)
            }
        }
        burstGroups = buckets.compactMap { bid, list in
            guard list.count >= 2 else { return nil }
            let date = list.first?.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? ""
            return PhotoGroup(id: "burst-\(bid)", kind: .burst,
                              title: "连拍 · \(date)", subtitle: "\(list.count) 张", items: list)
        }.sorted { $0.items.count > $1.items.count }
    }

    // MARK: - 相似照片

    @MainActor
    func buildSimilarGroups(from items: [PhotoItem],
                            library: PhotoLibraryService,
                            threshold: Float = 0.35) async {
        let photos = items.filter { $0.isPhoto }
        guard !photos.isEmpty else {
            similarGroups = []
            progress = 1.0
            statusDetail = "无照片可分析"
            return
        }

        progress = 0
        let total = photos.count
        let reportStep = max(1, total / 80)
        statusDetail = "正在提取图像特征 0/\(total)…"

        let serviceRef = self
        let fingerprints = await Self.extractAll(photos: photos, library: library,
                                                  maxConcurrency: maxConcurrency) { done in
            guard done == total || done % reportStep == 0 else { return }
            Task { @MainActor in
                serviceRef.progress = Double(done) / Double(max(total, 1)) * 0.85
                serviceRef.statusDetail = "正在提取图像特征 \(done)/\(total)…"
            }
        }

        statusDetail = "正在比对相似照片…"
        let clustered = await Task.detached(priority: .userInitiated) {
            Self.cluster(fingerprints: fingerprints, threshold: threshold)
        }.value

        similarGroups = clustered
        progress = 1.0
        statusDetail = "相似照片整理完成"
    }

    // MARK: - 相似视频（视觉首帧 + 拍摄间隔 + 时长/分辨率融合聚类）

    /// 异步相似视频分组：结合封面帧视觉特征与时间间隔/时长/分辨率进行聚类。
    @MainActor
    func buildSimilarVideoGroups(
        from items: [PhotoItem],
        library: PhotoLibraryService,
        threshold: Float = 0.35,
        timeWindowSeconds: Double = 15
    ) async {
        let videos = items.filter { $0.mediaType == .video && $0.duration > 0 }
        guard videos.count >= 2 else {
            similarVideoGroups = []
            return
        }

        progress = 0
        statusDetail = "正在提取视频封面特征 0/\(videos.count)…"
        let totalVideos = videos.count
        let reportStep = max(1, totalVideos / 80)
        let serviceRef = self
        let extracted = await Self.extractAll(
            photos: videos,
            library: library,
            maxConcurrency: maxConcurrency
        ) { done in
            guard done == totalVideos || done % reportStep == 0 else { return }
            Task { @MainActor in
                serviceRef.progress = Double(done) / Double(max(totalVideos, 1)) * 0.85
                serviceRef.statusDetail = "正在分析相似视频 \(done)/\(totalVideos)…"
            }
        }
        var fpByID: [String: VNFeaturePrintObservation] = [:]
        fpByID.reserveCapacity(extracted.count)
        for (item, fp) in extracted {
            fpByID[item.id] = fp
        }

        statusDetail = "正在比对相似视频…"
        similarVideoGroups = await Task.detached(priority: .userInitiated) {
            Self.clusterSimilarVideos(
                from: videos,
                featurePrints: fpByID,
                threshold: threshold,
                timeWindowSeconds: timeWindowSeconds
            )
        }.value
        progress = 1.0
        statusDetail = "相似视频整理完成"
    }

    /// 同步轻量相似视频分组（用于离线快速聚类或无真实媒体资源时的测试）。
    @MainActor
    func buildSimilarVideoGroups(from items: [PhotoItem], timeWindowSeconds: Double = 15) {
        similarVideoGroups = Self.clusterSimilarVideos(
            from: items,
            featurePrints: [:],
            threshold: 0.35,
            timeWindowSeconds: timeWindowSeconds
        )
    }

    /// 聚类相似视频核心算法（无状态，便于测试）：
    /// 1. 若具备视频封面帧特征，满足视觉相似且（时长接近或时间相近）即归入同一组（可发现跨天重复保存的相同视频）；
    /// 2. 连拍式重录（上一条视频结束后 `timeWindowSeconds` 秒内再次开拍），满足时长接近或（分辨率一致且画面不过度相异）即归组。
    nonisolated static func clusterSimilarVideos(
        from items: [PhotoItem],
        featurePrints: [String: VNFeaturePrintObservation] = [:],
        threshold: Float = 0.35,
        timeWindowSeconds: Double = 15
    ) -> [PhotoGroup] {
        let videos = items.filter { $0.mediaType == .video && $0.duration > 0 }
            .sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
        guard videos.count >= 2 else { return [] }

        // 先构造相邻/视觉相似边并合并连通分量，确保跨时段重复保存与连续重拍都能归并
        var parent = Array(0..<videos.count)
        func find(_ x: Int) -> Int {
            var curr = x
            while parent[curr] != curr {
                parent[curr] = parent[parent[curr]]
                curr = parent[curr]
            }
            return curr
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[rb] = ra }
        }

        for i in videos.indices {
            let vi = videos[i]
            let startI = vi.creationDate ?? .distantPast
            let endI = startI.addingTimeInterval(max(0, vi.duration))

            for j in (i + 1)..<videos.count {
                let vj = videos[j]
                let startJ = vj.creationDate ?? .distantPast

                let startDiff = abs(startJ.timeIntervalSince(startI))
                let gapAfterEnd = startJ.timeIntervalSince(endI)
                let temporallyClose = startDiff <= timeWindowSeconds
                    || (gapAfterEnd >= -2.0 && gapAfterEnd <= timeWindowSeconds)

                let durationDiff = abs(vj.duration - vi.duration)
                let minDuration = min(vi.duration, vj.duration)
                let resolutionMatch = vi.pixelWidth > 0 && vi.pixelWidth == vj.pixelWidth && vi.pixelHeight == vj.pixelHeight

                if let fpI = featurePrints[vi.id], let fpJ = featurePrints[vj.id],
                   let dist = Self.distance(fpI, fpJ) {
                    let durationSimilar = durationDiff <= max(2.0, minDuration * 0.25)
                    let duplicateMatch = dist < threshold && (durationSimilar || resolutionMatch)
                    let retakeMatch = temporallyClose && (dist < max(threshold * 1.25, 0.45) || durationDiff <= 2.0)
                    if duplicateMatch || retakeMatch {
                        union(i, j)
                    }
                } else if temporallyClose && (durationDiff <= 2.0 || resolutionMatch) {
                    union(i, j)
                }
            }
        }

        var buckets: [Int: [PhotoItem]] = [:]
        for i in videos.indices {
            buckets[find(i), default: []].append(videos[i])
        }

        let clusters = buckets.values
            .filter { $0.count >= 2 }
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return ($0.first?.creationDate ?? .distantPast) > ($1.first?.creationDate ?? .distantPast)
            }

        return clusters.enumerated().map { offset, cluster in
            let ordered = cluster.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
            let dateStr = ordered.first?.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? ""
            let title = dateStr.isEmpty ? "相似视频 · 组 \(offset + 1)" : "相似视频 · \(dateStr)"
            return PhotoGroup(
                id: "sim-video-\(offset)",
                kind: .similar,
                title: title,
                subtitle: "\(ordered.count) 段视频",
                items: ordered
            )
        }
    }

    /// 增量相似分析：将新增照片与现有相似组代表图及近期未分组照片比对，无需全库重提特征。
    @MainActor
    @discardableResult
    func appendSimilarItems(
        _ newItems: [PhotoItem],
        allItems: [PhotoItem],
        library: PhotoLibraryService,
        threshold: Float = 0.35
    ) async -> Int {
        guard !newItems.isEmpty, !similarGroups.isEmpty else { return 0 }
        let newPhotos = newItems.filter(\.isPhoto)
        guard !newPhotos.isEmpty else { return 0 }

        let existingGroupsSnapshot = similarGroups
        let anchorItems: [(groupID: String, item: PhotoItem)] = existingGroupsSnapshot
            .prefix(40)
            .compactMap { g in g.items.first.map { (g.id, $0) } }

        let newIDs = Set(newPhotos.map(\.id))
        let groupedIDs = Set(existingGroupsSnapshot.flatMap { $0.items.map(\.id) })
        let recentUngrouped = Array(
            allItems.filter { $0.isPhoto && !newIDs.contains($0.id) && !groupedIDs.contains($0.id) }
                .prefix(24)
        )

        var toExtract: [PhotoItem] = []
        var seenExtract = Set<String>()
        for item in newPhotos + anchorItems.map(\.item) + recentUngrouped {
            if seenExtract.insert(item.id).inserted {
                toExtract.append(item)
            }
        }

        let extracted = await Self.extractAll(
            photos: toExtract,
            library: library,
            maxConcurrency: maxConcurrency,
            onProgress: { _ in }
        )
        var fpByID: [String: VNFeaturePrintObservation] = [:]
        for (item, fp) in extracted {
            fpByID[item.id] = fp
        }

        var appendedToExisting: [String: [PhotoItem]] = [:]
        var unmatchedNew: [(PhotoItem, VNFeaturePrintObservation)] = []

        for photo in newPhotos {
            guard let fpNew = fpByID[photo.id] else { continue }
            var bestGroupID: String?
            var bestDist: Float = .greatestFiniteMagnitude

            for anchor in anchorItems {
                guard let fpAnchor = fpByID[anchor.item.id],
                      let d = Self.distance(fpNew, fpAnchor),
                      d < threshold,
                      d < bestDist else { continue }
                bestDist = d
                bestGroupID = anchor.groupID
            }

            if let groupID = bestGroupID {
                appendedToExisting[groupID, default: []].append(photo)
            } else {
                unmatchedNew.append((photo, fpNew))
            }
        }

        // 未命中已有相似组的照片，相互之间以及与近期未分组照片对比
        var newlyFormedGroups: [PhotoGroup] = []
        if !unmatchedNew.isEmpty {
            let recentFPs = recentUngrouped.compactMap { item in
                fpByID[item.id].map { (item, $0) }
            }
            let pool = unmatchedNew + recentFPs
            let nextSeed = Self.nextSimilarIndex(from: existingGroupsSnapshot)
            let rawClusters = Self.cluster(fingerprints: pool, threshold: threshold)
            var offset = 0
            for g in rawClusters {
                guard g.items.contains(where: { newIDs.contains($0.id) }) else { continue }
                let idx = nextSeed + offset
                offset += 1
                newlyFormedGroups.append(PhotoGroup(
                    id: "sim-inc-\(idx)-\(UUID().uuidString.prefix(6))",
                    kind: .similar,
                    title: "相似照片 · 组 \(idx)",
                    subtitle: "\(g.items.count) 张",
                    items: g.items
                ))
            }
        }

        similarGroups = Self.mergeSimilarGroups(
            existing: existingGroupsSnapshot,
            appendedToExisting: appendedToExisting,
            newlyFormedGroups: newlyFormedGroups
        )
        return newPhotos.count
    }

    // MARK: - 后台提取与聚类

    private static func extractAll(
        photos: [PhotoItem],
        library: PhotoLibraryService,
        maxConcurrency: Int,
        onProgress: @escaping @Sendable (Int) -> Void
    ) async -> [(PhotoItem, VNFeaturePrintObservation)] {
        let counter = SimilarityCounter()
        var allResults: [(PhotoItem, VNFeaturePrintObservation)] = []
        allResults.reserveCapacity(photos.count)

        for batchStart in stride(from: 0, to: photos.count, by: maxConcurrency) {
            let batchEnd = min(batchStart + maxConcurrency, photos.count)
            let batch = Array(photos[batchStart..<batchEnd])

            let batchResults = await withTaskGroup(
                of: (PhotoItem, VNFeaturePrintObservation)?.self
            ) { group in
                for item in batch {
                    group.addTask {
                        guard let (cg, orientation) = await library.cgImageWithOrientation(
                            for: item.asset,
                            targetSize: CGSize(width: 299, height: 299)
                        ),
                              let fp = await Self.featurePrint(from: cg, orientation: orientation) else {
                            let done = counter.increment()
                            onProgress(done)
                            return nil
                        }
                        let done = counter.increment()
                        onProgress(done)
                        return (item, fp)
                    }
                }
                var collected: [(PhotoItem, VNFeaturePrintObservation)] = []
                for await r in group {
                    if let r { collected.append(r) }
                }
                return collected
            }

            allResults.append(contentsOf: batchResults)
        }

        return allResults
    }

    nonisolated private static func cluster(
        fingerprints: [(PhotoItem, VNFeaturePrintObservation)],
        threshold: Float
    ) -> [PhotoGroup] {
        var used = Set<Int>()
        var result: [PhotoGroup] = []

        for i in fingerprints.indices {
            if used.contains(i) { continue }
            var cluster: [PhotoItem] = [fingerprints[i].0]
            for j in fingerprints.indices where j > i && !used.contains(j) {
                if let d = Self.distance(fingerprints[i].1, fingerprints[j].1), d < threshold {
                    cluster.append(fingerprints[j].0)
                    used.insert(j)
                }
            }
            used.insert(i)
            if cluster.count >= 2 {
                result.append(PhotoGroup(id: "sim-\(i)", kind: .similar,
                                         title: "相似照片 · 组 \(result.count + 1)",
                                         subtitle: "\(cluster.count) 张", items: cluster))
            }
        }

        return result.sorted { $0.items.count > $1.items.count }
    }

    nonisolated static func nextSimilarIndex(from existing: [PhotoGroup]) -> Int {
        existing.count + 1
    }

    nonisolated static func mergeSimilarGroups(
        existing: [PhotoGroup],
        appendedToExisting: [String: [PhotoItem]],
        newlyFormedGroups: [PhotoGroup]
    ) -> [PhotoGroup] {
        var result: [PhotoGroup] = []
        result.reserveCapacity(existing.count + newlyFormedGroups.count)

        for g in existing {
            if let additions = appendedToExisting[g.id], !additions.isEmpty {
                var seen = Set<String>()
                var merged: [PhotoItem] = []
                for item in additions where seen.insert(item.id).inserted {
                    merged.append(item)
                }
                for item in g.items where seen.insert(item.id).inserted {
                    merged.append(item)
                }
                result.append(PhotoGroup(
                    id: g.id,
                    kind: .similar,
                    title: g.title,
                    subtitle: "\(merged.count) 张",
                    items: merged
                ))
            } else {
                result.append(g)
            }
        }

        result.append(contentsOf: newlyFormedGroups)
        return result.sorted { $0.items.count > $1.items.count }
    }

    /// 根据列表顺序与用户勾选顺序确定保留主组：
    /// - 相邻或同屏卡片（索引间距 <= 2）优先保留最上方组在原地，避免上方卡片移除引起位移；
    /// - 跨屏勾选时以用户最后浏览并点选的卡片为主组，保留在当前视野附近。
    nonisolated static func preferredMergeOrder(
        groups: [PhotoGroup],
        selectionOrder: [String],
        selectedIDs: Set<String>
    ) -> [String] {
        var indexByID: [String: Int] = [:]
        indexByID.reserveCapacity(groups.count)
        for (idx, g) in groups.enumerated() {
            indexByID[g.id] = idx
        }

        let listOrdered = groups.filter { selectedIDs.contains($0.id) }.map(\.id)
        guard listOrdered.count >= 2,
              let minIdx = listOrdered.compactMap({ indexByID[$0] }).min(),
              let maxIdx = listOrdered.compactMap({ indexByID[$0] }).max() else {
            return listOrdered
        }

        if maxIdx - minIdx <= 2 {
            return listOrdered
        }

        if let lastPicked = selectionOrder.last(where: { selectedIDs.contains($0) && indexByID[$0] != nil }) {
            return [lastPicked] + listOrdered.filter { $0 != lastPicked }
        }
        return listOrdered
    }

    /// 将多组相似照片按 `orderedIDs` 合并为一组（以首个有效组为主组保留 ID 与标题），去重条目并更新数量副标题。
    nonisolated static func combineGroups(
        _ groups: [PhotoGroup],
        orderedIDs: [String]
    ) -> (groups: [PhotoGroup], mergedGroup: PhotoGroup?, dissolvedIDs: [String]) {
        let groupMap = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        var seenIDs = Set<String>()
        var validIDs: [String] = []
        for id in orderedIDs where groupMap[id] != nil && seenIDs.insert(id).inserted {
            validIDs.append(id)
        }
        guard validIDs.count >= 2, let primary = groupMap[validIDs[0]] else {
            return (groups, nil, [])
        }

        let dissolvedIDs = Array(validIDs.dropFirst())
        let dissolvedSet = Set(dissolvedIDs)

        var seenItemIDs = Set<String>()
        var combinedItems: [PhotoItem] = []
        for id in validIDs {
            guard let g = groupMap[id] else { continue }
            for item in g.items where seenItemIDs.insert(item.id).inserted {
                combinedItems.append(item)
            }
        }

        let merged = PhotoGroup(
            id: primary.id,
            kind: primary.kind,
            title: primary.title,
            subtitle: "\(combinedItems.count) 张",
            items: combinedItems
        )

        var nextGroups: [PhotoGroup] = []
        nextGroups.reserveCapacity(groups.count - dissolvedIDs.count)
        for g in groups {
            if g.id == primary.id {
                nextGroups.append(merged)
            } else if !dissolvedSet.contains(g.id) {
                nextGroups.append(g)
            }
        }
        return (nextGroups, merged, dissolvedIDs)
    }

    // MARK: - 工具

    nonisolated private static func featurePrint(from cg: CGImage, orientation: CGImagePropertyOrientation) async -> VNFeaturePrintObservation? {
        await withCheckedContinuation { cont in
            visionQueue.async {
                let request = VNGenerateImageFeaturePrintRequest()
                let handler = VNImageRequestHandler(cgImage: cg, orientation: orientation, options: [:])
                do {
                    try handler.perform([request])
                    cont.resume(returning: request.results?.first)
                } catch {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    nonisolated static func distance(_ a: VNFeaturePrintObservation, _ b: VNFeaturePrintObservation) -> Float? {
        var d = Float(0)
        do {
            try a.computeDistance(&d, to: b)
            return d
        } catch {
            return nil
        }
    }
}

private final class SimilarityCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}
