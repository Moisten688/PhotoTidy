import Foundation
import Vision
import Photos
import CoreImage
import ImageIO

/// 检测到的一张人脸特征样本（用于跨照片人物身份聚类）。
struct DetectedFaceSample {
    let item: PhotoItem
    let featurePrint: VNFeaturePrintObservation?
    let geometrySignature: [Float]?
    let quality: Float
    let areaRatio: Float
    let isFrontal: Bool
}

/// 人物自定义命名本地存储（例如把「人物 1」改名为「妈妈」）。
final class PersonNameStore {
    private let key = "phototidy.person.custom_names.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func allNames() -> [String: String] {
        defaults.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    func name(for groupID: String) -> String? {
        allNames()[groupID]
    }

    func setName(_ name: String, for groupID: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var map = allNames()
        if trimmed.isEmpty {
            map.removeValue(forKey: groupID)
        } else {
            map[groupID] = trimmed
        }
        defaults.set(map, forKey: key)
    }
}

/// 人物分组引擎（本地 Vision 身份聚类 + 系统内置自拍/同步人物相簿支持）：
/// 1. 传递正确 EXIF 图像朝向（修复竖拍照片侧向传给 Vision 导致人脸漏检的 Bug）；
/// 2. 提取每张人脸的 2D 关键点 + 拍摄质量 + 对齐矫正后的局部人脸特征指纹；
/// 3. 基于「同张照片内不同人脸互斥 + 锚点人脸质量优先 + 特征与几何双重相似度」跨照片聚类出「人物 1」「人物 2」…；
/// 4. 注：苹果系统「照片」App 的原生「人物与宠物」数据库属私有数据（PhotoKit 无公开接口），此处纯在本地完成同人聚类。
final class FaceGroupingService: ObservableObject {
    @Published var groups: [PhotoGroup] = []
    var progress: Double = 0
    var statusDetail: String = ""

    private let maxConcurrency = 4
    private let nameStore = PersonNameStore()

