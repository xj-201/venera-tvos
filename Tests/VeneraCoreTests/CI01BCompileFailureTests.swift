import XCTest
@testable import VeneraCore

/// CI-01-B 样本 1：编译失败。
/// 这是一个**故意写错的**测试文件，用于验证 collector 把编译错误判成 FAILED。
/// 不得合入任何集成分支。
final class CI01BCompileFailureTests: XCTestCase {
    func testCompileError() {
        // 故意制造类型错误：String 赋给 Int
        let value: Int = "这不是 Int"
        XCTAssertEqual(value, 0)
    }
}
