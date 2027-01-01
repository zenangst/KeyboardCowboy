import AppKit
import Configuration
import SwiftUI
import Testing
@testable import WorkflowEditor

@MainActor
struct WorkflowToolbarTests {
  @Test
  @available(macOS 27, *)
  func `editor toolbar stays visible while resizing the Applications layout`() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    defer { try? FileManager.default.removeItem(at: home) }

    let fixture = try JSONDecoder().decode(ConfigurationFile.self, from: Data(Self.applicationFixture.utf8))
    try JSONEncoder().encode(fixture).write(to: location.url)
    let editor = EditorConfiguration()
    let observer = Task { await editor.watchConfiguration(at: location) }
    defer { observer.cancel() }
    let deadline = ContinuousClock.now + .seconds(3)
    while editor.selectedGroup == nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    editor.selectWorkflows(["xcode"])
    try #require(editor.canRenameWorkflow)

    _ = NSApplication.shared
    var frame = NSRect(x: -100_000, y: -100_000, width: 1420, height: 600)
    let window = NSWindow(
      contentRect: frame, styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false,
    )
    window.appearance = NSAppearance(named: .aqua)
    window.toolbarStyle = .unified
    window.contentViewController = NSHostingController(rootView: MainContentView(configuration: editor)
      .frame(minWidth: 480, minHeight: 320)
      .environment(\.brand, .keyboardCowboy)
      .buttonStyle(EditorButtonStyle()))
    window.setFrame(frame, display: true)
    window.display()
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(250))

    let content = try #require(window.contentView)
    let split = try #require(descendants(of: content).compactMap { $0 as? NSSplitView }.first)
    split.setPosition(frame.width * 0.18, ofDividerAt: 0)
    split.setPosition(frame.width * 0.42, ofDividerAt: 1)
    try await Task.sleep(for: .milliseconds(250))
    let detail = try #require(split.arrangedSubviews.last)
    #expect(abs(detail.convert(detail.bounds, to: nil).minX - frame.width * 0.42) <= 2)
    try capture(window, "actual-initial")
    try await verifyResize(window, split: split, frame: frame)
    observer.cancel()
    await observer.value
  }

  private func verifyResize(_ window: NSWindow, split: NSSplitView, frame initialFrame: NSRect) async throws {
    var frame = initialFrame
    let itemView = try #require(window.titlebarAccessoryViewControllers.first?.view)
    let toolbar = try #require(window.toolbar)
    let controls = descendants(of: itemView)
    let menu = try #require(controls.compactMap { $0 as? NSPopUpButton }.first)
    let toggle = try #require(controls.compactMap { $0 as? NSSwitch }.first)
    try verifyIconLeadingEdge(in: itemView)
    var failures = [Int]()
    let sweep = Array(stride(from: 1420, through: 950, by: -1)) + Array(951 ... 1420)
    for width in sweep + [950, 1420, 1024, 1420, 950, 1420] + sweep {
      frame.size.width = CGFloat(width)
      window.setFrame(frame, display: true)
      if !isVisible(menu, in: window) || !isVisible(toggle, in: window) {
        failures.append(width)
      }
      try await Task.sleep(for: .milliseconds(2))
      if !isVisible(menu, in: window) || !isVisible(toggle, in: window) {
        failures.append(width)
      }
    }
    #expect(failures.isEmpty, "First failing widths: \(failures.prefix(12))")
    #expect(split.dividerThickness > 0)
    #expect(!toolbar.items.contains { ($0 as? NSTrackingSeparatorToolbarItem)?.dividerIndex == 1 })
    let pane = try #require(split.arrangedSubviews.last)
    let scroll = try #require(descendants(of: pane).compactMap { $0 as? NSScrollView }.first)
    #expect(scroll.documentView?.visibleRect.isEmpty == false)
    let paneBounds = pane.convert(pane.bounds, to: nil)
    let itemBounds = itemView.convert(itemView.bounds, to: nil)
    #expect(abs(itemBounds.minX - paneBounds.minX) <= 2)
    try verifyIconLeadingEdge(in: itemView)
    try capture(window, "actual-final")
    frame.size.width = 950
    window.setFrame(frame, display: true)
    try await Task.sleep(for: .milliseconds(250))
    #expect(isVisible(menu, in: window) && isVisible(toggle, in: window))
    try verifyIconLeadingEdge(in: itemView)
    try capture(window, "actual-narrow")
  }

  private func verifyIconLeadingEdge(in accessory: NSView) throws {
    guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode") != nil else { return }

    let bounds = accessory.bounds
    let sample = CGRect(x: bounds.minX, y: bounds.midY - 12, width: 24, height: 24)
    let bitmap = try #require(accessory.bitmapImageRepForCachingDisplay(in: sample))
    accessory.cacheDisplay(in: sample, to: bitmap)
    let scale = CGFloat(bitmap.pixelsWide) / sample.width
    let firstBlueColumn = (0 ..< bitmap.pixelsWide).first { x in
      (0 ..< bitmap.pixelsHigh)
        .filter { y in
          guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }

          return color.blueComponent - color.redComponent > 0.18
        }
        .count >= Int(4 * scale)
    }
    let iconX = try #require(firstBlueColumn)
    #expect(abs(CGFloat(iconX) / scale - 8) <= 2)
  }

  private func isVisible(_ view: NSView, in window: NSWindow) -> Bool {
    view.window === window && !view.isHiddenOrHasHiddenAncestor && view.frame.width > 0
  }

  private static let applicationFixture = """
  {"schemaVersion":1,"requiresActivationReview":false,"configurations":[
    {"id":"fixture","name":"Default configuration","groups":[
      {"id":"applications","name":"Applications","symbol":"app.dashed","color":"#C4513D","isEnabled":true,
        "workflows":[{"id":"xcode","name":"Xcode","isEnabled":true,"commands":[
          {"id":"open","name":"Open App","isEnabled":true,"kind":"applicationCommand","content":{"application":{"_0":{
            "application":{"bundleIdentifier":"com.apple.dt.Xcode","bundleName":"Xcode",
                           "path":"/Applications/Xcode.app"},
            "action":"open","meta":{"id":"open","name":"Open App","enabled":true}
          }}}}
        ]}]}
    ]}
  ]}
  """

  private func capture(_ window: NSWindow, _ name: String) throws {
    guard let path = ProcessInfo.processInfo.environment["KC_TOOLBAR_PROBE_OUTPUT"],
          let frame = window.contentView?.superview,
          let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }

    frame.cacheDisplay(in: frame.bounds, to: bitmap)
    let output = URL(filePath: path).appending(path: "\(name).png")
    try bitmap.representation(using: .png, properties: [:])?.write(to: output)
  }

  @Test(arguments: [
    (false, 224.0, "Native"),
    (false, 360.0, "Native"),
    (true, 360.0, String(repeating: "Long workflow name ", count: 20)),
  ])
  @available(macOS 27, *)
  func `workflow toolbar follows the detail column`(
    expanded: Bool, middleWidth: CGFloat, name: String,
  ) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    defer { try? FileManager.default.removeItem(at: home) }

    try Data("""
    {"schemaVersion":1,"requiresActivationReview":false,"configurations":[
      {"id":"fixture","name":"Fixture","groups":[
        {"id":"group","name":"Group","symbol":"folder","color":"#5783D0","isEnabled":true,
          "workflows":[{"id":"native","name":"\(name)","isEnabled":true,"commands":[]}]}
      ]}
    ]}
    """.utf8).write(to: location.url)
    let editor = EditorConfiguration()
    let observer = Task { await editor.watchConfiguration(at: location) }
    defer { observer.cancel() }
    let deadline = ContinuousClock.now + .seconds(3)
    while editor.selectedGroup == nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    editor.selectWorkflows(["native"])
    try #require(editor.canRenameWorkflow)

    _ = NSApplication.shared
    var frame = NSRect(x: -100_000, y: -100_000, width: 1476, height: 600)
    let window = NSWindow(
      contentRect: frame, styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false,
    )
    let layout = ProbeLayout()
    window.toolbarStyle = .unified
    window.contentViewController = NSHostingController(
      rootView: ToolbarProbe(layout: layout, expanded: expanded, middleWidth: middleWidth).environment(editor),
    )
    window.setFrame(frame, display: true)
    window.display()
    defer { window.orderOut(nil) }

    _ = try await verifyAlignment(window, expanded: expanded, middleWidth: middleWidth)
    frame.size.width = 1024
    window.setFrame(frame, display: true)
    let shownX = try await verifyAlignment(window, expanded: expanded, middleWidth: middleWidth)
    #expect(window.frame.width == frame.width)
    layout.columns = .doubleColumn
    let hiddenX = try await verifyAlignment(window, expanded: expanded, middleWidth: middleWidth)
    #expect(hiddenX < shownX)
    layout.columns = .all
    let restoredX = try await verifyAlignment(window, expanded: expanded, middleWidth: middleWidth)
    #expect(abs(restoredX - shownX) <= 2)

    observer.cancel()
    await observer.value
  }

  private func verifyAlignment(_ window: NSWindow, expanded: Bool, middleWidth: CGFloat) async throws -> CGFloat {
    try await Task.sleep(for: .milliseconds(250))
    #expect(!window.isVisible)
    let content = try #require(window.contentView)
    let views = descendants(of: content)
    let detail = try #require(views.first { $0.identifier?.rawValue == "Detail" })
    let middle = try #require(views.first { $0.identifier?.rawValue == "Middle" })
    let itemView = try #require(window.titlebarAccessoryViewControllers.first?.view)
    try #require(isVisible(itemView, in: window))
    let controls = descendants(of: itemView)
    let menu = try #require(controls.compactMap { $0 as? NSPopUpButton }.first)
    let toggle = try #require(controls.compactMap { $0 as? NSSwitch }.first)
    let detailBounds = detail.convert(detail.bounds, to: nil)
    let menuBounds = menu.convert(menu.bounds, to: nil)
    let toggleBounds = toggle.convert(toggle.bounds, to: nil)
    let groupItem = try #require(window.toolbar?.visibleItems?.first { $0.label == "Hide Sidebar" })
    let group = try #require(groupItem.view)
    let groupBounds = group.convert(group.bounds, to: nil)
    let itemBounds = itemView.convert(itemView.bounds, to: nil)
    #expect(itemBounds.contains(menuBounds) && itemBounds.contains(toggleBounds))
    #expect(abs(menuBounds.midY - groupBounds.midY) <= 2)
    #expect(abs(itemBounds.minX + 8 - detailBounds.minX) <= 2)
    #expect(groupBounds.maxX <= itemBounds.minX)
    #expect(middle.bounds.width >= middleWidth - 2)
    #expect(menu.isEnabled && toggle.isEnabled)
    let menuOffset = menuBounds.minX - detailBounds.minX
    #expect(menuOffset > 24)
    if !expanded {
      #expect((60 ... 100).contains(menuOffset))
    }
    #expect(menuBounds.minY >= detailBounds.maxY)
    #expect(abs(toggleBounds.maxX - detailBounds.maxX) <= 2)
    #expect(abs(menuBounds.midY - toggleBounds.midY) <= 2)
    #expect(menuBounds.maxX < toggleBounds.minX)
    if expanded {
      let field = try #require(controls.compactMap { $0 as? NSTextField }.first)
      let fieldBounds = field.convert(field.bounds, to: nil)
      #expect(itemBounds.contains(fieldBounds))
      #expect(menuBounds.maxX < fieldBounds.minX && fieldBounds.maxX < toggleBounds.minX)
    }
    return detailBounds.minX
  }

  private func descendants(of view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + descendants(of: $0) }
  }
}