    private static let visionQueue = DispatchQueue(
        label: "com.shiguang.phototidy.facevision",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    @MainActor
    func buildGroups(from items: [PhotoItem], library: PhotoLibraryService) async {
        let photos = items.filter { $0.isPhoto }
        guard !photos.isEmpty else {
            groups = []
            progress = 1.0
            statusDetail = "无照片可分析"
            return
        }

        progress = 0
        let total = photos.count
        statusDetail = "正在识别人脸特征 0/\(total)…"

        let serviceRef = self
        let perPhotoFaces = await Self.detectAllFaces(
            photos: photos,
            library: library,
            maxConcurrency: maxConcurrency
        ) { done in
            let step = max(1, total / 80)
            guard done == total || done % step == 0 else { return }
            Task { @MainActor in
                serviceRef.progress = Double(done) / Double(max(total, 1)) * 0.85
                serviceRef.statusDetail = "正在识别人脸特征 \(done)/\(total)…"
            }
        }

        statusDetail = "正在按人物身份聚类…"
        let customNames = nameStore.allNames()

        let clustered = await Task.detached(priority: .userInitiated) {
            Self.buildPersonGroups(
                from: perPhotoFaces,
                allItems: items,
                customNames: customNames
            )
        }.value

        groups = clustered
        progress = 1.0
        statusDetail = "人物整理完成"
    }

    /// 增量人物分组：仅对新增照片检测人脸并与已有人物簇锚点比对，未匹配的新人物若成对也会自动新建分组。
    @MainActor
    @discardableResult
    func appendItems(
        _ newItems: [PhotoItem],
        allItems: [PhotoItem],
        library: PhotoLibraryService
    ) async -> Int {
        guard !newItems.isEmpty, !groups.isEmpty else { return 0 }
        let newPhotos = newItems.filter(\.isPhoto)
        guard !newPhotos.isEmpty else { return 0 }

        let perPhotoFaces = await Self.detectAllFaces(
            photos: newPhotos,
            library: library,
            maxConcurrency: maxConcurrency,
            onProgress: { _ in }
        )

        // 从现有人物分组封面重建轻量化锚点，支持 App 重启后直接增量识别
        let existingPersonGroups = groups.filter { $0.id.hasPrefix("person-") }
        var anchorClusters: [(groupID: String, cluster: PersonCluster)] = []
        for g in existingPersonGroups.prefix(24) {
            if let cluster = await Self.extractAnchorCluster(for: g, library: library) {
                anchorClusters.append((g.id, cluster))
            }
        }

        let selfieIDs = Self.fetchSystemSelfPortraitIDs()
        let customNames = nameStore.allNames()
        let nextIdx = Self.nextPersonIndex(from: groups)

        var matchedByGroupID: [String: [PhotoItem]] = [:]
        var unmatchedFaces: [DetectedFaceSample] = []
        var matchedPhotoIDs = Set<String>()
        var noFaceAdditions: [PhotoItem] = []

        for r in perPhotoFaces {
            if r.faces.isEmpty {
                noFaceAdditions.append(r.item)
                continue
            }

            var photoMatchedAnyPerson = false
            for face in r.faces {
                guard face.featurePrint != nil else { continue }
                var bestGroupID: String?
                var bestDist: Float = .greatestFiniteMagnitude

                for entry in anchorClusters {
                    if entry.cluster.assetIDs.contains(face.item.id) { continue }
                    guard let d = Self.matchDistance(face, against: entry.cluster) else { continue }
                    if d < bestDist {
                        bestDist = d
                        bestGroupID = entry.groupID
                    }
                }

                if let groupID = bestGroupID, bestDist < 0.44 {
                    matchedByGroupID[groupID, default: []].append(r.item)
                    photoMatchedAnyPerson = true
                    if let idx = anchorClusters.firstIndex(where: { $0.groupID == groupID }) {
                        anchorClusters[idx].cluster.samples.append(face)
                        anchorClusters[idx].cluster.assetIDs.insert(face.item.id)
                    }
                } else {
                    unmatchedFaces.append(face)
                }
            }
            if photoMatchedAnyPerson {
                matchedPhotoIDs.insert(r.item.id)
            }
        }

        // 未命中现有人物的新人脸内部聚类：若出现 >=2 张同新人物则创建「人物 N」
        let sortedUnmatched = unmatchedFaces.sorted { lhs, rhs in
            let lScore = (lhs.isFrontal ? 1.0 : 0.0) + lhs.quality + min(lhs.areaRatio * 4, 1.0)
            let rScore = (rhs.isFrontal ? 1.0 : 0.0) + rhs.quality + min(rhs.areaRatio * 4, 1.0)
            return lScore > rScore
        }
        var newClusters: [PersonCluster] = []
        for face in sortedUnmatched where face.featurePrint != nil {
            var bestIdx: Int?
            var bestScore: Float = .greatestFiniteMagnitude
            for idx in newClusters.indices {
                if newClusters[idx].assetIDs.contains(face.item.id) { continue }
                guard let dist = Self.matchDistance(face, against: newClusters[idx]) else { continue }
                if dist < bestScore {
                    bestScore = dist
                    bestIdx = idx
                }
            }
            if let idx = bestIdx, bestScore < 0.44 {
                newClusters[idx].samples.append(face)
                newClusters[idx].assetIDs.insert(face.item.id)
            } else {
                newClusters.append(PersonCluster(anchor: face, samples: [face], assetIDs: [face.item.id]))
            }
        }

        let multiNewClusters = newClusters
            .filter { $0.assetIDs.count >= 2 }
            .sorted { $0.assetIDs.count > $1.assetIDs.count }

        var newPersonGroups: [PhotoGroup] = []
        for (offset, cluster) in multiNewClusters.enumerated() {
            var seen = Set<String>()
            var ordered: [PhotoItem] = [cluster.anchor.item]
            seen.insert(cluster.anchor.item.id)
            for s in cluster.samples where seen.insert(s.item.id).inserted {
                ordered.append(s.item)
            }
            for item in ordered { matchedPhotoIDs.insert(item.id) }

            let groupID = "person-\(nextIdx + offset)"
            let title = customNames[groupID] ?? "人物 \(nextIdx + offset)"
            newPersonGroups.append(PhotoGroup(
                id: groupID,
                kind: .people,
                title: title,
                subtitle: "\(ordered.count) 张照片",
                items: ordered
            ))
        }

        let otherFaceAdditions = perPhotoFaces
            .filter { !$0.faces.isEmpty && !matchedPhotoIDs.contains($0.item.id) }
            .map(\.item)
        let systemSelfieAdditions = newPhotos.filter { selfieIDs.contains($0.id) }

        groups = Self.mergeGroups(
            existing: groups,
            matchedByGroupID: matchedByGroupID,
            newPersonGroups: newPersonGroups,
            otherFaceAdditions: otherFaceAdditions,
            systemSelfieAdditions: systemSelfieAdditions,
            noFaceAdditions: noFaceAdditions,
            customNames: customNames
        )
        return newPhotos.count
    }

    /// 重命名某个人物分组（本地持久化）。
    @MainActor
    func renamePersonGroup(id: String, to newName: String) {
        nameStore.setName(newName, for: id)
        let customNames = nameStore.allNames()
        groups = groups.map { g in
            guard g.id == id else { return g }
            let resolvedTitle = customNames[id] ?? g.title
            return PhotoGroup(id: g.id, kind: g.kind, title: resolvedTitle, subtitle: g.subtitle, items: g.items)
        }
    }

    // MARK: - 后台人脸检测与对齐特征提取

    struct PhotoFaceResult {
        let item: PhotoItem
        let faces: [DetectedFaceSample]
    }

    private static func detectAllFaces(
        photos: [PhotoItem],
        library: PhotoLibraryService,
        maxConcurrency: Int,
        onProgress: @escaping @Sendable (Int) -> Void
    ) async -> [PhotoFaceResult] {
        let counter = FaceAtomicCounter()
        var allResults: [PhotoFaceResult] = []
        allResults.reserveCapacity(photos.count)

        for batchStart in stride(from: 0, to: photos.count, by: maxConcurrency) {
            let batchEnd = min(batchStart + maxConcurrency, photos.count)
            let batch = Array(photos[batchStart..<batchEnd])

            let batchResults = await withTaskGroup(of: PhotoFaceResult.self) { group in
                for item in batch {
                    group.addTask {
                        let faces = await Self.extractFaceSamples(item: item, library: library)
                        let done = counter.increment()
                        onProgress(done)
                        return PhotoFaceResult(item: item, faces: faces)
                    }
                }
                var collected: [PhotoFaceResult] = []
                for await r in group { collected.append(r) }
                return collected
            }

            allResults.append(contentsOf: batchResults)
        }

        return allResults
    }

    nonisolated private static func extractFaceSamples(
        item: PhotoItem,
        library: PhotoLibraryService
    ) async -> [DetectedFaceSample] {
        guard let (cg, orientation) = await library.cgImageWithOrientation(
            for: item.asset,
            targetSize: CGSize(width: 768, height: 768)
        ) else {
            return []
        }

        return await withCheckedContinuation { cont in
            visionQueue.async {
                let landmarksReq = VNDetectFaceLandmarksRequest()
                let handler = VNImageRequestHandler(cgImage: cg, orientation: orientation, options: [:])
                do {
                    try handler.perform([landmarksReq])
                } catch {
                    cont.resume(returning: [])
                    return
                }

                guard let faceObservations = landmarksReq.results, !faceObservations.isEmpty else {
                    cont.resume(returning: [])
                    return
                }

                // 获取每张人脸的拍摄质量评分（用于选出最清晰的正面锚点）
                let qualityReq = VNDetectFaceCaptureQualityRequest()
                qualityReq.inputFaceObservations = faceObservations
                try? handler.perform([qualityReq])
                let qualityList = qualityReq.results ?? faceObservations

                let uprightCI = CIImage(cgImage: cg).oriented(orientation)
                var samples: [DetectedFaceSample] = []
                samples.reserveCapacity(qualityList.count)

                for obs in qualityList {
                    let box = obs.boundingBox
                    let areaRatio = Float(box.width * box.height)
                    // 过滤极小模糊的背景噪点人脸
                    guard box.width >= 0.045, box.height >= 0.045 else { continue }

                    let yawAbs = abs(obs.yaw?.floatValue ?? 0)
                    let isFrontal = yawAbs < 0.65
                    let quality = obs.faceCaptureQuality ?? (isFrontal ? 0.55 : 0.3)

                    let featurePrint = Self.alignedFaceFeaturePrint(
                        uprightCI: uprightCI,
                        observation: obs
                    )
                    let geom = Self.extractGeometrySignature(from: obs.landmarks)

                    samples.append(DetectedFaceSample(
                        item: item,
                        featurePrint: featurePrint,
                        geometrySignature: geom,
                        quality: quality,
                        areaRatio: areaRatio,
                        isFrontal: isFrontal
                    ))
                }

                cont.resume(returning: samples)
            }
        }
    }

    /// 按人脸 roll 角扶正并紧密裁切人脸区域（排除背景/衣物干扰），生成 160x160 特征指纹。
    nonisolated private static func alignedFaceFeaturePrint(
        uprightCI: CIImage,
        observation: VNFaceObservation
    ) -> VNFeaturePrintObservation? {
        let extent = uprightCI.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        let box = observation.boundingBox
        let rawRect = CGRect(
            x: extent.origin.x + box.origin.x * extent.width,
            y: extent.origin.y + box.origin.y * extent.height,
            width: box.width * extent.width,
            height: box.height * extent.height
        )
        // 轻微内缩 5% 聚焦五官，减少周围头发/衣物颜色干扰
        let cropRect = rawRect.insetBy(dx: rawRect.width * 0.05, dy: rawRect.height * 0.05)
            .intersection(extent)
        guard cropRect.width >= 16, cropRect.height >= 16 else { return nil }

        var faceCI = uprightCI.cropped(to: cropRect)
        if let roll = observation.roll?.doubleValue, abs(roll) > 0.06 {
            let cx = cropRect.midX
            let cy = cropRect.midY
            let t = CGAffineTransform(translationX: cx, y: cy)
                .rotated(by: -roll)
                .translatedBy(x: -cx, y: -cy)
            faceCI = uprightCI
                .transformed(by: t)
                .cropped(to: cropRect)
        }

        // 缩放到标准 160x160 人脸尺寸
        let targetSide: CGFloat = 160
        let sx = targetSide / max(faceCI.extent.width, 1)
        let sy = targetSide / max(faceCI.extent.height, 1)
        let normalizedCI = faceCI
            .transformed(by: CGAffineTransform(translationX: -faceCI.extent.minX, y: -faceCI.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))

        let renderRect = CGRect(x: 0, y: 0, width: targetSide, height: targetSide)
        guard let faceCG = ciContext.createCGImage(normalizedCI, from: renderRect) else {
            return nil
        }

        let req = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(cgImage: faceCG, options: [:])
        do {
            try handler.perform([req])
            return req.results?.first
        } catch {
            return nil
        }
    }

    /// 从 2D 面部关键点提取尺度/平移/旋转不变的面部比例签名。
    nonisolated static func extractGeometrySignature(from landmarks: VNFaceLandmarks2D?) -> [Float]? {
        guard let landmarks,
              let leftEyePts = landmarks.leftEye?.normalizedPoints, !leftEyePts.isEmpty,
              let rightEyePts = landmarks.rightEye?.normalizedPoints, !rightEyePts.isEmpty,
              let nosePts = landmarks.nose?.normalizedPoints, !nosePts.isEmpty,
              let mouthPts = landmarks.outerLips?.normalizedPoints, !mouthPts.isEmpty else {
            return nil
        }

        let leftEye = centroid(leftEyePts)
        let rightEye = centroid(rightEyePts)
        let nose = centroid(nosePts)
        let mouth = centroid(mouthPts)

        let eyeVec = CGPoint(x: rightEye.x - leftEye.x, y: rightEye.y - leftEye.y)
        let interOcular = hypot(eyeVec.x, eyeVec.y)
        guard interOcular > 0.05 else { return nil }

        let eyeMid = CGPoint(x: (leftEye.x + rightEye.x) / 2, y: (leftEye.y + rightEye.y) / 2)
        let noseDist = hypot(nose.x - eyeMid.x, nose.y - eyeMid.y) / interOcular
        let mouthDist = hypot(mouth.x - eyeMid.x, mouth.y - eyeMid.y) / interOcular
        let noseToMouth = hypot(mouth.x - nose.x, mouth.y - nose.y) / interOcular

        let mouthWidth: CGFloat = {
            let xs = mouthPts.map(\.x)
            return (xs.max() ?? 0) - (xs.min() ?? 0)
        }() / interOcular

        let noseWidth: CGFloat = {
            let xs = nosePts.map(\.x)
            return (xs.max() ?? 0) - (xs.min() ?? 0)
        }() / interOcular

        var features: [Float] = [
            Float(noseDist),
            Float(mouthDist),
            Float(noseToMouth),
            Float(mouthWidth),
            Float(noseWidth)
        ]

        if let contour = landmarks.faceContour?.normalizedPoints, contour.count >= 5 {
            let xs = contour.map(\.x)
            let ys = contour.map(\.y)
            let faceW = max((xs.max() ?? 0) - (xs.min() ?? 0), 0.05)
            let faceH = max((ys.max() ?? 0) - (ys.min() ?? 0), 0.05)
            features.append(Float(interOcular / faceW))
            features.append(Float(faceW / faceH))
        } else {
            features.append(0.45)
            features.append(0.85)
        }

        return features
    }

    nonisolated private static func centroid(_ pts: [CGPoint]) -> CGPoint {
        let sum = pts.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(pts.count), y: sum.y / CGFloat(pts.count))
    }

