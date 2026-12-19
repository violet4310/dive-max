import Foundation
import Testing
@testable import DiveMax

@Test func readOnlyQuestions() {
    #expect(ModelIntent.classify("当前是什么？") == .answer)
    #expect(ModelIntent.classify("哪里可以改主题？") == .mark)
    #expect(throws: DiveError.self) { try ModelIntent.guardReadOnly("如何操作", Intent(.click, "#2")) }
    #expect(throws: DiveError.self) { try ModelIntent.guardReadOnly("指出链接位置", Intent(.key, "return")) }
    #expect(throws: DiveError.self) { try ModelIntent.guardReadOnly("what's active?", Intent(.focus, "#1")) }
}
