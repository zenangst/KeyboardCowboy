import Configuration
import SwiftUI

@Injectable
struct CommandIcon: View {
  let command: ConfigurationDocument.CommandRow

  var content: some View {
    let icon = CommandIconResolver(command: command)
    icon.image
      .resizable()
      .scaledToFit()
      .overlay {
        if let legend = icon.keyLegend {
          GeometryReader { proxy in
            Text(legend)
              .font(.system(size: proxy.size.height * 0.46, weight: .semibold, design: .rounded))
              .foregroundStyle(.white)
              .lineLimit(1)
              .minimumScaleFactor(0.5)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }
      }
      .opacity(command.isEffectivelyEnabled ? 1 : 0.5)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}
