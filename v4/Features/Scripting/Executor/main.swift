import Foundation
import ScriptingFeature

guard let identifier = Bundle.main.bundleIdentifier, identifier.hasSuffix(".AppleScriptExecutor"),
      let team = Bundle.main.object(forInfoDictionaryKey: "SigningTeam") as? String,
      team.wholeMatch(of: /[A-Z0-9]{10}/) != nil
else { exit(1) }

let host = String(identifier.dropLast(".AppleScriptExecutor".count))
let delegate = AppleScript.XPCService(host: host, team: team)
let listener = NSXPCListener.service()
listener.delegate = delegate
withExtendedLifetime(delegate) { listener.resume() }
