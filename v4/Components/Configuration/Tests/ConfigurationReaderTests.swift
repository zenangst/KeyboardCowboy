import Configuration
import Foundation
import Testing

@Test func `reads checked in V 3 fixture without changing it`() throws {
  let fixture = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("../../../../Fixtures/json/designTime.json")
  let original = try Data(contentsOf: fixture)
  let document = try ConfigurationReader.load(from: fixture)
  let configuration = try #require(document.configurations.first)
  #expect(configuration.id == "294FB803-71A1-4849-94A1-8D43F5134B71")
  #expect(configuration.groups.map(\.name) == [
    "Automation", "Applications", "AppleScripts", "Files & Folders",
    "Rebinding", "ShellScripts", "System", "Websites",
  ])
  let commands = configuration.groups.flatMap(\.workflows).flatMap(\.commands)
  #expect(!commands.isEmpty)
  let focusCommands = commands.filter { $0.kind == "windowFocusCommand" }
  #expect(focusCommands.count == 12)
  #expect(focusCommands.allSatisfy { if case .windowFocus = $0.content { true } else { false } })
  #expect(document.source == original)
  #expect(try Data(contentsOf: fixture) == original)
}

@Test func `keeps mixed rows and diagnostics in saved order`() throws {
  let data = Data("""
  [{"id":"config","name":"Example","groups":[{"name":"Group","disabled":true,"workflows":[
    {"name":"Focus","enabled":true,"disabled":true,"commands":[
      {"futureCommand":{"meta":{"id":"future","name":"Future","enabled":false},"unknown":42}},
      {"windowFocusCommand":{"kind":"cycleWindowStack","meta":{"id":"stack","name":"Stack","enabled":true}}},
      {"windowFocusCommand":{"kind":"unknown"}},
      null
    ]}
  ]}]}]
  """.utf8)
  let document = try ConfigurationReader.parse(data)
  let group = try #require(document.configurations.first?.groups.first)
  let workflow = try #require(group.workflows.first)
  #expect(!group.isEnabled)
  #expect(workflow.isEnabled)
  let rows = workflow.commands
  #expect(rows.map(\.kind) == ["futureCommand", "windowFocusCommand", "windowFocusCommand", nil])
  #expect(rows.prefix(2).map(\.id) == ["future", "stack"])
  #expect(rows.first?.name == "Future")
  #expect(rows.first?.isEnabled == false)
  guard case .unsupported = rows[0].content, case let .windowFocus(command) = rows[1].content,
        case .invalid = rows[2].content, case .invalid = rows[3].content
  else {
    Issue.record("Expected unsupported, typed, and invalid rows without dropping any")
    return
  }

  #expect(command.kind.rawValue == "cycleWindowStack")
  #expect(document.source == data)
  let reloaded = try ConfigurationReader.parse(data)
  #expect(reloaded.configurations[0].groups[0].workflows[0].commands.map(\.id) == rows.map(\.id))
}

@Test func `distinguishes empty malformed missing and unreadable documents`() throws {
  #expect(try ConfigurationReader.parse(Data("[]".utf8)).configurations.isEmpty)
  for invalid in ["", "{", "{}", #"[{"id":"a","name":"A"}]"#] {
    #expect(throws: ConfigurationReader.ReadError.self) {
      _ = try ConfigurationReader.parse(Data(invalid.utf8))
    }
  }
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let missing = directory.appendingPathComponent("missing.json")
  do {
    _ = try ConfigurationReader.load(from: missing)
    Issue.record("A missing file unexpectedly loaded")
  } catch let ConfigurationReader.ReadError.missingFile(url) {
    #expect(url == missing)
  }
  #expect(!FileManager.default.fileExists(atPath: missing.path))
  do {
    _ = try ConfigurationReader.load(from: directory)
    Issue.record("A directory unexpectedly loaded as a file")
  } catch let ConfigurationReader.ReadError.unreadableFile(url, _) {
    #expect(url == directory)
  }
}

@Test func `unknown tiling kinds remain unsupported and malformed fill is invalid`() throws {
  let data = Data("""
  [{"id":"config","name":"Config","groups":[{"name":"Group","workflows":[
    {"name":"Tiling","commands":[
      {"windowTilingCommand":{"kind":"futureTiling"}},
      {"windowTilingCommand":{"kind":"fill"}}
    ]}
  ]}]}]
  """.utf8)
  let document = try ConfigurationReader.parse(data)
  let rows = document.configurations[0].groups[0].workflows[0].commands
  guard case .unsupported = rows[0].content, case .invalid = rows[1].content else {
    Issue.record("Expected unsupported tiling and invalid Fill")
    return
  }
}

