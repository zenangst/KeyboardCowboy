import Commands
import Configuration
import Foundation
@testable import ServiceApp
import Testing
import WorkflowRuntime

private func loadWorkflowFixture(_ filename: String) throws -> ConfigurationDocument.Workflow {
  let file = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appending(path: "Scripts/Fixtures/\(filename)")
  let document = try ConfigurationReader.load(from: file)
  return try #require(document.configurations.first?.groups.first?.workflows.first)
}

@Test func `shortcut workflow output uses V 3 formatting`() {
  #expect(ServiceWorkflowValues.shortcutOutput(name: "Probe", stdout: "\n🧪 result \n\n") == "Probe 🧪 result ")
  #expect(ServiceWorkflowValues.shortcutOutput(name: "Probe", stdout: "") == "Probe ")
  #expect(ServiceWorkflowValues.shortcutOutput(name: "Probe", stdout: nil) == "Probe")
}

@MainActor @Test(arguments: ["", "\r\ne\u{301} $SELECTED_TEXT $result\n "])
func `named output survives an intervening step without becoming a second template`(_ output: String) async throws {
  let text = Command.Text.Insertion(input: "$result")
  let request = WorkflowRuntime.Request<String>(workflowID: "fixture", origin: .manual, steps: [
    .init(metadata: .init(name: "Display", variableName: "result"), payload: "producer"),
    .init(metadata: .init(), payload: "intermediate"),
    .init(metadata: text.meta, payload: "consumer"),
    .init(metadata: .init(isEnabled: false), payload: "disabled"),
  ])
  let executor = WorkflowRuntime.Executor<String, [String]> { step, _, context in
    let result: String
    switch step.payload {
    case "producer": result = ServiceWorkflowValues.scriptOutput(step.metadata, output: output)
    case "intermediate": result = "unrelated"
    default:
      let resolved = try ServiceWorkflowValues.resolve(text, variables: context.variables)
      #expect(resolved.input.utf8.elementsEqual(output.utf8))
      result = ""
    }
    return .init(snapshot: context.snapshot + [step.payload], output: result)
  }
  let initial = WorkflowRuntime.Context<[String]>(snapshot: [], variables: ["SELECTED_TEXT": "not expanded"])
  let result = try await executor.run(request, from: initial, lane: .serial)
  #expect(result.context.snapshot == ["producer", "intermediate", "consumer"])
}

@Test @MainActor func `saved shortcut output reaches later text step`() async throws {
  let workflow = try loadWorkflowFixture("SavedShortcutOutputWorkflow.json")
  guard case let .steps(supported) = workflow.executionSupport, supported.count == 2,
        case let .shortcut(shortcut) = supported[0], case let .text(text) = supported[1]
  else {
    Issue.record("Expected a saved shortcut followed by Text")
    return
  }

  let request = WorkflowRuntime.Request<Bool>(workflowID: workflow.id, origin: .manual, steps: [
    .init(metadata: shortcut.meta, payload: true), .init(metadata: text.meta, payload: false),
  ])
  let executor = WorkflowRuntime.Executor<Bool, String> { step, _, context in
    if step.payload {
      return .init(snapshot: context.snapshot, output: ServiceWorkflowValues.shortcutOutput(
        name: shortcut.name, stdout: "🧪 $other\n",
      ))
    }

    let resolved = try ServiceWorkflowValues.resolve(text, variables: context.variables)
    return .init(snapshot: resolved.input, output: "")
  }
  let result = try await executor.run(
    request,
    from: .init(snapshot: "", variables: ["other": "not recursively expanded"]),
  )
  #expect(result.context.snapshot == "[Shortcut result: 🧪 $other]")
}

