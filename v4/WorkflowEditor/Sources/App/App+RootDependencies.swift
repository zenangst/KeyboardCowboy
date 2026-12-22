import Bonzai
import SwiftUI

@MainActor
final class RootDependencies: ObservableObject {
  @Published var brand = BonzaiBrand.keyboardCowboy

  init() {
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(injected),
      name: NSNotification.Name(rawValue: "INJECTION_BUNDLE_NOTIFICATION"),
      object: nil,
    )
  }

  @objc func injected() {
    brand = .keyboardCowboy

    print(brand)
  }
}
