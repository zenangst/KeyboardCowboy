import SwiftUI

extension View {
  func toolbarFade() -> some View {
    overlay(alignment: .top) {
      GeometryReader { proxy in
        Rectangle()
          .fill(.regularMaterial)
          .frame(height: proxy.safeAreaInsets.top)
          .mask(LinearGradient(colors: [.black, .black, .black, .clear], startPoint: .top, endPoint: .bottom))
          .ignoresSafeArea(edges: .top)
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }
}