@Test @MainActor func `saved shortcut output reaches later open step`() async throws {
  let workflow = try loadWorkflowFixture("SavedShortcutOutputOpenWorkflow.json")
  guard case let .steps(supported) = workflow.executionSupport, supported.count == 2,
        case let .shortcut(shortcut) = supported[0], case let .open(open) = supported[1]
  else {
    Issue.record("Expected a saved shortcut followed by Open")
    return
  }

  let request = WorkflowRuntime.Request<Bool>(workflowID: workflow.id, origin: .manual, steps: [
    .init(metadata: shortcut.meta, payload: true), .init(metadata: open.meta, payload: false),
  ])
  let executor = WorkflowRuntime.Executor<Bool, URL?> { step, _, context in
    if step.payload {
      return .init(snapshot: context.snapshot, output: ServiceWorkflowValues.shortcutOutput(
        name: shortcut.name, stdout: "hello world\n",
      ))
    }

    let resolved = try ServiceWorkflowValues.resolve(open, variables: context.variables)
    #expect(resolved.output == "Open local URL")
    return .init(snapshot: resolved.url, output: resolved.output)
  }
  let result = try await executor.run(request, from: .init(snapshot: nil))
  let url = try #require(result.context.snapshot)
  #expect(url.host == "127.0.0.1")
  #expect(url.port == 8080)
  #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == [
    .init(name: "value", value: "Shortcut result: hello world"),
  ])
}

@Test func `saved open resolves local paths and uses the path when unnamed`() throws {
  let command = Command.Open(path: "$base/$file", meta: .init(name: ""))
  let result = try ServiceWorkflowValues.resolve(command, variables: ["base": "/tmp", "file": "a file.txt"])
  #expect(result.url.isFileURL && result.url.path == "/tmp/a file.txt")
  #expect(result.output == "/tmp/a file.txt")
}

@Test(arguments: [
  "custom:payload", "file://remote.example/tmp/file", "https:/missing-host", "relative/file", "https://example.com/\0",
  String(repeating: "/", count: 16385),
])
func `saved open rejects invalid resolved destinations`(_ value: String) {
  #expect(throws: ServiceWorkflowValues.Failure.invalidOpenDestination) {
    try ServiceWorkflowValues.resolve(Command.Open(path: "$value"), variables: ["value": value])
  }
}

@Test func `saved text expansion keeps modes actions and unknown placeholders`() throws {
  let text = Command.Text.Insertion(input: "$name / $names / $unknown / $name", mode: .paste, actions: [.insertEnter])
  let expanded = try ServiceWorkflowValues.resolve(text, variables: ["name": "one", "names": "many", "": "ignored"])
  #expect(expanded.input == "one / many / $unknown / one")
  #expect(expanded.mode == .paste && expanded.actions == [.insertEnter] && expanded.meta == text.meta)
  #expect(try ServiceWorkflowValues.resolve(text, variables: [:]) == text)
}

@Test(arguments: ["\r", "\n", "\u{85}", "\u{2028}", "\u{2029}"])
func `keyboard typing checks the expanded value before posting`(separator: String) throws {
  let template = Command.Text.Insertion(input: "$value", mode: .typing)
  #expect(template.permitsKeyboardInsertion)
  let resolved = try ServiceWorkflowValues.resolve(template, variables: ["value": "a\(separator)b"])
  #expect(!resolved.permitsKeyboardInsertion)
}

@Test func `saved text expansion enforces limits before insertion`() {
  let typing = Command.Text.Insertion(input: "$value", mode: .typing)
  let paste = Command.Text.Insertion(input: "$value$value", mode: .paste)
  #expect(throws: ServiceWorkflowValues.Failure.invalidText) {
    try ServiceWorkflowValues.resolve(typing, variables: ["value": String(repeating: "x", count: 257)])
  }
  #expect(throws: ServiceWorkflowValues.Failure.invalidText) {
    try ServiceWorkflowValues.resolve(paste, variables: ["value": String(repeating: "é", count: 4097)])
  }
  #expect(throws: ServiceWorkflowValues.Failure.invalidText) {
    try ServiceWorkflowValues.resolve(typing, variables: ["value": "a\0b"])
  }
}

@Test func `saved text uses captured selection and file path before runtime values`() throws {
  let template = Command.Text.Insertion(input: "$SELECTED_TEXT\n$FILEPATH\n$result")
  let variables = ServiceWorkflowValues.inputVariables(
    ["SELECTED_TEXT": "not the snapshot", "result": "from earlier step"],
    snapshot: ["SELECTED_TEXT": "selected $result", "FILEPATH": "/tmp/a file.txt"],
  )
  #expect(try ServiceWorkflowValues.resolve(template, variables: variables).input ==
    "selected $result\n/tmp/a file.txt\nfrom earlier step")
}

