import XCTest
@testable import VeneraCore

/// CI-01-B 样本 5：超时。
/// 目的：让 core job 超过 ci-agent.yml 的 `timeout-minutes: 20`（第 100 行）。
/// 注意：manifest 的 `timeout_minutes` 字段**没有**接到任何 job 的 timeout-minutes，
/// 只被 export 成 workflow output（ci-agent.yml 第 46 行），所以调小 manifest 不会缩短 job。
/// 要让本样本稳定超时，需要 sleep 略大于 20 分钟。
/// 不得合入任何集成分支。
final class CI01BTimeoutTests: XCTestCase {
    func testHangsPastJobTimeout() {
        // 21 分钟 = 1260 秒，超过 core job 的 20 分钟上限
        Thread.sleep(forTimeInterval: 1260)
        XCTAssertTrue(true)
    }
}
