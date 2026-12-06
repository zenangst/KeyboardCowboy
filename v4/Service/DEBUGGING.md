# Debugging the v4 Service

[Service setup](README.md) · [CLI reference](CLI.md) · [Smoke-test recipes](SMOKE_TESTS.md)

## Debug signing

`v4/Scripts/build-app.sh` signs the bundled Editor and `kc` before the outer app.
`CONFIGURATION` defaults to `debug`. An explicit `SIGNING_IDENTITY` takes
precedence. Otherwise Debug uses the checkout's local identity if set;
other builds, and Debug without a configured identity, default to ad hoc
signing (`-`).

To keep the Debug signing requirement stable across rebuilds, select a named
identity from `security find-identity -v -p codesigning` and save its exact name:

```sh
git config --local keyboardcowboy.debugSigningIdentity 'Developer ID Application: Your Name (TEAMID)'
```

If switching from ad hoc signing, rebuild and re-add the exact Debug bundle
under System Settings → Privacy & Security → Accessibility. Keep the same
identity, bundle identifier, and app path for subsequent tests. From the
repository root, verify the artifact with:

```sh
codesign --verify --deep --strict 'v4/Service/.build/app/debug/Keyboard Cowboy.app'
```

## macOS permissions

- **Accessibility** is required for Window Focus and AX inspection.
- **Input Monitoring** is also required for the keyboard trigger. The Service
  leaves the trigger inactive without both permissions and does not prompt.
  After granting access, quit and relaunch the Service.
- **Automation** may be requested by the browser smoke test when it searches
  browser tabs.

Grant access to **Keyboard Cowboy v4** in System Settings. Select the exact
v4 bundle you launch (the build artifact or `/Applications/Keyboard Cowboy v4.app`),
not the installed v3 app.
For tests launched with `swift test`, follow the
smoke recipe for permissions on the test runner instead.

## `kc` connection and configuration

```sh
swift run --package-path v4/CLI kc status --json
```

`kc` never starts the Service. If it exits `3`, confirm that the v4 Service
is running, not just v3. If it connects and reports `missing`, check the
configuration path or the `--configuration` override. `reloadError` means the
Service could not load the latest file; it retains any last good snapshot
for listing only. A `loaded` status does not imply approval or permissions.

`kc` and the Service verify the peer user ID over a Unix-domain socket in the
macOS per-user temporary directory. Processes under the same macOS user may
query the Service and request supported manual runs; the endpoint does not
accept or reveal command payloads. Only one Service listener can own a given
endpoint. For an isolated instance, use the same short, absolute
`KC_SOCKET_DIRECTORY` for both processes. Its parent must exist, and the
endpoint directory must be owned by the current user, have no group or other
permissions, and have no extended ACL. For example, from the
repository root with `app` set to the assembled bundle:

```sh
socket_dir="$(mktemp -d "$(getconf DARWIN_USER_TEMP_DIR)kc.XXXXXXXX")"
open -n "$app" --env "KC_SOCKET_DIRECTORY=$socket_dir"
KC_SOCKET_DIRECTORY="$socket_dir" swift run --package-path v4/CLI kc status --json
```

Quit the isolated Service before removing the temporary directory.

## Unified logs

Stream v4 logs while reproducing an issue, or inspect recent logs afterward:

```sh
log stream --info --style compact \
  --predicate 'subsystem == "com.zenangst.keyboardcowboy.v4"'
log show --last 2m --info --style compact \
  --predicate 'subsystem == "com.zenangst.keyboardcowboy.v4"'
```

Filter further by `category == "Configuration"` for reloads, IPC startup
failures, and trigger outcomes; `"KeyboardActivation"` for permission,
installation, and disruption messages; `"ApplicationActivation"` for trigger
registration; or `"WorkflowRun"` for execution failures. The smoke recipes
name the categories for their one-shot checks.

When reporting a problem, include the macOS version, Debug or Release, whether
you used a configuration or socket override, the action taken, and the relevant
log lines. Avoid sharing private configuration data.
