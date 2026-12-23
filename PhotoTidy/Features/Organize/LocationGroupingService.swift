import Foundation
import CoreLocation
import Photos

/// 结构化地理位置解析结果（可持久化缓存，支持不同粒度动态切换）。
struct ResolvedPlace: Codable, Equatable, Sendable {
    var country: String?
    var countryCode: String?
    var adminArea: String?
    var city: String?
    var locality: String?
    var areaName: String?

    /// 根据粒度返回显示名称。
    func title(for granularity: LocationGroupingService.Granularity) -> String? {
        switch granularity {
        case .country:
            return Self.firstNonEmpty(normalizedCountry, adminArea, city, locality, areaName)
        case .city:
            return Self.firstNonEmpty(city, adminArea, normalizedCountry, locality, areaName)
        case .locality:
            return Self.firstNonEmpty(locality, city, adminArea, normalizedCountry, areaName)
        }
    }

    /// 国家名称（优先使用系统 Locale 地区名，避免官方长全称如“大韩民国”）。
    var normalizedCountry: String? {
        if let code = countryCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           !code.isEmpty {
            if code == "CN", Self.isChineseLocale {
                return "中国"
            }
            if let localized = Locale.current.localizedString(forRegionCode: code),
               !localized.isEmpty {
                return Self.normalizeText(localized)
            }
        }
        guard let raw = Self.normalizeText(country) else { return nil }
        if raw == "中华人民共和国" || raw == "中国大陆" { return "中国" }
        if raw == "中华民国" { return "台湾" }
        if raw == "大韩民国" { return "韩国" }
        return raw
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for v in values {
            if let cleaned = normalizeText(v) {
                return cleaned
            }
        }
        return nil
    }

    static func normalizeText(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }
        if isSimplifiedChineseLocale {
            text = text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
        }
        return text
    }

    private static var isChineseLocale: Bool {
        Locale.preferredLanguages.first?.hasPrefix("zh") == true
            || Locale.current.language.languageCode?.identifier == "zh"
    }

    private static var isSimplifiedChineseLocale: Bool {
        guard let first = Locale.preferredLanguages.first else {
            return Locale.current.language.languageCode?.identifier == "zh"
        }
        return first.hasPrefix("zh-Hans") || first == "zh-CN" || first == "zh-SG"
    }
}

/// 按拍摄地点分组：
/// - 0.01°（约 1.1 km）坐标去重 + 持久化磁盘缓存（切换粒度秒出）
/// - 多源反查链路：BigDataCloud（全球含海外高速直连）→ Apple CLGeocoder（限流退避）→ OSM Nominatim
/// - 实时汇报 progress / statusDetail，绝不阻塞主线程
final class LocationGroupingService: ObservableObject {
    @Published var groups: [PhotoGroup] = []
    var isWorking = false
    var progress: Double = 0
    var statusDetail: String = ""

    enum Granularity: String, CaseIterable, Identifiable {
        case city = "城市"
        case locality = "区/县"
        case country = "国家"
        var id: String { rawValue }
    }

    private let cacheStore = LocationCacheStore()
    private var lastItems: [PhotoItem] = []