@Test func `recognizes legacy window families without promoting other system commands`() throws {
  let data = Data("""
  [{"id":"config","name":"Config","groups":[{"name":"Group","workflows":[
    {"name":"Windows","commands":[
      {"windowFocusCommand":{"kind":"moveFocusToNextWindowOnLeft","meta":{"id":"focus","name":"Left","enabled":true}}},
      {"windowTilingCommand":{"kind":"arrangeDynamicQuarters","meta":{"id":"tiles","name":"Quarters","enabled":true}}},
      {"windowManagementCommand":{"kind":{"move":{"by":30,"direction":"leading","constrainedToScreen":true}},\
  "meta":{"id":"move","name":"Move","enabled":true}}},
      {"bundledCommand":{"kind":{"tidy":{"command":{"id":"inner","rules":[{"bundleIdentifier":"com.example.fixture",\
  "tiling":"left"}]}}},"meta":{"id":"tidy","name":"Tidy","enabled":true}}},
      {"systemCommand":{"kind":"minimizeAllOpenWindows","meta":{"id":"minimize","name":"Minimize","enabled":true}}},
      {"systemCommand":{"kind":"hideAllApps","meta":{"id":"hide","name":"Hide","enabled":true}}}
    ]}
  ]}]}]
  """.utf8)
  let document = try ConfigurationReader.parse(data)
  var workflow = document.configurations[0].groups[0].workflows[0]
  let rows = workflow.commands
  guard case .windowFocus = rows[0].content,
        case let .windowTiling(tiling) = rows[1].content,
        case let .windowManagement(management) = rows[2].content,
        case let .windowTidy(tidy) = rows[3].content,
        case let .windowSystem(system) = rows[4].content,
        case .unsupported = rows[5].content
  else {
    Issue.record("Expected typed window commands and an unsupported non-window System command")
    return
  }

  #expect(tiling.kind == .arrangeDynamicQuarters)
  #expect(management.kind == .move(by: 30, direction: .leading, padding: 0, constrainedToScreen: true))
  #expect(tidy.rules.map(\.bundleIdentifier) == ["com.example.fixture"])
  #expect(system.kind == .minimizeAllOpenWindows)
  #expect(document.file == nil)

  workflow.commands.removeLast()
  guard case let .steps(steps) = workflow.executionSupport else {
    Issue.record("Expected supported window steps")
    return
  }

  #expect(steps.count == 5)
}

@Test func `recognizes plain application open and literal open without widening activation`() throws {
  let data = Data("""
  [{"id":"c","name":"Config","groups":[{"name":"Group","workflows":[
    {"name":"Open","commands":[
      {"applicationCommand":{"application":{"bundleIdentifier":"com.example.fixture","bundleName":"Fixture",\
  "path":"/old/Fixture.app"},"action":"open","meta":{"id":"app","name":"App","enabled":true}}},
      {"openCommand":{"path":"https://example.com","meta":{"id":"url","name":"URL","enabled":true}}},
      {"applicationCommand":{"action":"peek","meta":{"id":"peek","name":"Peek","enabled":true}}}
    ]}
  ]}]}]
  """.utf8)
  let document = try ConfigurationReader.parse(data)
  var workflow = document.configurations[0].groups[0].workflows[0]
  guard case .unsupported = workflow.executionSupport else {
    Issue.record("Expected the enabled unsupported Peek step to reject the workflow")
    return
  }

  workflow.commands.removeLast()
  guard case let .steps(steps) = workflow.executionSupport, steps.count == 2,
        case let .application(application) = steps[0], case let .open(open) = steps[1]
  else {
    Issue.record("Expected two ordered Open steps")
    return
  }

  #expect(application.application.bundleIdentifier == "com.example.fixture")
  #expect(open.literalURL?.host == "example.com")
  #expect(document.file == nil)
  workflow.applicationActivationBundleID = "com.example.fixture"
  workflow.keyboardActivation = .init(keyCode: 0, modifiers: [.control])
  var file = ConfigurationFile(configurations: document.configurations, requiresActivationReview: false)
  file.configurations[0].groups[0].workflows[0] = workflow
  #expect(file.applicationActivation() == nil)
  #expect(file.keyboardActivations().isEmpty)
}

@Test func `reads legacy application lifecycle and launch modifiers`() throws {
  let app = #"{"bundleIdentifier":"com.example.fixture","bundleName":"Fixture","path":"/old/Fixture.app"}"#
  let actions = ["open", "hide", "unhide", "close"]
    .map { action in
      let modifiers = action == "open" ? #"["background","onlyIfNotRunning"]"# : "[]"
      return """
      {"applicationCommand":{"application":\(app),"action":"\(action)","modifiers":\(modifiers),\
      "meta":{"id":"\(action)","name":"\(action)","enabled":true}}}
      """
    }
    .joined(separator: ",")
  let document = try ConfigurationReader.parse(Data("""
  [{"id":"c","name":"Config","groups":[{"name":"Group","workflows":[{"name":"Apps","commands":[\(actions)]}]}]}]
  """.utf8))
  let workflow = document.configurations[0].groups[0].workflows[0]
  guard case let .steps(steps) = workflow.executionSupport else {
    Issue.record("Expected supported lifecycle steps")
    return
  }

  #expect(steps.count == 4)
  #expect(steps.compactMap { step -> String? in
    guard case let .application(command) = step else { return nil }

    return command.action.rawValue
  } == ["open", "hide", "unhide", "close"])
  guard let first = steps.first, case let .application(launch) = first else {
    Issue.record("Expected an app launch")
    return
  }

  #expect(launch.modifiers == [.background, .onlyIfNotRunning])
}

