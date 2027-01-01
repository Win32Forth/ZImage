import XCTest
@testable import ZImager

final class SliderStepTests: XCTestCase {
    func testStepAddsOrSubtractsATenthAndStaysInRange() {
        XCTAssertEqual(SliderStep.stepped(0, by: SliderStep.amount, in: -1...1), 0.1, accuracy: 1e-9)
        XCTAssertEqual(SliderStep.stepped(0.2, by: -SliderStep.amount, in: -1...1), 0.1, accuracy: 1e-9)
        XCTAssertEqual(SliderStep.stepped(0.95, by: SliderStep.amount, in: -1...1), 1, accuracy: 1e-9)
        XCTAssertEqual(SliderStep.stepped(0.04, by: -SliderStep.amount, in: 0...1), 0, accuracy: 1e-9)
        XCTAssertEqual(SliderStep.stepped(2000, by: -SliderStep.amount, in: 2000...50000), 2000, accuracy: 1e-9)
        XCTAssertEqual(SliderStep.stepped(12.4, by: SliderStep.amount, in: 8...200), 12.5, accuracy: 1e-9)
    }
}
