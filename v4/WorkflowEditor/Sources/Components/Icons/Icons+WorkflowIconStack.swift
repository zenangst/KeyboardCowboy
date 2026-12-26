import Bonzai
import Configuration
import SwiftUI

@Injectable
struct WorkflowIconStack: View {
  @Brand private var brand
  let commands: [ConfigurationDocument.CommandRow]

  var content: some View {
    let enabledCommands = commands.filter(\.isEffectivelyEnabled)
    let layers = enabledCommands.prefix(3)
    let side = brand.commandIconSize
    let step = brand.spacing.small
    ZStack(alignment: .top) {
      if enabledCommands.isEmpty {
        Image(systemName: "app.dashed").foregroundStyle(.secondary)
      }
      // Layer positions stay distinct even for imported commands with conflicting IDs.
      ForEach(Array(layers.enumerated()), id: \.offset) { depth, command in
        let size = side - CGFloat(depth) * step
        CommandIcon(command: command)
          .frame(width: size, height: size)
          .background(Color(.windowBackgroundColor))
          .clipShape(RoundedRectangle(cornerRadius: brand.cornerRadius.small * size / side))
          .shadow(color: .black.opacity(0.3), radius: 2, y: -1)
          .padding(.top, CGFloat(layers.count - 1 - depth) * step)
          .zIndex(-Double(depth))
      }
    }
    .frame(width: side, height: side + 2 * step)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