@Test func `saved open can use A variable from an earlier enabled step`() throws {
  let document = try ConfigurationReader.parse(Data("""
  [{"id":"c","name":"Config","groups":[{"name":"Group","workflows":[{"name":"Open","commands":[
    {"runShortcut":{"shortcutIdentifier":"00000000-0000-0000-0000-000000000001","meta":{"id":"on","name":"Probe",\
  "enabled":true,\
  "variableName":"result"}}},
    {"openCommand":{"path":"$result","meta":{"id":"open","name":"Open","enabled":true}}},
    {"runShortcut":{"shortcutIdentifier":"Probe","meta":{"id":"off","name":"Probe","enabled":false,\
  "variableName":"result"}}}
  ]}]}]}]
  """.utf8))
  var workflow = document.configurations[0].groups[0].workflows[0]
  guard case let .steps(steps) = workflow.executionSupport else {
    Issue.record("Expected Open to accept the earlier step's variable")
    return
  }

  #expect(steps.count == 2)

  let producer = workflow.commands.removeFirst()
  workflow.commands.append(producer)
  guard case .unsupported = workflow.executionSupport else {
    Issue.record("A later variable producer must not make the workflow runnable")
    return
  }

  workflow.commands.removeLast()
  workflow.commands.reverse()
  guard case .unsupported = workflow.executionSupport else {
    Issue.record("A disabled variable producer must not make the workflow runnable")
    return
  }
}

@Test func `saved open can use the focused document without A preceding step`() throws {
  let document = try ConfigurationReader.parse(Data("""
  [{"id":"c","name":"Config","groups":[{"name":"Group","workflows":[{"name":"Open","commands":[
    {"openCommand":{"path":"$FILEPATH","meta":{"id":"open","name":"Open document","enabled":true}}}
  ]}]}]}]
  """.utf8))
  let workflow = document.configurations[0].groups[0].workflows[0]
  guard case let .steps(steps) = workflow.executionSupport, steps.count == 1,
        case let .open(command) = steps[0]
  else {
    Issue.record("Expected a runnable Open template")
    return
  }

  #expect(command.path == "$FILEPATH")
}

@Test func `reads legacy text metadata and defaults to instant mode`() throws {
  let data = Data("""
  [{"id":"c","name":"Config","groups":[{"name":"Group","workflows":[{"name":"Text","commands":[
    {"textCommand":{"kind":{"insertText":{"_0":{"input":"literal {{value}}","meta":{"id":"text","name":"Text",\
  "enabled":true},"actions":["insertEnter"]}}}}}
  ]}]}]}]
  """.utf8)
  let document = try ConfigurationReader.parse(data)
  let workflow = document.configurations[0].groups[0].workflows[0]
  #expect(workflow.commands[0].id == "text")
  #expect(workflow.commands[0].isEnabled == true)
  guard case let .steps(steps) = workflow.executionSupport, steps.count == 1,
        case let .text(insertion) = steps[0]
  else {
    Issue.record("Expected a runnable literal text insertion")
    return
  }

  #expect(insertion.input == "literal {{value}}")
  #expect(insertion.mode == .instant)
  #expect(insertion.actions == [.insertEnter])
  #expect(document.file == nil)
}

@Test func `preserves legacy shortcut names without promoting triggers`() throws {
  let data = Data("""
  [{"id":"c","name":"Config","groups":[{"name":"Group","workflows":[{"id":"shortcut","name":"Shortcut","commands":[
    {"runShortcut":{"shortcutIdentifier":"A shortcut (with spaces)","meta":{"id":"run","name":"Run","enabled":true,\
  "variableName":"output"}}}
  ]}]}]}]
  """.utf8)
  let document = try ConfigurationReader.parse(data)
  var workflow = document.configurations[0].groups[0].workflows[0]
  guard case .unsupported = workflow.executionSupport, let command = workflow.commands.first?.editableRunShortcut
  else {
    Issue.record("Expected an editable, blocked Shortcut")
    return
  }

  #expect(command.shortcutIdentifier == "A shortcut (with spaces)")
  #expect(command.meta.variableName == "output")
  #expect(document.file == nil)

  workflow.keyboardActivation = .init(keyCode: 0, modifiers: [.control])
  workflow.applicationActivationBundleID = "com.example.fixture"
  var file = ConfigurationFile(configurations: document.configurations, requiresActivationReview: false)
  file.configurations[0].groups[0].workflows[0] = workflow
  #expect(file.activationReview().runnableWorkflows.isEmpty)
  #expect(file.keyboardActivations().isEmpty)
  #expect(file.applicationActivation() == nil)
}
