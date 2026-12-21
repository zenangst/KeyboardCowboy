import Foundation
import HostInput
import Observation

@MainActor
@Observable
final class ServicePreferences {
  private let defaults: UserDefaults
  private static let workflowsKey = "workflowsEnabled"
  private static let remappingKey = "remappingEnabled"
  private static let keystrokeDeliveryKey = "keystrokeDelivery"
  private static let appleScriptHostKey = "approvedAppleScriptHost"
  private static let isolatedHost = "AppleScriptExecutor.xpc/v1"

  private(set) var appleScriptHostApproved: Bool
  private(set) var workflowsEnabled: Bool
  private(set) var remappingEnabled: Bool
  private(set) var keystrokeDelivery: HostInput.KeystrokeDelivery
  private var remappingForLaunch = false
  var remappingRequested: Bool { remappingEnabled || remappingForLaunch }

  init(defaults: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier) {
    self.defaults = defaults
    // Ignore argument-domain overrides: consent must have been persisted by the user.
    let saved = domain.flatMap { defaults.persistentDomain(forName: $0) }
    appleScriptHostApproved = saved?[Self.appleScriptHostKey] as? String == Self.isolatedHost
    workflowsEnabled = defaults.object(forKey: Self.workflowsKey) as? Bool ?? true
    remappingEnabled = defaults.bool(forKey: Self.remappingKey)
    keystrokeDelivery = defaults.string(forKey: Self.keystrokeDeliveryKey)
      .flatMap(HostInput.KeystrokeDelivery.init(rawValue:)) ?? .systemWide
  }

  func setAppleScriptHostApproved(_ approved: Bool) {
    appleScriptHostApproved = approved
    defaults.set(approved ? Self.isolatedHost : nil, forKey: Self.appleScriptHostKey)
  }

  func setKeystrokeDelivery(_ delivery: HostInput.KeystrokeDelivery) {
    keystrokeDelivery = delivery
    defaults.set(delivery.rawValue, forKey: Self.keystrokeDeliveryKey)
  }

  func setWorkflowsEnabled(_ enabled: Bool) {
    workflowsEnabled = enabled
    defaults.set(enabled, forKey: Self.workflowsKey)
  }

  func setRemappingEnabled(_ enabled: Bool) {
    remappingEnabled = enabled
    remappingForLaunch = false
    defaults.set(enabled, forKey: Self.remappingKey)
  }

  func requestRemappingForLaunch() {
    remappingForLaunch = true
  }
}
