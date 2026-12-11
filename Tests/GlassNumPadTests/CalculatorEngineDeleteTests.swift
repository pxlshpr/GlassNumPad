import Testing
@testable import GlassNumPad

/// NutriKit #4390 — ⌫ removes the last character of the expression as it reads, through an
/// operator and back into the number before it. It used to stop at "100+0".
/// Run on an iOS simulator (the package is iOS only): `xcodebuild test -scheme GlassNumPad
/// -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max'`.
struct CalculatorEngineDeleteTests {

    private func deleting(_ engine: inout CalculatorEngine, times: Int) -> [String] {
        var seen = [engine.expression]
        for _ in 0..<times {
            engine.delete()
            seen.append(engine.expression)
        }
        return seen
    }

    @Test func backspaceRunsBackThroughTheOperatorToTheFirstNumber() {
        // 100 typed on the numpad, then + (the calculator opens with it), then 100.
        var engine = CalculatorEngine(initialValue: 100)
        engine.inputOperator(.add)
        engine.inputDigit(1); engine.inputDigit(0); engine.inputDigit(0)

        #expect(deleting(&engine, times: 8) == [
            "100+100", "100+10", "100+1", "100+", "100", "10", "1", "0", "0",
        ])
        #expect(engine.currentValue == 0)
    }

    @Test func backspaceThroughTwoOperators() {
        var engine = CalculatorEngine()
        engine.inputDigit(5)
        engine.inputOperator(.multiply)
        engine.inputDigit(2)
        engine.inputOperator(.subtract)
        engine.inputDigit(3)

        #expect(deleting(&engine, times: 5) == ["5×2−3", "5×2−", "5×2", "5×", "5", "0"])
    }

    @Test func typingAfterDeletingAnOperatorCarriesOn() {
        var engine = CalculatorEngine(initialValue: 100)
        engine.inputOperator(.add)
        engine.inputDigit(5)
        engine.delete()            // "100+"
        engine.delete()            // "100"
        engine.inputDigit(1)       // "1001"
        engine.inputOperator(.subtract)
        engine.inputDigit(1)
        #expect(engine.expression == "1001−1")
        #expect(engine.evaluate() == 1000)
    }

    @Test func deletingAMiddleTermLeavesTheOperatorBeforeIt() {
        var engine = CalculatorEngine(initialValue: 100)
        engine.inputOperator(.add)
        engine.inputDigit(5)
        engine.inputOperator(.multiply)
        engine.delete()            // "100+5"
        engine.delete()            // "100+"
        #expect(engine.expression == "100+")
        engine.inputDigit(2)
        #expect(engine.evaluate() == 102)
    }
}
