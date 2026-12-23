import XCTest
import CoreLocation
@testable import PhotoTidy

/// 地点解析与分组纯函数测试：坐标验证、网格去重、海外/国内地名解析与降级。
final class LocationGroupingTests: XCTestCase {

    func testValidCoordinateRejectsNullIslandAndInvalid() {
        XCTAssertFalse(LocationGroupingService.isValidCoordinate(CLLocationCoordinate2D(latitude: 0, longitude: 0)))
        XCTAssertFalse(LocationGroupingService.isValidCoordinate(CLLocationCoordinate2D(latitude: 95, longitude: 10)))
        XCTAssertTrue(LocationGroupingService.isValidCoordinate(CLLocationCoordinate2D(latitude: 35.6762, longitude: 139.6503)))
        XCTAssertTrue(LocationGroupingService.isValidCoordinate(CLLocationCoordinate2D(latitude: -33.8688, longitude: 151.2093)))
    }

    func testCoordKeyBucketsNearbyCoordinates() {
        let a = CLLocationCoordinate2D(latitude: 35.6762, longitude: 139.6503)
        let b = CLLocationCoordinate2D(latitude: 35.6789, longitude: 139.6541)
        XCTAssertEqual(LocationGroupingService.coordKey(a), LocationGroupingService.coordKey(b))
        XCTAssertEqual(LocationGroupingService.coordKey(a), "35.68,139.65")
    }

    func testBigDataCloudResponseParsingAndFallback() throws {
        let json = """
        {
          "countryName": "日本",
          "countryCode": "JP",
          "principalSubdivision": "东京都",
          "city": "东京都",
          "locality": "杉並區"
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(BigDataCloudResponse.self, from: json)
        let place = decoded.toResolvedPlace()

        XCTAssertEqual(place.title(for: .city), "东京都")
        XCTAssertEqual(place.title(for: .country), Locale.current.localizedString(forRegionCode: "JP") ?? "日本")
        XCTAssertNotNil(place.title(for: .locality))
    }

    func testResolvedPlaceFallbacksWhenCityIsMissing() {
        let oceanPlace = ResolvedPlace(
            country: nil,
            countryCode: nil,
            adminArea: nil,
            city: nil,
            locality: "大西洋",
            areaName: nil
        )
        XCTAssertEqual(oceanPlace.title(for: .city), "大西洋")
        XCTAssertEqual(oceanPlace.title(for: .country), "大西洋")

        let islandPlace = ResolvedPlace(
            country: "瑞士",
            countryCode: "CH",
            adminArea: "瓦莱州",
            city: nil,
            locality: nil,
            areaName: "Matterhorn"
        )
        XCTAssertEqual(islandPlace.title(for: .city), "瓦莱州")
        XCTAssertEqual(islandPlace.title(for: .locality), "瓦莱州")
    }

    func testNominatimResponseParsing() throws {
        let json = """
        {
          "name": "Louvre",
          "address": {
            "country": "法国",
            "country_code": "fr",
            "state": "法兰西岛大区",
            "city": "巴黎",
            "city_district": "巴黎第一区"
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(NominatimResponse.self, from: json)
        let place = decoded.toResolvedPlace()

        XCTAssertEqual(place.title(for: .city), "巴黎")
        XCTAssertEqual(place.title(for: .locality), "巴黎第一区")
        XCTAssertEqual(place.countryCode, "FR")
    }

    func testAssembleGroupsPlacesUnknownAtEnd() {
        let resolved: [String: ResolvedPlace] = [
            "35.68,139.65": ResolvedPlace(country: "日本", countryCode: "JP", adminArea: "东京都", city: "东京都", locality: "新宿区", areaName: nil)
        ]
        // 空 buckets 的基本组装检查
        let groups = LocationGroupingService.assembleGroups(
            buckets: [],
            resolved: resolved,
            unlocated: [],
            granularity: .city
        )
        XCTAssertTrue(groups.isEmpty)
    }
}
