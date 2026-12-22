import Bonzai
import SwiftUI

@Injectable
struct EditorKeycap: View {
  @Brand private var brand
  let legend: String
  var modifierName: String?
  var selected = false

  var content: some View {
    let shape = RoundedRectangle(cornerRadius: brand.keycapRadius, style: .continuous)
    let size = brand.keycapSize
    VStack(alignment: .trailing, spacing: \.compact) {
      Text(legend)
        .font(.system(size: 13, weight: .semibold, design: .rounded))
        .minimumScaleFactor(0.8)
      if let modifierName {
        Text(modifierName)
          .font(.system(size: 10, weight: .medium, design: .rounded))
      }
    }
    .lineLimit(1)
    .padding(.horizontal, \.controlGap)
    .frame(minWidth: modifierName == nil ? size : size * 2, minHeight: modifierName == nil ? size : size * 5 / 3)
    .background(.background, in: shape)
    .background(alignment: .bottom) { shape.fill(.secondary.opacity(0.35)).offset(y: 1) }
    .overlay {
      if selected {
        shape.fill(.tint.opacity(0.16)).strokeBorder(.tint, lineWidth: 1.5)
      } else {
        shape.strokeBorder(.primary.opacity(0.2))
      }
    }
    .contentShape(shape)
  }
}
