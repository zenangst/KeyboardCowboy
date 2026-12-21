#if AUTOMATION_PROBE
  import AppKit

  @MainActor enum AutomationProbe {
    static func compare(_ connection: NSXPCConnection) async throws {
      defer { connection.invalidate() }
      #if !IDENTITY_ONLY
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        _ = try await NSWorkspace.shared.openApplication(
          at: URL(filePath: "/System/Library/CoreServices/System Events.app"), configuration: config,
        )
      #endif
      let local = report()
      print("Direct:", local)
      let remote: String = try await withCheckedThrowingContinuation { continuation in
        let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in
          continuation.resume(throwing: error)
        }
        guard let service = proxy as? ArithmeticProbe else {
          continuation.resume(throwing: CocoaError(.coderInvalidValue))
          return
        }

        service.checkAutomation { continuation.resume(returning: $0) }
      }
      print("Helper:", remote)
      guard local.hasPrefix("scriptIdentity=host identityError=false "),
            remote.hasPrefix("scriptIdentity=host identityError=false ")
      else {
        print("Integration blocked: script-visible current application differs")
        throw CocoaError(.executableLoad)
      }

      #if !IDENTITY_ONLY
        for (target, status) in [("com.apple.finder", 0), ("com.apple.Safari", -1743), ("com.apple.systemevents", 0)] {
          let outcome = "read=\(status) after=\(status)"
          guard local.contains("\(target): preflight=\(status) \(outcome)") ||
            local.contains("\(target): preflight=-1744 \(outcome)"),
            remote.contains("\(target): preflight=\(status) \(outcome)")
          else {
            print("Integration blocked: unexpected Automation result")
            throw CocoaError(.executableLoad)
          }
        }
      #endif
      print("Automation comparison complete")
    }

    static func report() -> String {
      var error: NSDictionary?
      let script = NSAppleScript(source: "return id of current application")
      let result = script?.executeAndReturnError(&error)
      let identity = result?.stringValue
      let host = "com.zenangst.keyboardcowboy.isolationprobe"
      let visible = switch identity {
      case host: "host"
      case host + ".arithmetic": "helper"
      case nil, "": "missing"
      case "????": "unknownCreatorCode"
      case "    ": "blankCreatorCode"
      case "missing value": "missingValue"
      case let id? where id == String(getpid()): "pid"
      case let id? where id.hasPrefix("com.apple.") || id.hasPrefix(host): id
      default: "other"
      }
      let summary = "scriptIdentity=\(visible) identityError=\(error != nil)"
      #if IDENTITY_ONLY
        return "\(summary) length=\(identity?.count ?? 0)"
      #else
        var fields = [summary]
        for id in ["com.apple.finder", "com.apple.Safari", "com.apple.systemevents"] {
          let target = NSAppleEventDescriptor(bundleIdentifier: id)
          let before = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false)
          let result = readVersion(target)
          let after = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false)
          fields.append("\(id): preflight=\(before) read=\(result) after=\(after)")
        }
        return fields.joined(separator: " ")
      #endif
    }

    /// AppleScript can resolve "version" locally without sending an event.
    private static func readVersion(_ target: NSAppleEventDescriptor) -> Int {
      let property = NSAppleEventDescriptor.record()
      property.setDescriptor(.init(typeCode: typeProperty), forKeyword: AEKeyword(keyAEDesiredClass))
      property.setDescriptor(.init(enumCode: OSType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
      property.setDescriptor(.init(typeCode: pVersion), forKeyword: AEKeyword(keyAEKeyData))
      property.setDescriptor(.null(), forKeyword: AEKeyword(keyAEContainer))
      guard let object = property.coerce(toDescriptorType: typeObjectSpecifier) else { return -1 }

      let event = NSAppleEventDescriptor(
        eventClass: kAECoreSuite, eventID: kAEGetData, targetDescriptor: target,
        returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID),
      )
      event.setParam(object, forKeyword: keyDirectObject)
      do {
        let reply = try event.sendEvent(options: [.waitForReply], timeout: 60)
        if let failure = reply.paramDescriptor(forKeyword: keyErrorNumber) { return Int(failure.int32Value) }
        return reply.paramDescriptor(forKeyword: keyDirectObject) == nil ? -1 : 0
      } catch { return (error as NSError).code }
    }
  }
#endif