@Test func `repeated selection in an instant template is literal and does not submit`() throws {
  let template = Command.Text.Insertion(input: "$SELECTED_TEXT_Suffix\n$SELECTED_TEXT()")
  let resolved = try ServiceWorkflowValues.resolve(
    template,
    variables: ["SELECTED_TEXT": "A$other", "other": "expanded"],
  )
  #expect(resolved.input == "A$other_Suffix\nA$other()")
  #expect(resolved.mode == .instant && resolved.actions.isEmpty)
}

@Test func `folder document uses selected file or omits file variables`() {
  let references: Set<Command.ContextVariable> = [.filePath, .filename, .currentWorkingDirectory]
  let folder = "file:///tmp/folder/"
  let selected = ServiceWorkflowContext.documentVariables(folder, references: references) {
    URL(string: "file:///tmp/folder/a%20file.png")
  }
  #expect(selected == [
    "FILEPATH": "/tmp/folder/a file.png",
    "FILENAME": "a file",
    "CURRENT_WORKING_DIRECTORY": "/tmp/folder",
  ])
  let missing = ServiceWorkflowContext.documentVariables(folder, references: references) { nil }
  #expect(missing == ["CURRENT_WORKING_DIRECTORY": "/tmp/folder"])
}

@Test func `focused document path accepts only local files`() {
  func capture(_ value: String) -> [String: String] {
    ServiceWorkflowContext.documentVariables(value, references: [.filePath])
  }
  #expect(capture("file:///tmp/a%20file.txt") == ["FILEPATH": "/tmp/a file.txt"])
  #expect(capture("/tmp/a file.txt") == ["FILEPATH": "/tmp/a file.txt"])
  #expect(capture("file://other.example/tmp/file").isEmpty)
  #expect(capture("https://example.com/document").isEmpty)
  #expect(capture("relative/file").isEmpty)
}

@Test func `saved document variables use the longest name and decode file components`() throws {
  let template = Command.Text
    .Insertion(input: "$FILE | $FILENAME | $EXTENSION | $DIRECTORY | $CURRENT_WORKING_DIRECTORY")
  let requested = Command.ContextVariable.referenced(in: template.input)
  #expect(requested == [.file, .filename, .fileExtension, .directory, .currentWorkingDirectory])
  #expect(Command.ContextVariable.referenced(in: "$FILEPATH and $FILENAME") == [.filePath, .filename])
  let variables = ServiceWorkflowContext.documentVariables("file:///tmp/folder/a%20file.tar.gz", references: requested)
  let text = try ServiceWorkflowValues.resolve(template, variables: variables)
  #expect(text.input == "a file.tar.gz | a file.tar | gz | /tmp/folder | /tmp/folder")
}

@Test func `working directory distinguishes directories from extensionless files`() {
  func capture(_ path: String) -> [String: String] {
    ServiceWorkflowContext.documentVariables(path, references: [.currentWorkingDirectory, .fileExtension])
  }
  #expect(capture("file:///tmp/smoke/") == ["CURRENT_WORKING_DIRECTORY": "/tmp/smoke"])
  #expect(capture("file:///tmp/smoke/Makefile") == ["CURRENT_WORKING_DIRECTORY": "/tmp/smoke", "EXTENSION": ""])
}

@Test func `unavailable document variables stay literal in text and fail in open`() throws {
  let variables = ["FILE": "a runtime value"]
  let text = try ServiceWorkflowValues.resolve(Command.Text.Insertion(input: "$FILENAME"), variables: variables)
  #expect(text.input == "$FILENAME")
  let open = Command.Open(path: "https://example.com/?ext=$EXTENSION")
  #expect(throws: ServiceWorkflowValues.Failure.invalidOpenDestination) {
    try ServiceWorkflowValues.resolve(open, variables: variables)
  }
  let resolved = try ServiceWorkflowValues.resolve(open, variables: ["EXTENSION": ""])
  #expect(resolved.url.absoluteString == "https://example.com/?ext=")
}

@Test func `saved open fails when its requested file path is unavailable`() throws {
  let command = Command.Open(path: "https://example.com/?document=$FILEPATH")
  #expect(throws: ServiceWorkflowValues.Failure.invalidOpenDestination) {
    try ServiceWorkflowValues.resolve(command, variables: [:])
  }
  let result = try ServiceWorkflowValues.resolve(Command.Open(path: "$FILEPATH"), variables: [
    "FILEPATH": "/tmp/a file.txt",
  ])
  #expect(result.url.isFileURL && result.url.path == "/tmp/a file.txt")
}

