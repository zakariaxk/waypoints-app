import Testing
@testable import PerformanceModel

@Suite struct ReferenceCarTests {
    @Test(arguments: ReferenceCars.checks())
    func referenceCarInsideStatedError(_ check: ReferenceCheck) {
        #expect(check.passes, "\(check.car.name): trap \(check.trapError), ET \(check.etError), 0-60 \(check.sixtyError)")
    }
}