    @MainActor
    func buildGroups(from items: [PhotoItem], granularity: Granularity = .city) async {
        isWorking = true
        progress = 0
        statusDetail = "正在读取位置坐标…"
        defer { isWorking = false }

        lastItems = items

        var locatedBuckets: [String: [PhotoItem]] = [:]
        var unlocated: [PhotoItem] = []

        for item in items {
            if let loc = item.location, Self.isValidCoordinate(loc.coordinate) {
                let key = Self.coordKey(loc.coordinate)
                locatedBuckets[key, default: []].append(item)
            } else {
                unlocated.append(item)
            }
        }

        // 优先处理照片数量最多的地点，让高频城市第一时间命中
        let sortedBuckets = locatedBuckets.sorted { $0.value.count > $1.value.count }
        let total = sortedBuckets.count

        if total == 0 {
            groups = Self.assembleGroups(
                buckets: [],
                resolved: [:],
                unlocated: unlocated,
                granularity: granularity
            )
            progress = 1.0
            statusDetail = "完成"
            return
        }

        var resolvedMap: [String: ResolvedPlace] = [:]
        var pending: [(key: String, coord: CLLocationCoordinate2D)] = []

        for (key, list) in sortedBuckets {
            if let cached = await cacheStore.place(for: key) {
                resolvedMap[key] = cached
            } else if let coord = list.first?.location?.coordinate {
                pending.append((key, coord))
            }
        }

        let cachedCount = total - pending.count
        var doneCount = cachedCount
        progress = Double(doneCount) / Double(total)
        statusDetail = pending.isEmpty
            ? "已命中缓存，正在整理分组…"
            : "正在识别地点 \(doneCount)/\(total)…"

        if !pending.isEmpty {
            let resolver = MultiSourceGeocoder()
            let batchSize = 4

            for start in stride(from: 0, to: pending.count, by: batchSize) {
                let end = min(start + batchSize, pending.count)
                let batch = Array(pending[start..<end])

                let batchResults = await withTaskGroup(of: (String, ResolvedPlace?).self) { group in
                    for entry in batch {
                        group.addTask {
                            let place = await resolver.resolve(coordinate: entry.coord)
                            return (entry.key, place)
                        }
                    }
                    var collected: [(String, ResolvedPlace?)] = []
                    for await result in group {
                        collected.append(result)
                    }
                    return collected
                }

                var newlyCached: [String: ResolvedPlace] = [:]
                for (key, place) in batchResults {
                    if let place {
                        resolvedMap[key] = place
                        newlyCached[key] = place
                    }
                    doneCount += 1
                }

                if !newlyCached.isEmpty {
                    await cacheStore.saveBatch(newlyCached)
                }

                progress = Double(doneCount) / Double(total)
                statusDetail = "正在识别地点 \(doneCount)/\(total)…"
            }
        }

        groups = Self.assembleGroups(
            buckets: sortedBuckets,
            resolved: resolvedMap,
            unlocated: unlocated,
            granularity: granularity
        )
        progress = 1.0
        statusDetail = "地点整理完成"
    }

    /// 增量分组：仅对新增照片/视频解析地理坐标并合并到已有地点分组，无需全库重扫。
    @MainActor
    @discardableResult
    func appendItems(_ newItems: [PhotoItem], granularity: Granularity = .city) async -> Int {
        guard !newItems.isEmpty, !groups.isEmpty else { return 0 }

        var existingIDs = Set(lastItems.map(\.id))
        var updatedLast = lastItems
        for item in newItems where existingIDs.insert(item.id).inserted {
            updatedLast.insert(item, at: 0)
        }
        lastItems = updatedLast

        var locatedBuckets: [String: [PhotoItem]] = [:]
        var unlocated: [PhotoItem] = []

        for item in newItems {
            if let loc = item.location, Self.isValidCoordinate(loc.coordinate) {
                let key = Self.coordKey(loc.coordinate)
                locatedBuckets[key, default: []].append(item)
            } else {
                unlocated.append(item)
            }
        }

        let sortedBuckets = locatedBuckets.sorted { $0.value.count > $1.value.count }
        var resolvedMap: [String: ResolvedPlace] = [:]
        var pending: [(key: String, coord: CLLocationCoordinate2D)] = []

        for (key, list) in sortedBuckets {
            if let cached = await cacheStore.place(for: key) {
                resolvedMap[key] = cached
            } else if let coord = list.first?.location?.coordinate {
                pending.append((key, coord))
            }
        }

        if !pending.isEmpty {
            let resolver = MultiSourceGeocoder()
            let batchSize = 4
            for start in stride(from: 0, to: pending.count, by: batchSize) {
                let end = min(start + batchSize, pending.count)
                let batch = Array(pending[start..<end])
                let batchResults = await withTaskGroup(of: (String, ResolvedPlace?).self) { group in
                    for entry in batch {
                        group.addTask {
                            let place = await resolver.resolve(coordinate: entry.coord)
                            return (entry.key, place)
                        }
                    }
                    var collected: [(String, ResolvedPlace?)] = []
                    for await result in group {
                        collected.append(result)
                    }
                    return collected
                }
                var newlyCached: [String: ResolvedPlace] = [:]
                for (key, place) in batchResults {
                    if let place {
                        resolvedMap[key] = place
                        newlyCached[key] = place
                    }
                }
                if !newlyCached.isEmpty {
                    await cacheStore.saveBatch(newlyCached)
                }
            }
        }

        let additions = Self.assembleGroups(
            buckets: sortedBuckets,
            resolved: resolvedMap,
            unlocated: unlocated,
            granularity: granularity
        )
        groups = Self.mergeGroups(existing: groups, additions: additions)
        return newItems.count
    }

