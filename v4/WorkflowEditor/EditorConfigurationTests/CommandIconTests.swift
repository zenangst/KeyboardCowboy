import Configuration
import SwiftUI
import Testing
@testable import WorkflowEditor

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
    let view = CommandIcon(command: command).frame(width: 24, height: 24)
    let pixels = try renderedPixels(view)
    #expect(pixels.contains { $0 != 0 }, "Missing artwork for \(command.name)")
  }
  let firstTwo = WorkflowIconStack(commands: Array(audit.commands.prefix(2)))
  let firstThree = WorkflowIconStack(commands: Array(audit.commands.prefix(3)))
  let full = WorkflowIconStack(commands: audit.commands)
  #expect(try renderedPixels(firstThree) == renderedPixels(full))
  #expect(try renderedPixels(firstThree) != renderedPixels(firstTwo))
}

@MainActor
private func renderedPixels(_ view: some View) throws -> Data {
  let renderer = ImageRenderer(content: view)
  renderer.scale = 2
  return try #require(renderer.cgImage?.dataProvider?.data as Data?)
}
