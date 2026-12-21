@testable import SystemFeature
import Testing

@Test func `direct open ignores details and response actions`() {
  let actions = ["Name:Options", "Name:Show Details", "AXShowMenu", "Name:Reply"]
  #expect(Operation.Notification
    .directAction(subrole: "AXNotificationCenterAlert", names: actions + ["AXPress"]) == "AXPress")
  #expect(Operation.Notification.directAction(subrole: "AXNotificationCenterBanner", names: actions) == nil)
  #expect(Operation.Notification.directAction(subrole: "AXNotificationCenterAlertStack", names: ["AXPress"]) == nil)
}

@Test func `details reveals notification responses without pressing one or reopening an expanded alert`() {
  let role = "AXNotificationCenterAlert"
  let details = "Name:Show Details\nTarget:0x0\nSelector:(null)"
  let responses = ["AXPress", "Name:Reply", "Name:Delete", "Name:Close"]
  #expect(Operation.Notification.detailsAction(subrole: role, names: responses + [details]) == details)
  #expect(Operation.Notification
    .detailsAction(subrole: role, names: responses + [details, "Name:Options"]) == "Name:Options")
  #expect(Operation.Notification.detailsAction(subrole: role, names: responses + ["Name:Hide Details"]) == nil)
  #expect(Operation.Notification.detailsAction(subrole: role, names: ["AXPress", details, "Name:Close"]) == "AXPress")
}

@Test func `details prefers options without choosing a notification response`() {
  let options = "Name:Options\nTarget:0x0\nSelector:(null)"
  for role in ["AXNotificationCenterBanner", "AXNotificationCenterAlert"] {
    #expect(Operation.Notification.detailsAction(subrole: role, names: ["AXPress", "AXShowMenu", options]) == options)
    #expect(Operation.Notification.detailsAction(subrole: role, names: ["AXPress", "AXShowMenu"]) == "AXShowMenu")
    #expect(Operation.Notification.detailsAction(subrole: role, names: ["AXClose", "AXPress"]) == "AXPress")
    #expect(Operation.Notification.detailsAction(subrole: role, names: ["Name:Reply", "Name:Delete", "AXClose"]) == nil)
    #expect(Operation.Notification.detailsAction(subrole: role + "Stack", names: ["AXPress"]) == nil)
  }
  #expect(Operation.Notification.detailsAction(subrole: "AXButton", names: ["AXPress"]) == nil)
  #expect(Operation.Notification.isOptionsControl(role: "AXMenuButton", label: "Options"))
  #expect(Operation.Notification.isOptionsControl(role: "AXPopUpButton", label: "Options"))
  #expect(Operation.Notification.menuOrPress(in: ["AXPress", "AXShowMenu"]) == "AXShowMenu")
  #expect(Operation.Notification.menuOrPress(in: ["Name:Reply", "Name:Delete"]) == nil)
  #expect(!Operation.Notification.isOptionsControl(role: "AXStaticText", label: "Options"))
  #expect(!Operation.Notification.isOptionsControl(role: "AXButton", label: "Reply"))
}

@Test func `dismiss notification uses only an advertised individual close action`() {
  let close = "Name:Close\nTarget:0x0\nSelector:(null)"
  #expect(Operation.Notification.isNotification("AXNotificationCenterBanner"))
  #expect(Operation.Notification.isNotification("AXNotificationCenterAlert"))
  #expect(!Operation.Notification.isNotification("AXNotificationCenterAlertStack"))
  #expect(!Operation.Notification.isNotification("AXWindow"))
  #expect(Operation.Notification.isStack("AXNotificationCenterAlertStack"))
  #expect(Operation.Notification.isStack("AXNotificationCenterBannerStack"))
  #expect(!Operation.Notification.isStack("AXNotificationCenterAlert"))
  #expect(Operation.Notification.closeAction(in: ["AXPress", "Name:Show Details", close]) == close)
  #expect(Operation.Notification.closeAction(in: ["AXClose"]) == "AXClose")
  #expect(Operation.Notification.closeAction(in: ["AXPress", "Name:Clear All", "Name:Close Settings"]) == nil)
  #expect(Operation.Notification.dismissOrExpandAction(
    subrole: "AXNotificationCenterAlertStack", names: ["Name:Clear All", "AXPress"],
  ) == "AXPress")
  #expect(Operation.Notification.dismissOrExpandAction(
    subrole: "AXNotificationCenterBannerStack", names: ["Name:Clear All"],
  ) == nil)
  #expect(Operation.Notification.dismissOrExpandAction(
    subrole: "AXNotificationCenterAlert", names: ["AXPress", close],
  ) == close)
}
