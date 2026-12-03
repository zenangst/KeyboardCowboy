@testable import SystemFeature
import Testing

@Test func dismissNotificationUsesOnlyAnAdvertisedIndividualCloseAction() {
  let close = "Name:Close\nTarget:0x0\nSelector:(null)"
  #expect(Operation.DismissNotification.isNotification("AXNotificationCenterBanner"))
  #expect(Operation.DismissNotification.isNotification("AXNotificationCenterAlert"))
  #expect(!Operation.DismissNotification.isNotification("AXNotificationCenterAlertStack"))
  #expect(!Operation.DismissNotification.isNotification("AXWindow"))
  #expect(Operation.DismissNotification.isStack("AXNotificationCenterAlertStack"))
  #expect(Operation.DismissNotification.isStack("AXNotificationCenterBannerStack"))
  #expect(!Operation.DismissNotification.isStack("AXNotificationCenterAlert"))
  #expect(Operation.DismissNotification.closeAction(in: ["AXPress", "Name:Show Details", close]) == close)
  #expect(Operation.DismissNotification.closeAction(in: ["AXClose"]) == "AXClose")
  #expect(Operation.DismissNotification.closeAction(in: ["AXPress", "Name:Clear All", "Name:Close Settings"]) == nil)
  #expect(Operation.DismissNotification.dismissOrExpandAction(
    subrole: "AXNotificationCenterAlertStack", names: ["Name:Clear All", "AXPress"],
  ) == "AXPress")
  #expect(Operation.DismissNotification.dismissOrExpandAction(
    subrole: "AXNotificationCenterBannerStack", names: ["Name:Clear All"],
  ) == nil)
  #expect(Operation.DismissNotification.dismissOrExpandAction(
    subrole: "AXNotificationCenterAlert", names: ["AXPress", close],
  ) == close)
}