    /// 切换地点粒度时，直接复用最近一次扫描结果或传入列表与缓存快速重分组。
    @MainActor
    func regroupIfAvailable(granularity: Granularity, fallbackItems: [PhotoItem] = []) async {
        let source = lastItems.isEmpty ? fallbackItems : lastItems
        guard !source.isEmpty else { return }
        await buildGroups(from: source, granularity: granularity)
    }

    /// 清空持久化地点缓存。
    func clearCache() async {
        await cacheStore.clear()
    }

    /// 为一个地点分组生成相簿（用户手动触发）。
    @MainActor
    func createAlbum(for group: PhotoGroup, library: PhotoLibraryService) async throws {
        let title = "📍 \(group.title)"
        if let album = try await library.findOrCreateAlbum(title: title) {
            try await library.addAssets(group.items.map(\.id), to: album)
        }
    }

    // MARK: - 坐标 & 分组组装

    static func isValidCoordinate(_ c: CLLocationCoordinate2D) -> Bool {
        CLLocationCoordinate2DIsValid(c) && !(abs(c.latitude) < 0.0001 && abs(c.longitude) < 0.0001)
    }

    /// 约 1.1 km 网格（0.01°），大幅减少同一街区/景点的重复查询。
    static func coordKey(_ c: CLLocationCoordinate2D) -> String {
        let lat = (c.latitude * 100).rounded() / 100
        let lon = (c.longitude * 100).rounded() / 100
        let safeLat = lat == 0 ? 0 : lat
        let safeLon = lon == 0 ? 0 : lon
        return String(format: "%.2f,%.2f", safeLat, safeLon)
    }

    static func assembleGroups(
        buckets: [(key: String, value: [PhotoItem])],
        resolved: [String: ResolvedPlace],
        unlocated: [PhotoItem],
        granularity: Granularity
    ) -> [PhotoGroup] {
        var nameBuckets: [String: [PhotoItem]] = [:]
        var countryHints: [String: String] = [:]
        var unknownItems: [PhotoItem] = []

        for (key, list) in buckets {
            if let place = resolved[key], let title = place.title(for: granularity) {
                nameBuckets[title, default: []].append(contentsOf: list)
                if countryHints[title] == nil,
                   let country = place.normalizedCountry,
                   country != title {
                    countryHints[title] = country
                }
            } else {
                unknownItems.append(contentsOf: list)
            }
        }

        var result: [PhotoGroup] = nameBuckets
            .sorted { $0.value.count > $1.value.count }
            .map { name, list in
                let subtitle: String
                if let country = countryHints[name] {
                    subtitle = "\(country) · \(list.count) 张照片"
                } else {
                    subtitle = "\(list.count) 张照片"
                }
                return PhotoGroup(
                    id: "loc-\(name)",
                    kind: .location,
                    title: name,
                    subtitle: subtitle,
                    items: list
                )
            }

        if !unknownItems.isEmpty {
            result.append(PhotoGroup(
                id: "loc-unknown",
                kind: .location,
                title: "未知地点",
                subtitle: "地址解析失败 · \(unknownItems.count) 张",
                items: unknownItems
            ))
        }

        if !unlocated.isEmpty {
            result.append(PhotoGroup(
                id: "loc-no-gps",
                kind: .location,
                title: "无位置信息",
                subtitle: "照片未含 GPS 坐标 · \(unlocated.count) 张",
                items: unlocated
            ))
        }

        return result
    }

