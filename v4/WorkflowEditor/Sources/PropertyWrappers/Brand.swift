import Bonzai
import SwiftUI

@propertyWrapper
struct Brand: DynamicProperty {
  @Environment(\.brand) private var brand

  init() {}

  var wrappedValue: BonzaiBrand { brand }
}
