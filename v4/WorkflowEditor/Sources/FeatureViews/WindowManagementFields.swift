import Commands
import SwiftUI

@Injectable
struct WindowManagementFields: View {
  typealias Kind = Command.WindowManagement.Kind
  typealias Direction = Command.WindowManagement.Direction

  enum Action: CaseIterable {
    case center, nextDisplayCenter, nextDisplayRelative, move, grow, shrink, anchor, fill

    var label: LocalizedStringResource {
      switch self {
      case .center: "Center Window"
      case .nextDisplayCenter: "Move to Next Display and Center"
      case .nextDisplayRelative: "Move to Next Display and Keep Relative Position"
      case .move: "Move Window"
      case .grow: "Grow Window"
      case .shrink: "Shrink Window"
      case .anchor: "Anchor Window"
      case .fill: "Fill Usable Display with Padding"
      }
    }
  }

  struct Draft {
    var action: Action
    var direction: Direction = .trailing
    var distance = "8"
    var padding = "0"
    var constrained = false

    init(_ kind: Kind) {
      switch kind {
      case .center:
        action = .center
      case .moveToNextDisplay(mode: .center):
        action = .nextDisplayCenter
      case .moveToNextDisplay(mode: .relative):
        action = .nextDisplayRelative
      case let .move(distance, direction, padding, constrained):
        action = .move
        (self.distance, self.direction, self.padding, self.constrained) = (
          String(distance),
          direction,
          String(padding),
          constrained,
        )
      case let .increaseSize(distance, direction, padding, constrained):
        action = .grow
        (self.distance, self.direction, self.padding, self.constrained) = (
          String(distance),
          direction,
          String(padding),
          constrained,
        )
      case let .decreaseSize(distance, direction, constrained):
        action = .shrink
        (self.distance, self.direction, self.constrained) = (String(distance), direction, constrained)
      case let .anchor(position, padding):
        action = .anchor
        (direction, self.padding) = (position, String(padding))
      case let .fullscreen(padding):
        action = .fill
        self.padding = String(padding)
      }
    }

    var kind: Kind? {
      let distance = Int(distance) ?? -1
      let padding = Int(padding) ?? -1
      let result: Kind = switch action {
      case .center: .center
      case .nextDisplayCenter: .moveToNextDisplay(mode: .center)
      case .nextDisplayRelative: .moveToNextDisplay(mode: .relative)
      case .move: .move(by: distance, direction: direction, padding: padding, constrainedToScreen: constrained)
      case .grow: .increaseSize(by: distance, direction: direction, padding: padding, constrainedToScreen: constrained)
      case .shrink: .decreaseSize(by: distance, direction: direction, constrainedToScreen: constrained)
      case .anchor: .anchor(position: direction, padding: padding)
      case .fill: .fullscreen(padding: padding)
      }
      return result.isValid ? result : nil
    }
  }

  private static let directions: [Direction] = [
    .topLeading, .top, .topTrailing, .leading, .trailing, .bottomLeading, .bottom, .bottomTrailing,
  ]

  @Binding var draft: Draft
  let initialFocus: CommandEditorFocus

  var content: some View {
    Picker("Action", selection: $draft.action) {
      ForEach(Action.allCases, id: \.self) { action in
        Text(action.label).tag(action)
      }
    }
    .pickerStyle(.menu)
    .focused(initialFocus, equals: .editor)

    switch draft.action {
    case .move, .grow, .shrink:
      directionPicker("Direction")
      numberField("Distance (pt)", text: $draft.distance)
      Toggle("Constrain to Usable Display", isOn: $draft.constrained)
      if draft.action != .shrink {
        numberField("Padding (pt)", text: $draft.padding)
        if !draft.constrained {
          Text("Padding only applies when constrained to the usable display.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    case .anchor:
      directionPicker("Position")
      numberField("Padding (pt)", text: $draft.padding)
    case .fill:
      numberField("Padding (pt)", text: $draft.padding)
      Text("Fills the usable display area without entering a macOS full-screen Space.")
        .font(.caption)
        .foregroundStyle(.secondary)
    case .center, .nextDisplayCenter, .nextDisplayRelative:
      EmptyView()
    }

    if draft.kind == nil {
      Text("Enter nonnegative whole numbers for distance and padding.")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
  }

  private func numberField(_ label: LocalizedStringResource, text: Binding<String>) -> some View {
    LabeledContent {
      TextField(text: text) { Text(label) }
        .labelsHidden()
    } label: {
      Text(label)
    }
  }

  private func directionPicker(_ label: LocalizedStringResource) -> some View {
    Picker(selection: $draft.direction) {
      ForEach(Self.directions, id: \.self) { direction in
        Text(direction.windowManagementLabel).tag(direction)
      }
    } label: {
      Text(label)
    }
    .pickerStyle(.menu)
  }
}