    /// 将新增地点分组无损合并入已有分组，去重条目、新图靠前并保持特殊分组置底。
    static func mergeGroups(existing: [PhotoGroup], additions: [PhotoGroup]) -> [PhotoGroup] {
        guard !additions.isEmpty else { return existing }

        var byID: [String: PhotoGroup] = [:]
        for g in existing {
            byID[g.id] = g
        }

        for add in additions {
            if let current = byID[add.id] {
                var seen = Set<String>()
                var merged: [PhotoItem] = []
                merged.reserveCapacity(add.items.count + current.items.count)
                for item in add.items where seen.insert(item.id).inserted {
                    merged.append(item)
                }
                for item in current.items where seen.insert(item.id).inserted {
                    merged.append(item)
                }
                let updatedSubtitle = mergedSubtitle(
                    groupID: current.id,
                    existingSubtitle: current.subtitle,
                    additionSubtitle: add.subtitle,
                    count: merged.count
                )
                byID[add.id] = PhotoGroup(
                    id: current.id,
                    kind: current.kind,
                    title: current.title,
                    subtitle: updatedSubtitle,
                    items: merged
                )
            } else {
                byID[add.id] = add
            }
        }

        let specialOrder = ["loc-unknown", "loc-no-gps"]
        var named = byID.values.filter { !specialOrder.contains($0.id) }
            .sorted { $0.items.count > $1.items.count }

        for specialID in specialOrder {
            if let special = byID[specialID], !special.items.isEmpty {
                named.append(special)
            }
        }
        return named
    }

    private static func mergedSubtitle(
        groupID: String,
        existingSubtitle: String,
        additionSubtitle: String,
        count: Int
    ) -> String {
        if groupID == "loc-unknown" {
            return "地址解析失败 · \(count) 张"
        }
        if groupID == "loc-no-gps" {
            return "照片未含 GPS 坐标 · \(count) 张"
        }
        if let countryPrefix = countryPrefix(from: existingSubtitle) ?? countryPrefix(from: additionSubtitle) {
            return "\(countryPrefix) · \(count) 张照片"
        }
        return "\(count) 张照片"
    }

    private static func countryPrefix(from subtitle: String) -> String? {
        let parts = subtitle.components(separatedBy: " · ")
        guard parts.count >= 2, !parts[0].isEmpty else { return nil }
        return parts[0]
    }
}

// MARK: - 持久化地点缓存

private actor LocationCacheStore {
    private var memory: [String: ResolvedPlace] = [:]
    private var loaded = false
    private let fileURL: URL

    init() {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        fileURL = dir.appendingPathComponent("phototidy_location_cache_v2.json")
    }

    func place(for key: String) -> ResolvedPlace? {
        loadIfNeeded()
        return memory[key]
    }

    func saveBatch(_ entries: [String: ResolvedPlace]) {
        loadIfNeeded()
        for (k, v) in entries {
            memory[k] = v
        }
        persist()
    }

    func clear() {
        memory.removeAll()
        loaded = true
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: ResolvedPlace].self, from: data) else {
            return
        }
        memory = decoded
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(memory) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - 多源反向地理编码器（BigDataCloud -> CLGeocoder -> Nominatim）

