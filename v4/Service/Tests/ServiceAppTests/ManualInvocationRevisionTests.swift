import Commands
@testable import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct ManualInvocationRevisionTests {
  enum Change: CaseIterable {
    case edit, revoke, missing, bytesOnly
  }

  @Test(arguments: ["open", "parent", "repeat"], Change.allCases)
  func `manual opt-in requires the exact saved revision before the watcher reloads`(
    id: String, change: Change,
  ) async throws {
    let fixture = try await Fixture()
    defer { fixture.remove() }
    var opened: [String] = []
    let runner = ServiceRunner(frontmostApplication: { nil }, openSavedDestination: { url, _ in
      opened.append(url.lastPathComponent)
      return true
    }, openEditor: { Issue.record("Unexpected editor launch") })
    defer { runner.stop() }
    runner.loadConfiguration(fixture.document, at: fixture.location.url)
    if id == "repeat" {
      #expect(try await runner.run("open", cliLocation: fixture.location) == .succeeded)
    }
    #expect(try await runner.run(id, cliLocation: fixture.location) == .succeeded)
    opened.removeAll()

    let oldRevision = runner.configurationRevision
    try fixture.change(change)
    await #expect(throws: ServiceIPC.Failure.staleConfiguration) {
      try await runner.run(id, cliLocation: fixture.location)
    }
    #expect(opened.isEmpty)
    #expect(runner.configurationRevision == oldRevision)
    #expect(runner.configuration?.source == fixture.document.source)
  }

  @Test(arguments: [false, true])
  func `a manual run uses the watcher path and requires a disk-backed snapshot`(useDefault: Bool) async throws {
    let fixture = try await Fixture(useDefault: useDefault)
    defer { fixture.remove() }
    let watchedLocation = if useDefault {
      fixture.location
    } else {
      try fixture.linkedOverride()
    }
    let decoy = try ConfigurationLocation.resolve(in: ["--configuration", fixture.root.appending(path: "decoy").path])
    try fixture.document.source.write(to: decoy.url, options: .atomic)
    let app = RepeatTestApplication()
    var opened = 0
    let runner = ServiceRunner(frontmostApplication: { app }, openSavedDestination: { _, _ in
      opened += 1
      return true
    }, openEditor: { Issue.record("Unexpected editor launch") })
    defer { runner.stop() }
    runner.loadConfiguration(fixture.document)
    await #expect(throws: ServiceIPC.Failure.staleConfiguration) {
      try await runner.run("open", cliLocation: fixture.location)
    }
    try runner.loadConfiguration(ConfigurationReader.load(from: watchedLocation.url), at: watchedLocation.url)
    #expect(try await runner.run("open", cliLocation: watchedLocation) == .succeeded)

    try fixture.change(.revoke)
    await #expect(throws: ServiceIPC.Failure.staleConfiguration) {
      try await runner.run("open", cliLocation: decoy)
    }
    #expect(opened == 1)
    #expect(try await runner.run("open", origin: .keyboardTrigger(processIdentifier: app.processIdentifier)) ==
      .succeeded)
    #expect(opened == 2)

    try runner.loadConfiguration(ConfigurationReader.load(from: watchedLocation.url), at: watchedLocation.url)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("open", cliLocation: fixture.location)
    }
    #expect(opened == 2)
  }

  @Test func `revocation during replay context capture prevents dispatch`() async throws {
    let fixture = try await Fixture(path: "$PASTEBOARD")
    defer { fixture.remove() }
    let (captures, started) = AsyncStream<Void>.makeStream()
    let (released, resume) = AsyncStream<Void>.makeStream()
    var capturesCount = 0
    var opened = 0
    let runner = ServiceRunner(frontmostApplication: { nil }, captureContext: { _, _ in
      capturesCount += 1
      if capturesCount == 2 {
        started.yield()
        for await _ in released { break }
      }
      return ["PASTEBOARD": "https://example.invalid/fixture"]
    }, openSavedDestination: { _, _ in
      opened += 1
      return true
    }, openEditor: { Issue.record("Unexpected editor launch") })
    defer { runner.stop(); resume.finish() }
    runner.loadConfiguration(fixture.document, at: fixture.location.url)
    #expect(try await runner.run("open", cliLocation: fixture.location) == .succeeded)
    let replay = Task {
      defer { started.finish() }
      return try await runner.run("repeat", cliLocation: fixture.location)
    }
    var capture = captures.makeAsyncIterator()
    try #require(await capture.next() != nil)
    try fixture.change(.revoke)
    resume.finish()

    await #expect(throws: ServiceIPC.Failure.staleConfiguration) { try await replay.value }
    #expect(opened == 1)
  }
}

