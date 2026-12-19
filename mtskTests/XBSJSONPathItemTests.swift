import Foundation
import XCTest
@testable import mtsk

final class XBSJSONPathItemTests: XCTestCase {
    private let payload: [String: Any] = [
        "data": [
            "Content": [
                ["Content": ["正文段落一", "正文段落二"]]
            ]
        ]
    ]

    func testLegacyItemIndexSelectsArrayElement() {
        XCTAssertEqual(XBSJSONPath.value("data/Content/item[0]/Content/item[0]", in: payload) as? String,
                       "正文段落一")
        XCTAssertEqual(XBSJSONPath.value("data/Content/item[0]/Content/item[1]", in: payload) as? String,
                       "正文段落二")
    }

    func testItemKeyOnDictionaryStillWorks() {
        let node: [String: Any] = ["item": ["name": "值"]]
        XCTAssertEqual(XBSJSONPath.value("item/name", in: node) as? String, "值")
    }

    func testNormalArrayIndexRemainsOneBased() {
        let node: [String: Any] = ["list": ["a", "b"]]
        XCTAssertEqual(XBSJSONPath.value("list[1]", in: node) as? String, "a")
        XCTAssertEqual(XBSJSONPath.value("list[2]", in: node) as? String, "b")
    }
}