private final class MultiSourceGeocoder: @unchecked Sendable {
    private let session: URLSession
    private let appleGeocoder = AppleGeocoderActor()
    private let nominatimGeocoder = NominatimActor()

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: config)
    }

    func resolve(coordinate: CLLocationCoordinate2D) async -> ResolvedPlace? {
        // 1. 首选 BigDataCloud：全球（含日本/欧美/东南亚/国内）稳定返回本地化地名，且不受高德海外屏蔽影响
        if let place = await resolveViaBigDataCloud(coordinate: coordinate) {
            return place
        }
        // 2. 备选 Apple CLGeocoder（带速率退避，避免雪崩报错）
        if let place = await appleGeocoder.resolve(coordinate: coordinate) {
            return place
        }
        // 3. 兜底 OpenStreetMap Nominatim
        if let place = await nominatimGeocoder.resolve(coordinate: coordinate, session: session) {
            return place
        }
        return nil
    }

    private func resolveViaBigDataCloud(coordinate: CLLocationCoordinate2D) async -> ResolvedPlace? {
        let lang = Self.bigDataCloudLanguage
        var comps = URLComponents(string: "https://api.bigdatacloud.net/data/reverse-geocode-client")
        comps?.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.4f", coordinate.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.4f", coordinate.longitude)),
            URLQueryItem(name: "localityLanguage", value: lang)
        ]
        guard let url = comps?.url else { return nil }

        for attempt in 0..<2 {
            do {
                let (data, response) = try await session.data(from: url)
                guard let http = response as? HTTPURLResponse else { continue }
                if http.statusCode == 429 || (500...599).contains(http.statusCode) {
                    if attempt == 0 {
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        continue
                    }
                    return nil
                }
                guard http.statusCode == 200 else { return nil }
                let decoded = try JSONDecoder().decode(BigDataCloudResponse.self, from: data)
                let place = decoded.toResolvedPlace()
                if place.title(for: .city) != nil || place.title(for: .country) != nil {
                    return place
                }
                return nil
            } catch {
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
            }
        }
        return nil
    }

    private static var bigDataCloudLanguage: String {
        let preferred = Locale.preferredLanguages.first?.lowercased() ?? "zh-hans"
        if preferred.hasPrefix("zh-hans") || preferred == "zh-cn" || preferred == "zh-sg" {
            return "zh-hans"
        }
        if preferred.hasPrefix("zh") {
            return "zh"
        }
        return Locale.current.language.languageCode?.identifier ?? "en"
    }
}

struct BigDataCloudResponse: Decodable {
    let countryName: String?
    let countryCode: String?
    let principalSubdivision: String?
    let city: String?
    let locality: String?
    let localityInfo: LocalityInfo?

    struct LocalityInfo: Decodable {
        let informative: [InfoItem]?
    }

    struct InfoItem: Decodable {
        let name: String?
    }

    func toResolvedPlace() -> ResolvedPlace {
        let area = localityInfo?.informative?.first?.name
        return ResolvedPlace(
            country: ResolvedPlace.normalizeText(countryName),
            countryCode: ResolvedPlace.normalizeText(countryCode),
            adminArea: ResolvedPlace.normalizeText(principalSubdivision),
            city: ResolvedPlace.normalizeText(city),
            locality: ResolvedPlace.normalizeText(locality),
            areaName: ResolvedPlace.normalizeText(area)
        )
    }
}

