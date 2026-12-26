import Configuration
import SwiftUI
import Testing
@testable import WorkflowEditor

@MainActor
@Test func `command icon artwork reuses only matching native images`() throws {
  let artwork = CommandIconArtwork()
  let icon = try #require(NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil))
  var loads = 0
  for key in ["app:example", "app:example", "file:example"] {
    _ = artwork.image(for: key) {
      loads += 1
      return icon
    }
  }
  #expect(loads == 2)
}

@MainActor
@Test func `gallery renders command icons and stacks only the first three`() throws {
  let fixture = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appending(path: "Scripts/Fixtures/EditorDevWorkflows.json")
  let document = try ConfigurationReader.load(from: fixture)
  let gallery = try #require(document.configurations.first?.groups.first)
  #expect(gallery.id == "command-gallery")
  let audit = try #require(gallery.workflows.first)
  let examples = gallery.workflows.dropFirst()
  #expect(examples.count == 32)
  #expect(examples.allSatisfy { $0.commands.count == 1 })
  #expect(audit.commands.count == 26)
  #expect(audit.commands.map(\.name) == examples.prefix(26).map(\.name))

  for command in examples.flatMap(\.commands) {
    for size: CGFloat in [24, 20, 16] {
      let view = CommandIcon(command: command).frame(width: size, height: size)
      let extent = try visibleExtent(view)
      #expect(abs(extent - size) <= 1, "\(command.name): \(extent) pt at \(size) pt")
    }
  }
  let firstTwo = WorkflowIconStack(commands: Array(audit.commands.prefix(2)))
  let firstThree = WorkflowIconStack(commands: Array(audit.commands.prefix(3)))
  let full = WorkflowIconStack(commands: audit.commands)
  #expect(try renderedPixels(firstThree) == renderedPixels(full))
  #expect(try renderedPixels(firstThree) != renderedPixels(firstTwo))

  let disabledFirst = try disabled(audit.commands[0])
  let enabledAfterDisabled = WorkflowIconStack(commands: [disabledFirst, audit.commands[1]])
  let enabledOnly = WorkflowIconStack(commands: [audit.commands[1]])
  #expect(try renderedPixels(enabledAfterDisabled) == renderedPixels(enabledOnly))
  let disabledOnly = WorkflowIconStack(commands: [disabledFirst])
  let empty = WorkflowIconStack(commands: [])
  #expect(try renderedPixels(disabledOnly) == renderedPixels(empty))
}

private func disabled(_ command: ConfigurationDocument.CommandRow) throws -> ConfigurationDocument.CommandRow {
  var value = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? [String: Any])
  value["isEnabled"] = false
  let data = try JSONSerialization.data(withJSONObject: value)
  return try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: data)
}

@MainActor
private func visibleExtent(_ view: some View) throws -> CGFloat {
  let renderer = ImageRenderer(content: view)
  renderer.scale = 2
  let bitmap = try NSBitmapImageRep(cgImage: #require(renderer.cgImage))
  var bounds = CGRect.null
  for x in 0 ..< bitmap.pixelsWide {
    for y in 0 ..< bitmap.pixelsHigh where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 {
      bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
    }
  }
  return max(bounds.width, bounds.height) / renderer.scale
}

@MainActor
private func renderedPixels(_ view: some View) throws -> Data {
  let renderer = ImageRenderer(content: view)
  renderer.scale = 2
  return try #require(renderer.cgImage?.dataProvider?.data as Data?)
}
