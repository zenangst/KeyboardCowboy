#if DEBUG
@testable import ServiceApp
import Testing

@MainActor
struct ApplicationFailureAlertTests {
  @Test
  func `application alerts coalesce before and during presentation, then allow another attempt`() async throws {
    let alert = ApplicationFailureAlert()
    var presentations = 0
    let first = try #require(alert.schedule {
      presentations += 1
      #expect(alert.schedule {} == nil)
    })
    #expect(presentations == 0)
    #expect(alert.schedule {} == nil)
    await first.value
    await alert.schedule { presentations += 1 }?.value
    #expect(presentations == 2)
  }
}
#endif