extension ManualInvocationRevisionTests {
  @Test(arguments: [false, true], [false, true])
  func `saved app Open rechecks a suspended focus before raise or activation`(
    revoke: Bool, duringActivation: Bool,
  ) async throws {
    let fixture = try await Fixture()
    defer { fixture.remove() }
    let revision = ServiceRunner.SavedFileRevision(url: fixture.location.url, source: fixture.document.source)
    let (reads, started) = AsyncStream<Void>.makeStream()
    let (released, resume) = AsyncStream<Void>.makeStream()
    defer { resume.finish() }
    var effects: [String] = []
    var attempts = 0
    let run = Task {
      defer { started.finish() }
      try revision.validate()
      func suspend() async {
        started.yield()
        for await _ in released { break }
      }
      return try await ApplicationSpaceOpen.perform(focus: {
        try await ApplicationSpaceOpen.finishFocus(beforeSubmitting: { try revision.validate() }, submit: { check in
          attempts += 1
          if !duringActivation { await suspend() }
          try check?()
          effects.append("raise")
          if duringActivation { await suspend() }
          try check?()
          effects.append("activate")
          return true
        }, isCurrent: { true })
      }, fallbackAuthorized: true, fallback: {
        Issue.record("Unexpected application Open fallback")
        return true
      })
    }
    var read = reads.makeAsyncIterator()
    try #require(await read.next() != nil)
    if revoke { try fixture.change(.revoke) }
    resume.finish()

    if revoke {
      await #expect(throws: ServiceIPC.Failure.staleConfiguration) { try await run.value }
      #expect(effects == (duringActivation ? ["raise"] : []))
    } else {
      #expect(try await run.value)
      #expect(effects == ["raise", "activate"])
    }
    #expect(attempts == 1)
  }
}

extension ManualInvocationRevisionTests {
  @Test(arguments: [nil, Change.revoke, .edit] as [Change?], [false, true])
  func `moving a window checks the opted-in revision before submitting and refocusing`(
    _ change: Change?, duringMove: Bool,
  ) async throws {
    let fixture = try await Fixture()
    defer { fixture.remove() }
    let revision = ServiceRunner.SavedFileRevision(url: fixture.location.url, source: fixture.document.source)
    let (reads, started) = AsyncStream<Void>.makeStream()
    let (released, resume) = AsyncStream<Void>.makeStream()
    defer { resume.finish() }
    var moved: [UInt32] = []
    var focused: [UInt32] = []
    let run = Task {
      defer { started.finish() }
      try revision.validate()
      func suspend() async {
        started.yield()
        for await _ in released { break }
      }
      return try await ServiceRunner.Dispatcher.moveWindowToDesktop(validate: { try revision.validate() }, focused: {
        if !duringMove { await suspend() }
        return .init(id: 42, pid: 123, launchDate: .distantPast)
      }, move: {
        moved.append($0.id)
        if duringMove { await suspend() }
        return true
      }, focus: {
        focused.append($0.id)
        return true
      })
    }
    var read = reads.makeAsyncIterator()
    try #require(await read.next() != nil)
    if let change { try fixture.change(change) }
    resume.finish()

    if change == nil {
      #expect(try await run.value)
      #expect(moved == [42])
      #expect(focused == [42])
    } else {
      await #expect(throws: ServiceIPC.Failure.staleConfiguration) { try await run.value }
      #expect(moved == (duringMove ? [42] : []))
      #expect(focused.isEmpty)
    }
  }

  @Test(arguments: [false, true])
  func `previous window does not start a focus after revocation during sampling`(revoke: Bool) async throws {
    let fixture = try await Fixture()
    defer { fixture.remove() }
    let app = RepeatTestApplication()
    let old = WindowFocusTarget(id: 42, pid: app.processIdentifier, launchDate: app.launchDate)
    let (samples, started) = AsyncStream<Void>.makeStream()
    let (released, resume) = AsyncStream<Void>.makeStream()
    defer { resume.finish() }
    var samplesRead = 0
    let history = PreviousWindowFocus(frontmostApplication: { app }, readFocused: { _ in
      samplesRead += 1
      guard samplesRead > 1 else { return old }

      started.yield()
      for await _ in released { break }
      return old.replacingWindow(with: 43)
    })
    try await history.captureOutgoingWindow(from: .init(application: app), validate: {})
    let revision = ServiceRunner.SavedFileRevision(url: fixture.location.url, source: fixture.document.source)
    var focused: [WindowFocusTarget] = []
    let toggle = Task {
      defer { started.finish() }
      return try await history.switchToPrevious(beforeFocus: { try revision.validate() }, focus: {
        focused.append($0)
        return true
      })
    }
    var sample = samples.makeAsyncIterator()
    try #require(await sample.next() != nil)
    if revoke { try fixture.change(.revoke) }
    resume.finish()
    if revoke {
      await #expect(throws: ServiceIPC.Failure.staleConfiguration) { try await toggle.value }
    } else {
      #expect(try await toggle.value)
    }
    #expect(focused == (revoke ? [] : [old]))
  }
}

