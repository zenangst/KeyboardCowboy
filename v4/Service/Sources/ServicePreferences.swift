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

  private(set) var workflowsEnabled: Bool
  private(set) var remappingEnabled: Bool
  private(set) var keystrokeDelivery: HostInput.KeystrokeDelivery
  private var remappingForLaunch = false
  var remappingRequested: Bool { remappingEnabled || remappingForLaunch }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    workflowsEnabled = defaults.object(forKey: Self.workflowsKey) as? Bool ?? true
    remappingEnabled = defaults.bool(forKey: Self.remappingKey)
    keystrokeDelivery = defaults.string(forKey: Self.keystrokeDeliveryKey)
      .flatMap(HostInput.KeystrokeDelivery.init(rawValue:)) ?? .systemWide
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
