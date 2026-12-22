import SwiftUI

@Injectable
struct EditorChordChain<Chord, Badge: View>: View {
  let chords: [Chord]
  @ViewBuilder let badge: (Chord) -> Badge

  var content: some View {
    ScrollView(.horizontal) {
      HStack(spacing: \.controlGap) {
        ForEach(Array(chords.enumerated()), id: \.offset) { index, chord in
          if index > 0 {
            Image(systemName: "chevron.forward").accessibilityLabel("then")
          }
          badge(chord)
        }
      }
      .padding(.vertical, \.compact)
    }
    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
  }
}