extension ManualInvocationRevisionTests {
  @Test func `a queued nested effect does not dispatch after revocation`() async throws {
    let fixture = try await Fixture()
    defer { fixture.remove() }
    let (effects, started) = AsyncStream<Void>.makeStream()
    let (released, resume) = AsyncStream<Void>.makeStream()
    var opened: [String] = []
    let runner = ServiceRunner(frontmostApplication: { nil }, openSavedDestination: { url, _ in
      opened.append(url.lastPathComponent)
      if url.lastPathComponent == "first" {
        started.yield()
        for await _ in released { break }
      }
      return true
    }, openEditor: { Issue.record("Unexpected editor launch") })
    defer { runner.stop(); resume.finish() }
    runner.loadConfiguration(fixture.document, at: fixture.location.url)
    let run = Task {
      defer { started.finish() }
      return try await runner.run("parent", cliLocation: fixture.location)
    }
    var effect = effects.makeAsyncIterator()
    try #require(await effect.next() != nil)
    try fixture.change(.revoke)
    resume.finish()

    await #expect(throws: ServiceIPC.Failure.staleConfiguration) { try await run.value }
    #expect(opened == ["first"])
  }

  private struct Fixture {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let location: ConfigurationLocation
    let document: ConfigurationDocument

    init(path: String = "https://example.invalid/child", useDefault: Bool = false) async throws {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      let arguments = useDefault ? [] : ["--configuration", root.appending(path: "override.json").path]
      location = try ConfigurationLocation.resolve(in: arguments, homeDirectory: root)
      try location.prepareForObservation()
      let url = location.url
      let source = try Self.source(path: path)
      try source.source.write(to: url, options: .atomic)
      let edit = try await ConfigurationWriter.prepareManualInvocationOptIn(in: source, workflow: Self.address)
      try edit.document.source.write(to: url, options: .atomic)
      document = try ConfigurationReader.load(from: url)
    }

    func change(_ change: Change) throws {
      switch change {
      case .edit, .revoke:
        var file = try #require(document.file)
        try file.editWorkflow(at: Self.address) {
          if change == .edit {
            $0.name = "Edited after consent"
          } else {
            $0.manualInvocationReviewDigest = nil
          }
        }
        try file.encoded().write(to: location.url, options: .atomic)
      case .missing:
        try FileManager.default.removeItem(at: location.url)
      case .bytesOnly:
        try (document.source + Data(" ".utf8)).write(to: location.url, options: .atomic)
      }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func linkedOverride() throws -> ConfigurationLocation {
      let link = root.appending(path: "linked.json")
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: location.url)
      return try ConfigurationLocation.resolve(in: ["--configuration", link.path])
    }

    private static let address = ConfigurationWriter.WorkflowAddress(
      configurationID: "config", groupID: "group", workflowID: "open",
    )

    private static func source(path: String) throws -> ConfigurationDocument {
      var opening = ConfigurationDocument.Workflow(id: "open", name: "Open", isEnabled: true, commands: [
        open("child", path: path),
      ])
      opening.requiresTriggerForRun = true
      opening.keyboardActivation = .init(keyCode: 1, modifiers: [.control])
      let parent = ConfigurationDocument.Workflow(id: "parent", name: "Parent", isEnabled: true, commands: [
        open("first", path: "https://example.invalid/first"),
        call("middle"),
      ])
      let middle = ConfigurationDocument.Workflow(id: "middle", name: "Middle", isEnabled: true, commands: [
        call("open"),
      ])
      let repeatRow = ConfigurationDocument.Workflow(id: "repeat", name: "Repeat", isEnabled: true, commands: [
        .init(id: "again", name: "Repeat", isEnabled: true, kind: nil,
              content: .repeatLastWorkflow(.init(id: "again", name: "Repeat"))),
      ])
      var file = ConfigurationFile(configurations: [
        .init(id: "config", name: "Fixture", groups: [
          .init(id: "group", name: "Group", symbol: "", color: "", isEnabled: true,
                workflows: [opening, parent, middle, repeatRow]),
        ]),
      ], requiresActivationReview: false)
      file.schemaVersion = ConfigurationFile.nativeVersion
      return try ConfigurationReader.parse(file.encoded())
    }

    private static func open(_ id: String, path: String) -> ConfigurationDocument.CommandRow {
      .init(id: id, name: id, isEnabled: true, kind: nil, content: .open(.init(path: path, meta: .init(id: id))))
    }

    private static func call(_ id: String) -> ConfigurationDocument.CommandRow {
      .init(id: "call-\(id)", name: "Call \(id)", isEnabled: true, kind: nil,
            content: .runWorkflow(.init(workflowID: id, meta: .init(id: "call-\(id)"))))
    }
  }
}
