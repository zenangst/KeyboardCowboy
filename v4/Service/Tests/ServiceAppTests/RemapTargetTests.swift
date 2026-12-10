import AppKit
import Carbon
@testable import ServiceApp
import Testing

@MainActor
struct RemapTargetTests {
  @Test(.enabled(if: !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty))
  func `running Finder survives production conversion and PID lookup`() throws {
    let finder = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
    let target = try #require(ModifierRemapRuntime.target(for: finder))
    let lookup = NSRunningApplication(processIdentifier: finder.processIdentifier)
    #expect(ModifierRemapRuntime.target(for: lookup) == target)
    #expect(try ModifierRemapRuntime.matchesTarget(target, application: lookup))
    #expect(ModifierRemapRuntime.tabEventTarget(frontmost: target, eventPID: Int64(finder.processIdentifier)) == target)
  }

  @Test(arguments: [nil, Date.distantPast] as [Date?])
  func `conversion rejects exited processes and distinguishes PID reuse`(date: Date?) throws {
    let original = Application()
    original.date = date
    let target = try #require(ModifierRemapRuntime.target(for: original))
    #expect(ModifierRemapRuntime.target(for: original) == target)
    #expect(try ModifierRemapRuntime.matchesTarget(target, application: original))
    original.exited = true
    #expect(ModifierRemapRuntime.target(for: original) == nil)
    #expect(try !ModifierRemapRuntime.matchesTarget(target, application: original))
    let replacement = Application()
    replacement.date = date?.addingTimeInterval(1)
    let other = try #require(ModifierRemapRuntime.target(for: replacement))
    #expect(other.pid == target.pid)
    #expect(other != target)
    #expect(try !ModifierRemapRuntime.matchesTarget(target, application: replacement))
  }

  private final class Application: NSRunningApplication, @unchecked Sendable {
    var exited = false
    var date: Date?
    var pid: pid_t = 42
    override var processIdentifier: pid_t { pid }
    override var isTerminated: Bool { exited }
    override var launchDate: Date? { date }
    override func isEqual(_ object: Any?) -> Bool { self === object as AnyObject? }
  }
}
