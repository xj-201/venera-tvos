import XCTest
@testable import VeneraCore

/// CI-01-B 样本 2：单测失败（断言必失败）。
/// 文件本身可编译，测试会运行并失败，用于验证 collector 把断言失败判成 FAILED，
/// 且 failed_tests 里能提取到本用例名。
/// 不得合入任何集成分支。
final class CI01BFailingTests: XCTestCase {
    func testAlwaysFails() {
        XCTAssertEqual(1 + 1, 3, "CI-01-B 样本 2：这条断言必然失败")
    }
}