    nonisolated static func geometryDistance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 1.0 }
        var sum: Float = 0
        for i in a.indices {
            let diff = a[i] - b[i]
            sum += diff * diff
        }
        return sqrt(sum / Float(a.count))
    }

    // MARK: - 跨照片人物身份聚类

    private struct PersonCluster {
        let anchor: DetectedFaceSample
        var samples: [DetectedFaceSample]
        var assetIDs: Set<String>
    }

    nonisolated static func buildPersonGroups(
        from perPhotoResults: [PhotoFaceResult],
        allItems: [PhotoItem],
        customNames: [String: String]
    ) -> [PhotoGroup] {
        var allFaces: [DetectedFaceSample] = []
        var singleOrUnmatchedFaceItems: [PhotoItem] = []
        var noFaceItems: [PhotoItem] = []

        for r in perPhotoResults {
            if r.faces.isEmpty {
                noFaceItems.append(r.item)
            } else {
                allFaces.append(contentsOf: r.faces)
            }
        }

        // 高质量正面清晰人脸优先作为聚类锚点
        let sortedFaces = allFaces.sorted { lhs, rhs in
            let lScore = (lhs.isFrontal ? 1.0 : 0.0) + lhs.quality + min(lhs.areaRatio * 4, 1.0)
            let rScore = (rhs.isFrontal ? 1.0 : 0.0) + rhs.quality + min(rhs.areaRatio * 4, 1.0)
            return lScore > rScore
        }

        var clusters: [PersonCluster] = []

        for face in sortedFaces {
            guard face.featurePrint != nil else { continue }

            var bestIdx: Int?
            var bestScore: Float = .greatestFiniteMagnitude

            for idx in clusters.indices {
                // 互斥约束：同一张照片里的不同人脸不归入同一个人
                if clusters[idx].assetIDs.contains(face.item.id) {
                    continue
                }
                guard let dist = matchDistance(face, against: clusters[idx]) else {
                    continue
                }
                if dist < bestScore {
                    bestScore = dist
                    bestIdx = idx
                }
            }

            if let idx = bestIdx, bestScore < 0.44 {
                clusters[idx].samples.append(face)
                clusters[idx].assetIDs.insert(face.item.id)
            } else {
                clusters.append(PersonCluster(
                    anchor: face,
                    samples: [face],
                    assetIDs: [face.item.id]
                ))
            }
        }

        // 按出现照片数降序生成「人物 1 / 人物 2 …」
        let multiClusters = clusters
            .filter { $0.assetIDs.count >= 2 }
            .sorted { $0.assetIDs.count > $1.assetIDs.count }

        var matchedAssetIDs = Set<String>()
        var result: [PhotoGroup] = []

        for (idx, cluster) in multiClusters.enumerated() {
            // 按原图时间排序并去重，封面选最清晰的正面照
            var orderedItems: [PhotoItem] = []
            var seen = Set<String>()
            // 把锚点样本排第一作为默认封面
            orderedItems.append(cluster.anchor.item)
            seen.insert(cluster.anchor.item.id)
            for s in cluster.samples where seen.insert(s.item.id).inserted {
                orderedItems.append(s.item)
            }
            for item in orderedItems {
                matchedAssetIDs.insert(item.id)
            }

            let groupID = "person-\(idx + 1)"
            let defaultTitle = "人物 \(idx + 1)"
            let title = customNames[groupID] ?? defaultTitle
            result.append(PhotoGroup(
                id: groupID,
                kind: .people,
                title: title,
                subtitle: "\(orderedItems.count) 张照片",
                items: orderedItems
            ))
        }

        // 含人脸但仅出现 1 次或未并入人物簇的照片
        for r in perPhotoResults where !r.faces.isEmpty && !matchedAssetIDs.contains(r.item.id) {
            singleOrUnmatchedFaceItems.append(r.item)
        }

        if !singleOrUnmatchedFaceItems.isEmpty {
            result.append(PhotoGroup(
                id: "face-other-people",
                kind: .people,
                title: "其他人物照片",
                subtitle: "单次出现或侧脸 · \(singleOrUnmatchedFaceItems.count) 张",
                items: singleOrUnmatchedFaceItems
            ))
        }

        // 同时保留系统「自拍」相簿引用（对应官方照片 App 的前置镜头自拍智能相簿）
        let selfPortraits = fetchSystemSelfPortraits(matching: allItems)
        if !selfPortraits.isEmpty {
            result.append(PhotoGroup(
                id: "face-system-selfies",
                kind: .people,
                title: "自拍（系统相册）",
                subtitle: "\(selfPortraits.count) 张照片",
                items: selfPortraits
            ))
        }

        if !noFaceItems.isEmpty {
            result.append(PhotoGroup(
                id: "face-none",
                kind: .people,
                title: "无人物 / 风景物品",
                subtitle: "\(noFaceItems.count) 张",
                items: noFaceItems
            ))
        }

        return result
    }

    nonisolated static func nextPersonIndex(from existing: [PhotoGroup]) -> Int {
        let maxID = existing.compactMap { group -> Int? in
            guard group.id.hasPrefix("person-") else { return nil }
            return Int(group.id.dropFirst("person-".count))
        }.max() ?? 0
        return maxID + 1
    }

    nonisolated static func mergeGroups(
        existing: [PhotoGroup],
        matchedByGroupID: [String: [PhotoItem]],
        newPersonGroups: [PhotoGroup],
        otherFaceAdditions: [PhotoItem],
        systemSelfieAdditions: [PhotoItem],
        noFaceAdditions: [PhotoItem],
        customNames: [String: String]
    ) -> [PhotoGroup] {
        var personGroups: [PhotoGroup] = []
        var otherGroup: PhotoGroup?
        var selfieGroup: PhotoGroup?
        var noneGroup: PhotoGroup?

        for g in existing {
            if g.id.hasPrefix("person-") {
                let additions = matchedByGroupID[g.id] ?? []
                let merged = deduplicatedPrepended(additions, onto: g.items)
                let title = customNames[g.id] ?? g.title
                personGroups.append(PhotoGroup(
                    id: g.id,
                    kind: .people,
                    title: title,
                    subtitle: "\(merged.count) 张照片",
                    items: merged
                ))
            } else if g.id == "face-other-people" {
                otherGroup = g
            } else if g.id == "face-system-selfies" {
                selfieGroup = g
            } else if g.id == "face-none" {
                noneGroup = g
            } else {
                personGroups.append(g)
            }
        }

        personGroups.append(contentsOf: newPersonGroups)
        personGroups.sort { lhs, rhs in
            if lhs.items.count != rhs.items.count {
                return lhs.items.count > rhs.items.count
            }
            return lhs.id < rhs.id
        }

        var result = personGroups

        let mergedOther = deduplicatedPrepended(otherFaceAdditions, onto: otherGroup?.items ?? [])
        if !mergedOther.isEmpty {
            result.append(PhotoGroup(
                id: "face-other-people",
                kind: .people,
                title: "其他人物照片",
                subtitle: "单次出现或侧脸 · \(mergedOther.count) 张",
                items: mergedOther
            ))
        }

        let mergedSelfie = deduplicatedPrepended(systemSelfieAdditions, onto: selfieGroup?.items ?? [])
        if !mergedSelfie.isEmpty {
            result.append(PhotoGroup(
                id: "face-system-selfies",
                kind: .people,
                title: "自拍（系统相册）",
                subtitle: "\(mergedSelfie.count) 张照片",
                items: mergedSelfie
            ))
        }

        let mergedNone = deduplicatedPrepended(noFaceAdditions, onto: noneGroup?.items ?? [])
        if !mergedNone.isEmpty {
            result.append(PhotoGroup(
                id: "face-none",
                kind: .people,
                title: "无人物 / 风景物品",
                subtitle: "\(mergedNone.count) 张",
                items: mergedNone
            ))
        }

        return result
    }

    nonisolated private static func deduplicatedPrepended(_ additions: [PhotoItem], onto existing: [PhotoItem]) -> [PhotoItem] {
        guard !additions.isEmpty else { return existing }
        var seen = Set<String>()
        var result: [PhotoItem] = []
        result.reserveCapacity(additions.count + existing.count)
        for item in additions where seen.insert(item.id).inserted {
            result.append(item)
        }
        for item in existing where seen.insert(item.id).inserted {
            result.append(item)
        }
        return result
    }

    private static func extractAnchorCluster(
        for group: PhotoGroup,
        library: PhotoLibraryService
    ) async -> PersonCluster? {
        guard let first = group.items.first else { return nil }
        let firstFaces = await extractFaceSamples(item: first, library: library).filter { $0.featurePrint != nil }
        guard !firstFaces.isEmpty else { return nil }

        // 若封面为单人照，直接作为该人物锚点；若为多人合照，则尝试与第 2 张匹配确认共同人物
        var chosen = firstFaces.max {
            let l = ($0.isFrontal ? 1.0 : 0.0) + $0.quality + min($0.areaRatio * 4, 1.0)
            let r = ($1.isFrontal ? 1.0 : 0.0) + $1.quality + min($1.areaRatio * 4, 1.0)
            return l < r
        } ?? firstFaces[0]

        var samples = [chosen]
        if firstFaces.count > 1, let second = group.items.dropFirst().first {
            let secondFaces = await extractFaceSamples(item: second, library: library).filter { $0.featurePrint != nil }
            var bestPair: (DetectedFaceSample, DetectedFaceSample, Float)?
            for fa in firstFaces {
                let candidateCluster = PersonCluster(anchor: fa, samples: [fa], assetIDs: [first.id])
                for fb in secondFaces {
                    if let d = matchDistance(fb, against: candidateCluster) {
                        if bestPair == nil || d < bestPair!.2 {
                            bestPair = (fa, fb, d)
                        }
                    }
                }
            }
            if let pair = bestPair {
                chosen = pair.0
                samples = [pair.0, pair.1]
            }
        }

        return PersonCluster(anchor: chosen, samples: samples, assetIDs: [])
    }

    nonisolated private static func fetchSystemSelfPortraitIDs() -> Set<String> {
        let collections = PHAssetCollection.fetchAssetCollections(
            with: .smartAlbum,
            subtype: .smartAlbumSelfPortraits,
            options: nil
        )
        guard let selfieAlbum = collections.firstObject else { return [] }
        let assets = PHAsset.fetchAssets(in: selfieAlbum, options: nil)
        guard assets.count > 0 else { return [] }

        var ids = Set<String>()
        ids.reserveCapacity(assets.count)
        assets.enumerateObjects { asset, _, _ in
            ids.insert(asset.localIdentifier)
        }
        return ids
    }

    nonisolated private static func matchDistance(
        _ face: DetectedFaceSample,
        against cluster: PersonCluster
    ) -> Float? {
        guard let fpA = face.featurePrint, let fpB = cluster.anchor.featurePrint else {
            return nil
        }

        var dAnchor: Float = 0
        do {
            try fpA.computeDistance(&dAnchor, to: fpB)
        } catch {
            return nil
        }

        // 防止单张异常图把两个不同人串联在一起：同时参考簇内最近样本与几何关键点距离
        var bestMemberDist = dAnchor
        for sample in cluster.samples.prefix(6) {
            guard let fpM = sample.featurePrint else { continue }
            var dm: Float = 0
            if (try? fpA.computeDistance(&dm, to: fpM)) != nil {
                bestMemberDist = min(bestMemberDist, dm)
            }
        }
        if dAnchor > 0.52 { return nil }

        var combined = dAnchor * 0.65 + bestMemberDist * 0.35

        if face.isFrontal && cluster.anchor.isFrontal,
           let gA = face.geometrySignature,
           let gB = cluster.anchor.geometrySignature {
            let gDist = geometryDistance(gA, gB)
            // 如果面部五官比例差距过大，直接拒绝合并
            if gDist > 0.24 {
                return nil
            }
            combined = combined * 0.78 + gDist * 0.8 * 0.22
        }

        return combined
    }

    /// 读取系统原生「照片」App 内置的「自拍」智能相簿（PhotoKit 公开支持的智能人物相关相簿）。
    nonisolated private static func fetchSystemSelfPortraits(matching allItems: [PhotoItem]) -> [PhotoItem] {
        let collections = PHAssetCollection.fetchAssetCollections(
            with: .smartAlbum,
            subtype: .smartAlbumSelfPortraits,
            options: nil
        )
        guard let selfieAlbum = collections.firstObject else { return [] }
        let assets = PHAsset.fetchAssets(in: selfieAlbum, options: nil)
        guard assets.count > 0 else { return [] }

        var ids = Set<String>()
        ids.reserveCapacity(assets.count)
        assets.enumerateObjects { asset, _, _ in
            ids.insert(asset.localIdentifier)
        }
        return allItems.filter { ids.contains($0.id) }
    }
}

private final class FaceAtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}
