import XCTest
@testable import OneDayCore

/// 抽屉底条搜索状态政策闸（§162，抽屉呈现第二
/// 批）：搜索态判定与关抽屉复位两条逐项钉——判
/// 定口径与 0.18.0 沿革一致（修剪后非空），复位
/// 只在开→关一沿触发、重开恒默认态。
final class DrawerSearchPolicyTests: XCTestCase {

    // 判定：空串与纯空白都不是搜索态；实词（含中
    // 文）修剪后非空即搜索态
    func testIsSearching() {
        XCTAssertFalse(DrawerSearchPolicy.isSearching(query: ""))
        XCTAssertFalse(DrawerSearchPolicy.isSearching(query: "   "))
        XCTAssertTrue(DrawerSearchPolicy.isSearching(query: "发布"))
        XCTAssertTrue(DrawerSearchPolicy.isSearching(query: " abc "))
    }

    // 规范化：首尾空白修剪、词内不动
    func testNormalizedQuery() {
        XCTAssertEqual(DrawerSearchPolicy.normalizedQuery("  a b "), "a b")
        XCTAssertEqual(DrawerSearchPolicy.normalizedQuery(""), "")
    }

    func testShortQueryOnlyFiltersLocalRows() throws {
        let owner = UUID()
        XCTAssertTrue(DrawerSearchPolicy.isSearching(query: " 云 "))
        for query in ["", "  ", " 云 ", "🇨🇳"] {
            XCTAssertNil(DrawerFullTextSearch(query: query, owner: owner))
        }
        let search = try XCTUnwrap(DrawerFullTextSearch(query: " 云端 ", owner: owner))
        XCTAssertEqual(search.query, "云端")
        guard case .loading = search.phase else { return XCTFail("等待请求时不应显示空结果") }
    }

    func testFailedSearchIsDistinctFromEmptyResultsAndCanRetry() throws {
        let owner = UUID()
        var search = try XCTUnwrap(DrawerFullTextSearch(query: "聊天", owner: owner))
        let firstID = search.id
        search.finish(.failure(URLError(.notConnectedToInternet)), requestID: firstID)
        guard case .failed = search.phase else { return XCTFail("请求失败应允许重试") }

        search = try XCTUnwrap(DrawerFullTextSearch(query: "聊天", owner: owner))
        search.finish(.failure(URLError(.timedOut)), requestID: firstID)
        guard case .loading = search.phase else { return XCTFail("重试被旧错误覆盖") }
        let retryID = search.id
        search.finish(.success([]), requestID: retryID)
        guard case .results(let hits) = search.phase else { return XCTFail("成功返回空结果") }
        XCTAssertTrue(hits.isEmpty)
    }

    func testSearchDropsOldHitsOnQueryOrAccountChange() throws {
        let owner = UUID()
        var search = try XCTUnwrap(DrawerFullTextSearch(query: "历史", owner: owner))
        let oldID = search.id
        let oldHits = [SessionSearchHit(sessionID: "old")]
        search.finish(.success(oldHits), requestID: oldID)
        XCTAssertTrue(search.matches(query: "  历史 ", owner: owner))
        XCTAssertFalse(search.matches(query: "计划", owner: owner))
        XCTAssertFalse(search.matches(query: "历史", owner: UUID()))

        search = try XCTUnwrap(DrawerFullTextSearch(query: "计划", owner: owner))
        guard case .loading = search.phase else { return XCTFail("改词后仍有旧结果") }
        search = try XCTUnwrap(DrawerFullTextSearch(query: "历史", owner: owner))
        search.finish(.success(oldHits), requestID: oldID)
        guard case .loading = search.phase else { return XCTFail("同词旧请求覆盖新请求") }
        let currentID = search.id
        search.finish(.success([SessionSearchHit(sessionID: "new")]), requestID: currentID)
        guard case .results(let hits) = search.phase else { return XCTFail("新请求结果被丢弃") }
        XCTAssertEqual(hits.map(\.sessionID), ["new"])
    }

    // 复位沿：只开→关触发；关→开、同态保持不触发
    func testShouldResetQueryOnlyOnDismissEdge() {
        XCTAssertTrue(DrawerSearchPolicy.shouldResetQuery(
            wasPresented: true, isPresented: false
        ))
        XCTAssertFalse(DrawerSearchPolicy.shouldResetQuery(
            wasPresented: false, isPresented: true
        ))
        XCTAssertFalse(DrawerSearchPolicy.shouldResetQuery(
            wasPresented: true, isPresented: true
        ))
        XCTAssertFalse(DrawerSearchPolicy.shouldResetQuery(
            wasPresented: false, isPresented: false
        ))
    }

    // 复位闭环：视图侧复位动作＝触发沿成立时把词
    // 置空——任意起始词经此动作后必出搜索态，重
    // 开抽屉呈全量名单由此构造保证
    func testResetAlwaysLeavesSearchState() {
        for start in ["x", " 发布 ", "a b"] {
            var query = start
            XCTAssertTrue(DrawerSearchPolicy.isSearching(query: query))
            if DrawerSearchPolicy.shouldResetQuery(
                wasPresented: true, isPresented: false
            ) {
                query = ""
            }
            XCTAssertFalse(DrawerSearchPolicy.isSearching(query: query))
        }
    }
}