@Observable
private final class ProbeLayout {
  var columns: NavigationSplitViewVisibility = .all
}

@available(macOS 27, *)
private struct ToolbarProbe: View {
  @Bindable var layout: ProbeLayout
  let expanded: Bool
  let middleWidth: CGFloat
  @State private var query = ""

  var body: some View {
    NavigationSplitView(columnVisibility: $layout.columns) {
      Text("Fixture")
        .navigationSplitViewColumnWidth(ideal: 260)
        .toolbar(removing: .sidebarToggle)
        .toolbar {
          if layout.columns == .all {
            ToolbarItem { Button("Add Group", systemImage: "folder.badge.plus") {} }
          }
        }
    } content: {
      Text("Native")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ColumnProbe(name: "Middle"))
        .navigationTitle("Group")
        .navigationSplitViewColumnWidth(min: middleWidth, ideal: middleWidth)
        .toolbar {
          ToolbarItem(placement: .navigation) {
            HStack(spacing: \.large) {
              Button("Hide Sidebar", systemImage: "sidebar.left") {}
                .buttonStyle(EditorButtonStyle(toolbar: true))
              Button("Add Workflow", systemImage: "plus") {}
                .buttonStyle(EditorButtonStyle(toolbar: true))
              Text(expanded ? "Applications" : "Group").font(.headline)
            }
            .labelStyle(.iconOnly)
          }
          .hideSharedBackground()
        }
    } detail: {
      ColumnProbe(name: "Detail")
        .padding(.horizontal, \.large)
        .modifier(DetailSplit.WorkflowToolbar(rename: .constant(nil), groupTint: nil) {
          WorkflowSearchField(query: $query, expanded: .constant(expanded)) {}
        })
    }
    .toolbar(removing: .title)
    .toolbarBackground(.hidden, for: .windowToolbar)
    .environment(\.brand, .keyboardCowboy)
  }
}

private struct ColumnProbe: NSViewRepresentable {
  let name: String

  func makeNSView(context _: Context) -> NSView {
    let view = NSView()
    view.identifier = NSUserInterfaceItemIdentifier(name)
    return view
  }

  func updateNSView(_: NSView, context _: Context) {}
}
