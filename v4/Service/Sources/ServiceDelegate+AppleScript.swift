import Foundation
import ScriptingFeature

extension AppleScript.XPC {
  static func embedded(in bundle: Bundle = .main) -> AppleScript.XPC? {
    let url = bundle.bundleURL.appending(path: "Contents/XPCServices/AppleScriptExecutor.xpc")
    guard let host = bundle.bundleIdentifier,
          let team = bundle.object(forInfoDictionaryKey: "SigningTeam") as? String,
          team.wholeMatch(of: /[A-Z0-9]{10}/) != nil,
          Bundle(url: url)?.bundleIdentifier == host + ".AppleScriptExecutor" else { return nil }

    return AppleScript.XPC(host: host, team: team)
  }
}

extension ServiceDelegate {
  var hasAppleScriptHelper: Bool { appleScriptClient != nil }

  func makeRunner(keyboard: KeyboardActivation) -> ServiceRunner {
    let runner = ServiceRunner(
      keystrokeDelivery: { [preferences] in preferences.keystrokeDelivery },
      presentNotification: keyboard.presentNotification,
      appleScriptClient: appleScriptClient,
      appleScriptConsent: { [preferences] in preferences.appleScriptHostApproved },
      openEditor: { [weak self] in
        let arguments = self?.configurationOverrideURL.map { ["--configuration", $0.path] } ?? []
        try await EditorLauncher.open(arguments: arguments)
      },
    )
    installApplicationAlerts(keyboard: keyboard, runner: runner)
    return runner
  }

  func setAppleScriptHostApproved(_ approved: Bool) {
    guard !runner.runGate.isStopped, !approved || hasAppleScriptHelper,
          approved != preferences.appleScriptHostApproved else { return }

    preferences.setAppleScriptHostApproved(approved)
    runner.configurationRevision &+= 1
    if !approved { appleScriptClient?.cancelCurrentRequest() }
    if !runner.configurationReloadFailed { refreshKeyboardActivation() }
  }
}
