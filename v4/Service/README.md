# Keyboard Cowboy v4 Service

[CLI reference](CLI.md) · [Debugging and permissions](DEBUGGING.md) · [Smoke tests](SMOKE_TESTS.md)

## Run the Service

From the repository root, build and open the combined app:

```sh
app="$(v4/Scripts/build-app.sh)"
open "$app"
```

**Edit Workflows…** in the menu bar opens the bundled Workflow Editor. To run the
Service directly during development, use `swift run --package-path v4/Service`.
Build the standalone Editor first with `v4/WorkflowEditor/Scripts/build-app.sh` if you
want that development Service to open it. See [debug signing](DEBUGGING.md#debug-signing)
for a stable build identity.

### First import from v3

First import is preview-only by default. In a controlled rollout, start the
updated Service with `--allow-fresh-v3-import` only after excluding older Editors
from publishing to the default configuration, including standalone copies.
Use the updated Editor from the same rollout. The installer only quits the
Service and Editor at its installation path; it cannot exclude other copies.
Do not enable this option where old publishers can still use the same profile.

The Editor checks the running Service on the default local endpoint before
publishing. The Service must be observing the same default location with no
configuration. This checks capability at the time of the reply; it is not a
lease across a Service restart, process-signing attestation, or proof that no
old executable can run. A stale Editor can still produce a marker-free file;
the Service preserves existing native files and cannot infer how they were
published.

Import writes a pending configuration and a recovery copy. Activation review
can enable supported triggers; it does not enable direct workflow-ID runs,
nested calls, or manual Repeat Last for imported workflows. **Allow Manual Runs…**
in Workflow Actions is a separate, revision-bound decision. It does not approve
scripts or other effects.
Existing v4 files and the stored-v4 export path keep their existing invocation
policy. Schema-2 effect receipts still require separate, schema-bound approval.
The manual decision guards Editor saves; restoring exact old bytes or editing
the configuration by hand is outside that revision check.

### Install alongside v3

From the repository root, build and install the Release bundle with the
Service, Workflow Editor, and `kc`. The installer asks the running v4 Service
and Editor to quit gracefully before replacing the bundle. If either stays
open, it stops without replacing the app:

```sh
app="$(v4/Scripts/local-install.sh --launch)"
"$app/Contents/MacOS/kc" status
"$app/Contents/MacOS/kc" command list
```

The installer uses `SIGNING_IDENTITY` or the
[checkout signing identity](DEBUGGING.md#debug-signing), if set. Otherwise it
automatically uses a single valid Apple Development or Developer ID Application
identity from your keychain. If several are available, specify which to use;
if none are available, create or import one with its private key first.
The installer keeps the install path and signing requirement stable so macOS can
retain permissions across rebuilds. Grant permissions once to the installed
v4 app, even if you already granted them to a smoke-test build. The installer
uses `/Applications/Keyboard Cowboy v4.app` and does not replace v3.
Pass `--launch` to start v4 after installation; omit it to install only.

### Put `kc` on `PATH`

After installing v4, link to its bundled CLI rather than copying the binary.
The link keeps working when the installer replaces the app at the same path.
The installer doesn't edit your shell configuration or replace an existing `kc`.

```sh
bundled='/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc'
link="$HOME/.local/bin/kc"
mkdir -p "$HOME/.local/bin"
if [ -e "$link" ] || [ -L "$link" ]; then
  printf 'Already exists; inspect before replacing: %s\n' "$link" >&2
elif [ -x "$bundled" ]; then
  ln -s "$bundled" "$link"
else
  printf 'Install Keyboard Cowboy v4 first: %s\n' "$bundled" >&2
fi
```

If `~/.local/bin` isn't on `PATH`, add this to your zsh or Bash startup file:

```sh
export PATH="$HOME/.local/bin:$PATH"
```

For Fish, run this once:

```fish
fish_add_path "$HOME/.local/bin"
```

Run `command -v kc` to verify that your shell resolves the link, then
`kc --help`. With the Service running, check `kc status --json`. If an alias
or another binary wins, use `type -a kc` to find it. For scripts that don't
load your shell profile, use the bundled binary's absolute path.

### Call `kc` from v3

In a v3 **Shell Script** command, call the bundled CLI by its quoted absolute
path, for example:

```sh
#!/bin/zsh
exec "/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc" command run window.fill
```

Start v4 first and grant **the installed v4 app** Accessibility for window
commands. Direct commands don't require importing or approving workflows.
When v3 owns your shortcuts, choose **Disable Workflows** in the v4 menu.
Direct `kc` commands still work. v4 remapping is blocked while v3 is running.

To bind **Last Focused Window** in v3, use this in a v3 **Shell Script** command:

```sh
exec "/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc" \
  command run window.focus.last --across-spaces
```

Focus two windows after starting v4, then press your shortcut repeatedly to
toggle between them, including two windows from the same app. Omit
`--across-spaces` to avoid switching desktops. The Space jump uses the fast
macOS 27 gesture and requires the destination Space to be on the pointer's
display. The existing Previous in Space command is unchanged.

## Configuration

The Service reads `~/.config/keyboardcowboy/v4/workflows.json`, and the Editor
can edit it. The apps create the containing directory but not the file. Until
the file exists, the Editor shows a bundled sample and the Service has no snapshot.

In the Editor, choose **Import v3 Configuration…** to preview and import
`~/.config/keyboardcowboy/config.json` or an exported v3 JSON file. Import leaves
the original untouched and will not replace an existing v4 file. Choose
**Review Activation…** to see which workflows and explicit v4 triggers can
run. Approval does not run anything immediately or enable legacy triggers.
To undo an import, quit the v4 apps and move the v4 file out of its default
location. The v3 installation continues using its own file.

To test a different file, launch a fresh Service with `--configuration`:

```sh
open -n "$app" --args --configuration "/absolute/path/to/test-workflows.json"
```

The parent directory must exist. The Service keeps the last good snapshot
after a failed reload and passes the override to the Editor. Override files
and legacy JSON arrays are browse-only. See the [Window Focus smoke test](SMOKE_TESTS.md#saved-and-direct-window-focus)
for a fixture.

### Modifier remaps

**Edit Modifier Remaps…** opens a separate surface in the same bundled app.
Click Escape or a left/right modifier on the keyboard, then choose **Set Tap…**
or **Set Hold…** and click a destination. Browse mode shows remapped legends;
destination mode shows original legends and highlights eligible keys.
The compact preview uses macOS's reported ANSI, ISO, or JIS family for
geometry, and the active input source for legends. Use **Keyboard shape**
to override the geometry if macOS doesn't identify the keyboard you want.
When macOS maps Caps Lock to ordinary Escape events, the Escape source
matches both keys. Disable a saved mapping without losing its settings, or
reload from disk to discard edits.

The Service applies one hardware-verified mapping: **Escape → Escape on tap,
Left Control on hold**. Enable and save that mapping in the editor, quit
Keyboard Cowboy v3, then choose **Enable Remapping** in the v4 menu bar.
Remapping defaults off and the menu saves your choice across launches. The
Service needs Input Monitoring and Accessibility, and Secure Event Input
must be off. The menu shows whether the remap is active or why it couldn't
start. v3 also installs a keyboard tap; v4 blocks remapping while v3 is
running and suspends active remapping if v3 launches later.

Choose **Disable Remapping** to stop remapping without editing the
saved mappings or stopping workflows. Release any held remap keys to finish
disabling. If Left Control stays active, press and release the physical Left
Control key. To retry after fixing a permission or input issue, disable and
re-enable from the menu. The launch flag `--enable-modifier-remaps` requests
remapping for that launch only and leaves the saved preference alone.

Remaps use the separate versioned file
`~/.config/keyboardcowboy/v4/modifier-remaps.json`, independent of the workflow
file and its override. Saving a disabled or unsupported rule, removing the
file, or making it invalid suspends remapping without stopping workflows.

#### Importing a saved momentary layer

In the workflow editor, choose **Import Saved Momentary Layer** from the group
menu, then review the converted workflows for activation. The importer reads
`~/.config/keyboardcowboy/v4/momentary-layer.json`. The Service runs the
resulting held-leader workflows through its normal keyboard trigger and Send
Keystrokes command; disabling or deleting a row removes that binding.

When remapping is active, the Service uses one keyboard tap: it remaps each
physical event first, then matches forwarded key-downs using their resulting
flags. Suppressed events and synthetic replacements do not trigger workflows.
Without an active remap or a binding that opts into suppression, keyboard
workflow matching uses a listen-only tap.

## CLI

With the v4 Service running, use `kc` from the repository root:

```sh
swift run --package-path v4/CLI kc status
```

See the [CLI reference](CLI.md) for workflow and command syntax, supported IDs,
JSON output, and exit codes.

## Triggers

**Disable Workflows** pauses saved workflows and their triggers across launches.
Configuration discovery, editing, and direct `kc` commands remain available.
Workflows default to enabled and their switch is independent of remapping.

The Service supports one explicit application-activation trigger and multiple
explicit keyboard chords. Use an approved v4 configuration with a unique,
enabled workflow in an enabled group. Legacy triggers, imported shortcuts, and
groups using legacy rules or modes are not activated.

### Application activation

Set `applicationActivationBundleID` on the workflow to an exact bundle
identifier; wildcards are not supported. The workflow runs when that app
becomes frontmost, not when the Service starts with the app already frontmost.
Only one enabled stack or current-Space Window Focus cycle step is eligible.
If multiple eligible app activation rules are configured, none are installed.
If the app becomes frontmost again while its activation is pending or running,
that transition is discarded, not replayed.

### Keyboard

Set `keyboardActivation` on the workflow. For example, this binds
Control–Option–Shift–Command–F7 using the physical macOS key code:

```json
"keyboardActivation": { "keyCode": 98, "modifiers": ["control", "option", "shift", "command"] }
```

The chord must include Control, Option, Command, or Fn (`"function"`). It
does not distinguish left and right modifiers and ignores repeat keydowns.
By default it passes the keystroke through. Add `"consumesInput": true` to
consume that chord instead. Input Monitoring and Accessibility are required.

**Requested for v4:** In v3, shortcuts can stop responding without explanation
when macOS Secure Input suspends keyboard handling. When that condition is
observable, show a visible indicator distinct from the user-disabled state.

Each workflow can declare one chord. To scope it to one app, add its exact
`bundleIdentifier` inside `keyboardActivation`. Omit that field for a
global chord. An app-specific binding takes precedence over a global
binding for the same chord while that app is frontmost.

Conflicts are checked within each scope, independent of modifier order.
If two eligible bindings claim the same chord in one app, neither runs
there and the global binding does not take over. Other apps and chords
are unaffected. Wildcards and legacy app scopes are not supported.

A keyboard trigger can run multiple stack or current-Space Window Focus cycle
steps in saved order, or a single foreground Open App step. A saved Open App
step can include the `switchSpace` modifier for the same fast path as
`kc open.app --switch-space`. Disabled steps are skipped.
If a step fails or the original app is no longer frontmost before a later
step, remaining steps do not run. Earlier effects are not undone.

One enabled **Peek** application step with an exact bundle identifier can run
from an explicit `keyboardActivation` with `"consumesInput": true` in native
configuration. Tap to open or keep the app. Hold the key for more than 500 ms
and release it to hide the app, or to restore the prior running app if Stage
Manager is enabled. Release only acts if the same Peek target is still
frontmost and the press wasn't interrupted. `onlyIfNotRunning` opens a
stopped app and leaves it open on release; `waitForAppToLaunch` is also
supported. Peek does not run from sequences, mode bindings, application
triggers, or manual workflow runs.

### Keyboard chord chains

Use `keyboardSequenceActivation` instead of the single-chord or mode fields.
For example, this explicitly binds **Fn+Q, then Fn+S, then D**:

```json
"keyboardSequenceActivation": {
  "chords": [
    { "keyCode": 12, "modifiers": ["function"] },
    { "keyCode": 1, "modifiers": ["function"] },
    { "keyCode": 2, "modifiers": [] }
  ]
}
```

The array can contain 2–32 chords. Press each next chord within 750 ms of
the preceding one. Only the full chain runs the workflow; ordinary chains
let every chord reach the frontmost app. Repeats do not advance or extend
the sequence. A mismatched key discards the prefix and can start a new
shortcut. App changes, mode changes, and configuration reload discard the prefix.

The first chord must include Control, Option, Command, or Fn. Later chords
can be unmodified. An optional exact `bundleIdentifier` scopes the sequence.
Chains can share a prefix and then diverge. If one binding completes before
another on the same prefix, the shorter chain takes precedence in that
scope. A chain whose first chord overlaps a single-chord claim (including
a mode claim) is not installed. Identical chains follow the same app-scope
conflict rules as single chords. Chains are not assigned to modes in this
version.

Existing saved v4 `first`/`second` bindings still load. New writes use
`chords`; older Service builds cannot read that array format.

### Leader-key suppression

Add `"leaderKey": true` and an exact `bundleIdentifier` inside
`keyboardSequenceActivation` to opt in. A matched leader chain consumes
every physical key pair. On a mismatch or a 750 ms timeout between chords,
v4 replays the unused prefix in order, one tagged key-down/key-up pair per
buffered chord.
Reload also resolves an unused prefix. Replay targets the original app only
if it is still frontmost; switching apps discards the prefix instead. Repeats
of a suppressed key do not advance the sequence or reach the app.

Leader bindings cannot share a prefix in the same app with an ordinary
sequence or single chord. Those ordinary bindings keep their passthrough
behavior. Leaders require permission to post events as well as Input
Monitoring and Accessibility. If permission or the event tap is lost,
the Service stops suppressing input.

### Keyboard modes

Instead of `keyboardActivation`, give a workflow a separate
`keyboardModeActivation` binding:

```json
"keyboardModeActivation": { "keyCode": 98, "modifiers": ["control", "option"], "modeID": "layout" }
```

You can add `bundleIdentifier` for an exact app scope. Mode IDs are
case-sensitive, start with a letter or digit, and can contain up to 64
ASCII letters, digits, periods, underscores, and hyphens.

Run `kc command run mode.set layout` to select the mode and
`kc command run mode.clear` to return to ordinary bindings. `kc status`
shows the selected mode. Only one mode is active at a time, and configuration
reload or Service restart returns to ordinary bindings. Changing modes
cancels the remaining steps of a keyboard-triggered run.

Within the selected mode, app-specific bindings take precedence over global
ones. Ordinary bindings are used only where the selected mode has no claim
to that chord. A conflict is a claim, so it never falls through to ordinary
bindings. Imported modes and shortcuts stay inactive.

### Reload and shutdown

Reload errors suspend both triggers. A good reload replaces the registration.
Reload or shutdown discards pending matches. Reload cancels remaining steps
in a keyboard-triggered run; any effect already in flight may finish.
An application-triggered run already started can finish on reload.
Shutdown cancels the scheduler. A keyboard tap disruption stops
listening until reload or restart. Busy activations are not queued.