private actor AppleGeocoderActor {
    private var lastRequestAt: Date = .distantPast
    private var cooldownUntil: Date = .distantPast
    private var consecutiveRateLimits = 0

    func resolve(coordinate: CLLocationCoordinate2D) async -> ResolvedPlace? {
        if Date() < cooldownUntil {
            return nil
        }

        let elapsed = Date().timeIntervalSince(lastRequestAt)
        if elapsed < 0.35 {
            let waitNs = UInt64((0.35 - elapsed) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: waitNs)
        }
        lastRequestAt = Date()

        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let geocoder = CLGeocoder()

        let result: Result<ResolvedPlace?, Error> = await withCheckedContinuation { cont in
            geocoder.reverseGeocodeLocation(location, preferredLocale: Locale.current) { placemarks, error in
                if let error {
                    cont.resume(returning: .failure(error))
                    return
                }
                guard let p = placemarks?.first else {
                    cont.resume(returning: .success(nil))
                    return
                }
                let place = ResolvedPlace(
                    country: ResolvedPlace.normalizeText(p.country),
                    countryCode: ResolvedPlace.normalizeText(p.isoCountryCode),
                    adminArea: ResolvedPlace.normalizeText(p.administrativeArea),
                    city: ResolvedPlace.normalizeText(p.locality ?? p.subAdministrativeArea),
                    locality: ResolvedPlace.normalizeText(p.subLocality),
                    areaName: ResolvedPlace.normalizeText(
                        p.areasOfInterest?.first ?? p.ocean ?? p.inlandWater ?? p.name
                    )
                )
                cont.resume(returning: .success(place))
            }
        }

        switch result {
        case .success(let place):
            consecutiveRateLimits = 0
            guard let place else { return nil }
            return (place.title(for: .city) != nil || place.title(for: .country) != nil) ? place : nil

        case .failure(let error):
            let nsErr = error as NSError
            if nsErr.domain == kCLErrorDomain && nsErr.code == CLError.network.rawValue {
                consecutiveRateLimits += 1
                if consecutiveRateLimits >= 2 {
                    cooldownUntil = Date().addingTimeInterval(30)
                }
            }
            return nil
        }
    }
}

private actor NominatimActor {
    private var lastRequestAt: Date = .distantPast

    func resolve(coordinate: CLLocationCoordinate2D, session: URLSession) async -> ResolvedPlace? {
        let elapsed = Date().timeIntervalSince(lastRequestAt)
        if elapsed < 1.1 {
            let waitNs = UInt64((1.1 - elapsed) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: waitNs)
        }
        lastRequestAt = Date()

        var comps = URLComponents(string: "https://nominatim.openstreetmap.org/reverse")
        comps?.queryItems = [
            URLQueryItem(name: "format", value: "jsonv2"),
            URLQueryItem(name: "lat", value: String(format: "%.4f", coordinate.latitude)),
            URLQueryItem(name: "lon", value: String(format: "%.4f", coordinate.longitude)),
            URLQueryItem(name: "accept-language", value: "zh-Hans,zh,en")
        ]
        guard let url = comps?.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue("PhotoTidy/1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            let decoded = try JSONDecoder().decode(NominatimResponse.self, from: data)
            let place = decoded.toResolvedPlace()
            return (place.title(for: .city) != nil || place.title(for: .country) != nil) ? place : nil
        } catch {
            return nil
        }
    }
}

struct NominatimResponse: Decodable {
    let name: String?
    let address: Address?

    struct Address: Decodable {
        let country: String?
        let country_code: String?
        let state: String?
        let province: String?
        let region: String?
        let city: String?
        let town: String?
        let village: String?
        let municipality: String?
        let county: String?
        let state_district: String?
        let city_district: String?
        let suburb: String?
        let neighbourhood: String?
    }

    func toResolvedPlace() -> ResolvedPlace {
        let cityVal = address?.city
            ?? address?.town
            ?? address?.municipality
            ?? address?.village
            ?? address?.county
            ?? address?.state_district
        let adminVal = address?.state ?? address?.province ?? address?.region
        let localityVal = address?.city_district ?? address?.suburb ?? address?.neighbourhood

        return ResolvedPlace(
            country: ResolvedPlace.normalizeText(address?.country),
            countryCode: ResolvedPlace.normalizeText(address?.country_code?.uppercased()),
            adminArea: ResolvedPlace.normalizeText(adminVal),
            city: ResolvedPlace.normalizeText(cityVal),
            locality: ResolvedPlace.normalizeText(localityVal),
            areaName: ResolvedPlace.normalizeText(name)
        )
    }
}
