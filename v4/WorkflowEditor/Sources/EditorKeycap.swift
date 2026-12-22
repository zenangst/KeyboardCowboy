import SwiftUI

@Injectable
struct EditorKeycap: View {
  let legend: String
  var modifierName: String?
  var selected = false

  var content: some View {
    let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
    VStack(alignment: .trailing, spacing: 2) {
      Text(legend)
        .font(.system(size: 13, weight: .semibold, design: .rounded))
      if let modifierName {
        Text(modifierName)
          .font(.system(size: 10, weight: .medium, design: .rounded))
      }
    }
    .lineLimit(1)
    .padding(.horizontal, 6)
    .frame(minWidth: modifierName == nil ? 24 : 48, minHeight: modifierName == nil ? 24 : 40)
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

@Injectable
struct EditorChordChain<Chord, Badge: View>: View {
  let chords: [Chord]
  @ViewBuilder let badge: (Chord) -> Badge

  var content: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 6) {
        ForEach(Array(chords.enumerated()), id: \.offset) { index, chord in
          if index > 0 {
            Image(systemName: "chevron.forward").accessibilityLabel("then")
          }
          badge(chord)
        }
      }
      .padding(.vertical, 2)
    }
    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
  }
}
