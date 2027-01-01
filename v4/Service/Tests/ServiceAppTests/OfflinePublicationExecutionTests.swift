import AppKit
import Carbon
import Commands
@testable import Configuration
import CryptoKit
import Foundation
import KeyCodeSystem
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct OfflinePublicationExecutionTests {
  enum Lane: String, CaseIterable {
    case daily, fresh

    var snapshot: String? { ProcessInfo.processInfo.environment["KC_OFFLINE_\(rawValue.uppercased())"] }
    var report: String? { ProcessInfo.processInfo.environment["KC_OFFLINE_\(rawValue.uppercased())_REPORT"] }
    var retained: Int { self == .daily ? 1379 : 1376 }

    func load() throws -> ConfigurationDocument {
      try ConfigurationReader.load(from: URL(filePath: #require(snapshot)))
    }
  }

  @Test(.enabled(if: Lane.allCases.allSatisfy { $0.snapshot != nil && $0.report != nil }))
  func `exact publications gate and compare every retained and withheld workflow`() async throws {
    let daily = try await measure(.daily)
    let fresh = try await measure(.fresh)
    let shared = Set(daily.keys).intersection(fresh.keys)
    let sameOutcome = shared.filter { daily[$0]?.outcome == fresh[$0]?.outcome }
    let same = sameOutcome.filter { daily[$0]?.actions == fresh[$0]?.actions }
    #expect(!shared.isEmpty && !same.isEmpty)
    print("Offline comparison:", "shared", shared.count, "same outcome and action order", same.count,
          "different outcome", shared.count - sameOutcome.count, "different action order only",
          sameOutcome.count - same.count)
    let transitions = Dictionary(grouping: shared.subtracting(sameOutcome)) {
      "\(daily[$0]?.outcome ?? "missing") -> \(fresh[$0]?.outcome ?? "missing")"
    }
    print("Offline outcome transitions (daily -> fresh):", transitions.mapValues(\.count).sorted { $0.key < $1.key })
  }

  private func measure(_ lane: Lane) async throws -> [String: Admission] {
    let pending = try lane.load()
    let file = try #require(pending.file)
    try #require(file.schemaVersion == ConfigurationFile.nativeVersion && file.requiresActivationReview)
    let rows = file.configurations.flatMap(\.groups).flatMap(\.workflows)
    let retained = Set(rows.map(\.id))
    #expect(retained.count == lane.retained && rows.count == retained.count)
    let report = try JSONDecoder().decode(
      ConfigurationWriter.NativePublication.Report.self, from: Data(contentsOf: URL(filePath: #require(lane.report))),
    )
    try #require(report.candidateSHA256 == Data(SHA256.hash(data: pending.source)))
    let withheld = Set(report.workflows.filter(\.withheld).map(\.workflowID))
    #expect(withheld.count == 77 && retained.isDisjoint(with: withheld))
    #expect(rows.flatMap(\.commands).allSatisfy {
      if case .runWorkflow = $0.content { return false }
      return true
    })

    let probe = ManualProbe()
    let runner = probe.runner()
    defer { runner.stop() }
    runner.loadConfiguration(pending)
    for id in retained.union(withheld).sorted() {
      await #expect(throws: ServiceIPC.Failure.activationReviewRequired) { try await runner.run(id) }
    }
    #expect(probe.actions.isEmpty)
    let reviewed = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    runner.loadConfiguration(reviewed)
    for id in withheld.sorted() {
      await #expect(throws: ServiceIPC.Failure.workflowNotFound) { try await runner.run(id) }
    }
    #expect(probe.actions.isEmpty)
    return await probe.measureReviewed(runner, rows: rows, lane: lane)
  }

  @Test(.enabled(if: Lane.allCases.allSatisfy { $0.snapshot != nil }), arguments: Lane.allCases)
  func `exact publications retain destinations without substituting an app`(lane: Lane) async throws {
    let pending = try lane.load()
    let reviewed = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let file = try #require(reviewed.file)
    let id = "DA8A39CB-09E3-4E26-BD7F-DC1AA16DF30D"
    let row = try #require(file.workflowForRun(id).commands.first)
    guard case let .application(command) = row.content else {
      Issue.record("Missing saved Finder Open")
      return
    }

    let destination = command.application
    #expect(destination.bundleIdentifier == "com.apple.finder")
    #expect(destination.path == "/System/Library/CoreServices/Finder.app")
    let exact = Self.registration(destination.bundleIdentifier, path: destination.path)
    let moved = Self.registration(destination.bundleIdentifier, path: "/Fixtures/Wrong/Finder.app")
    var registrations: [GuardedApplicationLaunch.Registration] = []
    var opened: [Command.Application] = []
    var destinations: [URL] = []
    let host = Self.host { _ in registrations }
    let runner = ServiceRunner(
      frontmostApplication: { nil }, hasAccessibility: { true }, canPost: { true },
      runApplication: { _, _, _ in Issue.record("Unexpected bundle-only route"); return false },
      modeHost: host, openSavedDestination: { url, bundle in
        #expect(bundle == nil)
        destinations.append(url)
        return true
      },
      openSavedApplication: { opened.append($0); return true },
      openEditor: { Issue.record("Unexpected editor route") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(reviewed)
    for rejected in [[], [moved], [exact, moved]] {
      registrations = rejected
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run(id) }
    }
    #expect(opened.isEmpty)
    registrations = [exact]
    #expect(try await runner.run(id) == .succeeded)
    #expect(opened == [command])
    let openID = "31E89AB7-44DD-4DE5-B730-12C26EC04416"
    let open = try #require(file.workflowForRun(openID).commands.first)
    guard case let .open(saved) = open.content else {
      Issue.record("Missing saved URL")
      return
    }

    let url = try #require(URL(string: saved.path))
    #expect(try await runner.run(openID) == .succeeded)
    #expect(destinations == [url])
  }

  @Test(.enabled(if: Lane.allCases.allSatisfy { $0.snapshot != nil }), arguments: Lane.allCases)
  func `exact keyboard script subjects do not run without receipts`(lane: Lane) async throws {
    let pending = try lane.load()
    let reviewed = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let file = try #require(reviewed.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let routes = file.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    let fnFlags = CGEventFlags.maskSecondaryFn.union(.maskNonCoalesced).rawValue
    let directions = [
      ("8F671713-21CB-4A69-9E71-D51FC75B613F", kVK_ANSI_H),
      ("5D478388-9096-424A-BC39-94358A4A807D", kVK_ANSI_J),
      ("41AA81C4-223B-45BB-8D68-2DF69CDA7007", kVK_ANSI_K),
      ("F0C41F47-4C8E-46DB-AA44-ED274E94E06E", kVK_ANSI_L),
    ]
    let probe = ManualProbe()
    let runner = probe.runner()
    defer { runner.stop() }
    runner.loadConfiguration(reviewed)
    for (id, code) in directions {
      let workflow = try file.workflowForRun(id)
      let row = try #require(workflow.commands.first)
      guard case let .script(script) = row.content else {
        Issue.record("Missing directional script")
        continue
      }

      #expect(row.isEffectivelyEnabled && workflow.commands.count == 1)
      #expect(script.shellExecution == (lane == .daily ? .executable : .shell))
      #expect((workflow.importedKeyboardRoute != nil) == (lane == .daily))
      #expect(routes[id]?.keys.map(\.code) == [UInt16(code)])
      #expect(routes[id]?.keys.map(\.flags) == [fnFlags])
      if lane == .daily {
        let guards = routes[id]?.guardedPrecedingKeys ?? []
        #expect(guards.contains { $0.code == UInt16(kVK_ANSI_W) && $0.flags == fnFlags })
      }
      await #expect(throws: ServiceIPC.Failure.self) {
        try await runner.run(id, origin: .keyboardTrigger(processIdentifier: probe.app.processIdentifier))
      }
    }
    let search = "F24831F3-5051-47D8-AD39-A89F499E0E74"
    let commands = try file.workflowForRun(search).commands
    #expect(commands.map(\.kind) == ["scriptCommand", "keyboardSequence", "scriptCommand"])
    await #expect(throws: ServiceIPC.Failure.self) {
      try await runner.run(search, origin: .keyboardTrigger(processIdentifier: probe.app.processIdentifier))
    }
    #expect(probe.actions.isEmpty)
  }

  private static func host(
    registrations: @escaping (String) -> [GuardedApplicationLaunch.Registration],
  ) -> ModeLaunchHost {
    var host = ModeLaunchHost.installedFixture("org.example.NotInstalled", path: "/Fixtures/Unused.app")
    host.registrations = registrations
    host.running = { _ in [] }
    host.tap = { _, _, _ in Issue.record("Unexpected live tap") }
    host.open = { _, _, _ in Issue.record("Unexpected launch"); return nil }
    return host
  }

  private static func registration(_ id: String, path: String) -> GuardedApplicationLaunch.Registration {
    let url = URL(filePath: path, directoryHint: .isDirectory)
    return .init(url: url, info: ["CFBundleIdentifier": id], executable: url.appending(path: "Contents/MacOS/Finder"))
  }

  private struct Admission {
    let outcome: String
    let actions: [String]
  }

  @MainActor private final class ManualProbe {
    let app = RepeatTestApplication()
    var actions: [ServiceRunner.Action] = []

    func runner() -> ServiceRunner {
      ServiceRunner(
        frontmostApplication: { [app] in app }, hasAccessibility: { true }, canPost: { true },
        presentNotification: { _, _ in true }, appleScriptConsent: { false },
        makeScriptDispatcher: { .init(routes: MixedScriptTests.fakeRoutes()) },
        captureContext: { _, _ in [:] }, secureInput: { false },
        modeHost: OfflinePublicationExecutionTests.host { _ in [] },
        recordAction: { [weak self] in self?.actions.append($0) },
        openEditor: { Issue.record("Unexpected editor route") },
      )
    }

    func measureReviewed(
      _ runner: ServiceRunner, rows: [ConfigurationDocument.Workflow], lane: Lane,
    ) async -> [String: Admission] {
      var counts: [String: Int] = [:]
      var recorded: [String: Int] = [:]
      var admissions: [String: Admission] = [:]
      for row in rows.sorted(by: { $0.id < $1.id }) {
        actions.removeAll()
        runner.repeatHistory.clear()
        let outcome: String
        do {
          outcome = try await String(describing: runner.run(row.id))
        } catch {
          #expect(actions.isEmpty, "A failed workflow reached the recorder")
          outcome = String(describing: error)
        }
        counts[outcome, default: 0] += 1
        admissions[row.id] = .init(outcome: outcome, actions: actions.map(\.diagnosticName))
        for action in actions {
          #expect(!action.usesAppleScript, "AppleScript was denied by the fixture")
          switch action {
          case .literalInlineShell, .inlineJXA, .keyboardShortcut:
            Issue.record("A review-bound action reached the recorder without a receipt")
          default: break
          }
          recorded[action.diagnosticName, default: 0] += 1
        }
      }
      #expect(counts["succeeded", default: 0] > 0)
      #expect(counts["unsupportedWorkflow", default: 0] > 0)
      print("Offline \(lane.rawValue) manual outcomes:", counts.sorted { $0.key < $1.key })
      print("Offline \(lane.rawValue) recorded actions:", recorded.sorted { $0.key < $1.key })
      return admissions
    }
  }
}