@Test func `shell references require a complete identifier without changing legacy text expansion`() throws {
  let snapshot = ["FILEPATH": "/private", "FILE": "secret", "PASTEBOARD": "clipboard", "SELECTED_TEXT": "selection"]
  let source = "$FILEPATH_SUFFIX $FILE2 $PASTEBOARDcopy $SELECTED_TEXT_EXTRA"
  #expect(ServiceWorkflowContext.shellEnvironment(snapshot, source: source).isEmpty)
  #expect(ServiceWorkflowContext.shellEnvironment(snapshot, source: source + " \"$FILE.txt\"") == ["FILE": "secret"])

  let template = Command.Text.Insertion(input: "$FILEPATH_SUFFIX")
  #expect(try ServiceWorkflowValues.resolve(template, variables: snapshot).input == "/private_SUFFIX")
}

@Test func `shell environment exports only variables referenced by that command`() {
  let snapshot = [
    "SELECTED_TEXT": "private selection",
    "PASTEBOARD": "clipboard",
    "FILE": "private file",
    "FILEPATH": "/sample",
    "CUSTOM_OUTPUT": "not a context variable",
  ]

  #expect(ServiceWorkflowContext.shellEnvironment(
    snapshot, source: "printf '%s' \"$PASTEBOARD:$FILEPATH:$CUSTOM_OUTPUT\"",
  ) == ["PASTEBOARD": "clipboard", "FILEPATH": "/sample"])
  #expect(ServiceWorkflowContext.shellEnvironment(
    snapshot, source: #"printf '%s' '$FILEPATH' \$PASTEBOARD "\$SELECTED_TEXT" "$FILE""#,
  ) == ["FILE": "private file"])
  #expect(ServiceWorkflowContext.shellEnvironment(
    snapshot, source: "cat <<'EOF'\n$FILEPATH\nEOF\ncat <<EOF\n'$FILE'\nEOF",
  ) == ["FILE": "private file"])
  #expect(ServiceWorkflowContext.shellEnvironment(
    snapshot, source: "printf '%s' $FILE\\\nPATH_SUFFIX \"$FILE\\\nPATH\"",
  ) == ["FILEPATH": "/sample"])
}

@Test @MainActor func `pasteboard is read once only when requested and does not need A focused app`() async throws {
  var reads = 0
  let read = {
    reads += 1
    return "clipboard $result"
  }
  let unused = try await ServiceWorkflowContext.capture([], in: nil, readPasteboard: read)
  #expect(unused.isEmpty && reads == 0)

  let text = Command.Text.Insertion(input: "$PASTEBOARD / $PASTEBOARD")
  let references = Command.ContextVariable.referenced(in: text.input)
  #expect(references == [.pasteboard])
  let snapshot = try await ServiceWorkflowContext.capture(references, in: nil, readPasteboard: read)
  let variables = ServiceWorkflowValues.inputVariables(
    ["PASTEBOARD": "runtime", "result": "expanded"],
    snapshot: snapshot,
  )
  #expect(try ServiceWorkflowValues.resolve(text, variables: variables)
    .input == "clipboard $result / clipboard $result")
  #expect(reads == 1)
}

@Test @MainActor func `saved open uses clipboard URL but rejects missing clipboard text`() async throws {
  let open = Command.Open(path: "$PASTEBOARD")
  let snapshot = try await ServiceWorkflowContext.capture([.pasteboard], in: nil) { "file:///tmp/a%20file.txt" }
  #expect(try ServiceWorkflowValues.resolve(open, variables: snapshot).url.path == "/tmp/a file.txt")

  let missing = try await ServiceWorkflowContext.capture([.pasteboard], in: nil) { nil }
  let text = Command.Text.Insertion(input: "$PASTEBOARD")
  #expect(try ServiceWorkflowValues.resolve(text, variables: missing).input == "$PASTEBOARD")
  #expect(throws: ServiceWorkflowValues.Failure.invalidOpenDestination) {
    try ServiceWorkflowValues.resolve(Command.Open(path: "https://example.com/?q=$PASTEBOARD"), variables: missing)
  }
}
