import Foundation
import Observation

@MainActor
@Observable
final class ServicePreferences {
  private let defaults: UserDefaults
  private static let workflowsKey = "workflowsEnabled"
  private static let remappingKey = "remappingEnabled"
  private static let tabPresetKey = "tabPresetEnabled"

  private(set) var workflowsEnabled: Bool
  private(set) var remappingEnabled: Bool
  private(set) var tabPresetEnabled: Bool
  private var remappingForLaunch = false
  var remappingRequested: Bool { remappingEnabled || remappingForLaunch }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    workflowsEnabled = defaults.object(forKey: Self.workflowsKey) as? Bool ?? true
    remappingEnabled = defaults.bool(forKey: Self.remappingKey)
    tabPresetEnabled = defaults.bool(forKey: Self.tabPresetKey)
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

  func setTabPresetEnabled(_ enabled: Bool) {
    tabPresetEnabled = enabled
    defaults.set(enabled, forKey: Self.tabPresetKey)
  }
}
