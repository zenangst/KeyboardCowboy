# Keyboard Cowboy v4 smoke tests

See the [Service README](README.md) for build and signing setup. Grant
permissions to the exact app bundle or runner named by each test. Use
disposable windows and documents, and leave the fixture frontmost when
requested.

- [Keyboard and text](#keyboard-and-text)
- [Browser opening](#browser-opening)
- [Window focus and management](#window-focus-and-management)
- [Synthetic Space swipe probe](#synthetic-space-swipe-probe-macos-27)
- [Accessibility and capture](#accessibility-and-capture)

## Bundled `kc` acceptance

Use a signed Release bundle with the bundled `kc` and a private test socket
as described in [Debugging](DEBUGGING.md#kc-connection-and-configuration).
With the Service stopped, verify that `kc --help` works and
`kc status --json` exits `3` with `unavailable`. Start the Service with a
disposable configuration, verify `status`, `workflow list`, and
`command list`, then run one saved workflow and one direct command. Verify
the expected effect, not just the JSON outcome.

For the documented [PATH setup](README.md#put-kc-on-path), use a temporary
`bin` directory and link `kc` to the disposable bundle. Replace that bundle
at the same path with another signed Release build, restart the test Service,
and confirm that the same link still runs `kc`. Leave the installed app and
shell profile alone during this test.

For a non-interactive repeat of the transport and upgrade checks, run
`v4/Scripts/smoke-kc-acceptance.sh <signed-release-app> <signed-replacement-app>`
with two Developer ID–signed v4 bundles. The script uses a temporary socket,
configuration, and `PATH` link. It checks offline behavior, discovery,
saved and direct runs against an absent app, and bundle replacement at the
same path. It does not replace the installed app or change the desktop.
Add `--rollback` with two distinct signed Release artifacts to also stop the
replacement, restore the original copy at the same path, and restart it.
The script checks status and discovery through the original `PATH` symlink
and compares the disposable configuration byte for byte with its backup
after the upgrade and after the rollback. Clean install and v3/v4 coexistence
are separate checks.
Add `--run-lifecycle` with a pre-lifecycle bundle first. This tests
new-client refusal against an older Service, then checks run lookup,
detachment, duplicate-ID refusal, cancellation after a delayed no-op has
entered the Service, and history clearing on restart with the replacement.
Use `--inventory` with a pre-inventory bundle first to check mixed-version
refusal and the replacement's display and Space lists without moving
windows or switching Spaces.
Use `--selectors` with an inventory-only bundle first to verify native-ID
lookup and window membership filters. Run it in a logged-in graphical
session with an on-screen window and, on macOS 27, at least one managed
Space group linked to a display whose visible Space contains a window.
The checks don't alter those windows or Spaces.
Use `--window-fields` with a pre-projection bundle first to check mixed-version
refusal and compare a selected window's projected fields with its native
inventory row. Use an on-screen app window. The script does not request
titles, move windows, or change permissions. If the test Service can
identify the focused window, the script requires a live AX role; otherwise
it reports that check as skipped. The independent minimized, hidden, and
off-screen cases are covered by automated fixtures.
Use `--reverse-queries` with a pre-reverse-query bundle first to check that
the replacement maps a Space and an on-screen window to their display,
and returns the window's observed Space memberships. This does not switch
Spaces, focus a window, or request Accessibility.
Use `--list-fields` with a pre-projection bundle first. It compares signed
projected rows with ordinary inventories, checks filtered Space and window
lists on macOS 27, and verifies refusal by an older Service. No titles or
Accessibility-only fields are requested.
Use `--current` with a pre-current-selector bundle first to compare
the replacement's active display and Space with its inventories and
current window with its existing verified focus query. The test does not
move the pointer, change focus, or grant permissions. Optionally set
`KC_SMOKE_YABAI_REFERENCE` to a running yabai client binary to compare
active display and Space with a stable independent read. For multi-display
acceptance, repeat with a non-first display active.
Use `--indexes` with a pre-index-selector bundle first to verify
`display get index:N` and `space get index:N` without rearranging
anything. With `KC_SMOKE_YABAI_REFERENCE` set, it compares every index
against a stable yabai inventory using native display arrangement order.
Use `--ordered` with a pre-ordered-selector bundle to verify `first`,
`last`, `prev`, and `next`. Setting `KC_SMOKE_YABAI_REFERENCE` compares
all four selectors for each domain. Relative comparisons require matching
stable current IDs and treat a failure as an edge only at the verified
end of the reference order. Without the reference, only `first` is
checked against index 1. The test never switches Spaces.

### Directional and pointer selectors (macOS 27)

Use the signed Release bundle, its bundled `kc`, and an isolated socket and
configuration as above. First point the new client at a pre-positional Service.
`display get east`, `display get mouse`, `space get mouse`, and `window get mouse`
must each exit `4` with `unsupportedMethod` in `--json` output.

On the new Service, activate a window on each display in turn. For a
side-by-side pair, `display get east` from the left and `display get west`
from the right must return the other display's native ID. The opposite
direction must exit `4` with `queryTargetNotFound`. Repeat vertically for
`north` and `south` when that layout is available.

Focus a disposable window on one display and move the pointer onto an
unobscured window on the other **without clicking**. Run from a background
shell so the test itself doesn't change focus. With the pointer still:

| Command (`--json`) | Expected result |
| --- | --- |
| `kc display get mouse` | The pointer display's ID, matching `yabai -m query --displays id --display mouse` |
| `kc space get mouse` | The pointer display's `currentSpaceID` from `kc space list`, not the globally active Space |
| `kc window get mouse` | The disposable window's ID and PID, matching `yabai -m query --windows id,pid --window mouse` |

Check `display get current`, `space get current`, and `window focused` before
and after; the active IDs must not change. Repeat with an Accessibility-denied
test Service: `window get mouse` must exit `4` with `accessibilityRequired`,
while the display and Space pointer queries still succeed.

## Synthetic Space swipe probe (macOS 27)

This signed Debug-only probe does not start the Service listener or load
workflows. From the repository root:

```sh
app="$(v4/Scripts/build-app.sh)"
open -n -g -W "$app" --args --smoke-dock-swipe --check 2
log show --last 2m --style compact --predicate 'category == "DockSwipeSmoke"'
```

`--check` posts nothing. The reusable `Spaces` component reads the current
Space and the order of Spaces on the pointer's display through SkyLight.
Pass a desktop number to also show the signed swipe distance. Full-screen
Spaces are not numbered desktops, but they count as steps. Each request
reads a fresh snapshot rather than assuming the last attempted move landed.

For live verification, grant the Debug bundle Accessibility, put two
disposable desktops next to each other, and park the pointer on that display.
Replace `--check 2` with `next` and then run a second probe with `previous`.
Follow the spoken cues. Check that each move lands exactly one Space away and
that the destination is drawn with no visible slide. Logs verify the settled
destination Space ID, not what was drawn during the transition.

For a multi-Space jump and Space Back test, use `desktop <number>` with a
desktop at least two swipes away. The probe jumps there, uses Back
three times, and finishes on the original Space. The history records only
confirmed jump origins, per display. Manual switches are not tracked by this
probe. If a move lands on the wrong Space, the probe stops without retrying.

The probe uses the macOS 27 undocumented Dock-swipe/IOHID format, with
back-to-back phases and a terminal fling. The
[noswoosh investigation](https://github.com/mmathys/noswoosh) found that near-zero
progress could land on a black desktop, so the probe starts at `0.1` instead.
For the installed Service, see the [Space commands](CLI.md#spaces-macos-27).
The probe and the CLI commands use the same gesture encoder, with no speed
controls yet. A multi-Space jump can still show a trace of animation.

For a visual comparison, add `--travel reduced` (progress `0.05`) or
`--travel minimal` (`0.03`) before the probe command, for example:

```sh
open -n -g -W "$app" --args --smoke-dock-swipe --travel reduced desktop 1
```

Compare against `--travel standard` (`0.1`) from the same starting Space,
with the same windows and display. Watch for visible travel, black frames,
and wrong destinations. Only progress changes: the fling and the phase
sequence stay fixed.

On macOS 27.2.1, standard and reduced travel each landed all four Desktop
3 ↔ 1 jumps correctly, but the reduced profile still showed visible motion.

`--travel commit` tests the installed Service profile: it minimizes progress only
during Began and Changed, while leaving the entire Ended phase unchanged.
It landed all four Desktop 3 ↔ 1 jumps correctly and looked cleaner in the
live comparison. An accurate Space ID still does not rule out a flash or
visible slide.

## Keyboard and text

### Saved and direct Apple Shortcuts

Pick a known harmless, non-interactive shortcut and obtain its UUID from
`shortcuts list --show-identifiers`. Run
`kc command run shortcut.run <uuid> --json`. Replace the placeholder UUID
in a copy of `v4/Scripts/Fixtures/SavedShortcutWorkflow.json`, start the
Service with that copy as its `--configuration`, and run
`kc workflow run run-shortcut --json`. For failure coverage, use a UUID
known not to exist and check that a later disposable marker step does not run.

For direct stdout, compare `kc command run shortcut.run <uuid> --output`
with `/usr/bin/shortcuts run <uuid>` using a harmless Shortcut. Check that
`--output --json` includes the same `commandOutput` and that ordinary
`--json` omits it. With an unknown UUID, expect `commandFailed` and no
output; with an older Service, expect `unsupportedMethod` and no launch.

### Shortcut output into saved Text

Use a harmless, non-interactive shortcut that returns a known text value
such as `Hello`. Confirm the value with `/usr/bin/shortcuts run <uuid>`.
Replace the placeholder UUID in a copy of
`v4/Scripts/Fixtures/SavedShortcutOutputWorkflow.json`, then load that copy
as the signed Service's `--configuration`. With a blank, disposable
TextEdit document frontmost, run `kc workflow run shortcut-output-to-text --json`
without changing focus. For `Hello`, expect exactly `[Shortcut result: Hello]`.
The result includes the saved command name, as in v3. With a nonexistent UUID,
expect `workflowFailed` and no inserted text. To check direct Text stays
literal, run `kc command run text.insert '$result'` in the same way.

### Cancel after a Shortcut starts

Use the saved Shortcut-to-Text fixture above on an isolated signed Service.
Use a disposable, non-interactive Shortcut that writes a `started` marker
in a temporary directory, waits long enough to issue a cancellation, writes a
`finished` marker, and returns `Hello`. Run once without cancelling to check
both markers and the expected insertion in a disposable TextEdit document.

Clear the markers and document, then submit a fresh run:

```sh
id="$(uuidgen)"
kc workflow run shortcut-output-to-text --detach --run-id "$id" --json
# After started appears, while finished is still absent:
kc run cancel "$id" --json
kc run status "$id" --json
```

Keep TextEdit frontmost and issue these commands from a background shell.
Verify `cancellationRequested` while the Shortcut is still waiting. Then
verify that `finished` appears, the run reaches `cancelled`, and TextEdit
remains unchanged. If `finished` appeared before cancellation, repeat with
a longer wait. This tests that cancellation stops later workflow steps,
not that it terminates or rolls back a running Shortcut.

### Installed AppleScript isolation

From `v4/`, `python3 Scripts/live-applescript-acceptance.py` checks signing
and compiles the probes without running them. For live testing, keep v3
closed, enable remapping and the isolated helper in v4 Settings, then quit
v4 normally. Helper consent persists across launches and also applies to
your normal configuration; the runner never changes it.

Run `python3 Scripts/live-applescript-acceptance.py --live` in Terminal.
The installed app uses a temporary workflow file and private socket, but
retains your normal modifier remaps. Do not open the Editor or start another
Service during the test.

1. Follow the countdown with a blank TextEdit document frontmost. Type
   through startup and check Tab/Fn for missed characters or stuck modifiers.
2. Keep typing during the delay and CPU runs. Check that the menu opens
   promptly. The runner checks cancellation and a fresh recovery run.
   `kc status` times include CLI launch, not physical key latency.
3. Return to Terminal. Optionally accept the Finder and System Events queries
   and one Notification Center toggle. Note the app named by any prompt and
   whether the panel opens. Don't reset permissions or retry uncertain effects.

Wait for `Normal Service restored.` On interruption use Ctrl-C once and
allow cleanup to finish. If restoration fails, quit the fixture before
opening the installed app normally. Restore your preferred consent in Settings.

### Saved AppleScript output into Text

In an isolated signed Service, use a reviewed, approved disposable copy of
`v4/Scripts/Fixtures/SavedAppleScriptOutputWorkflow.json`. Keep a blank
disposable TextEdit document frontmost and invoke
`kc workflow run applescript-output-to-text --json` from a background shell.
Expect exactly `[$literal]` in the document and no script output in the CLI
response. Repeat with the script body replaced by `error "fixture failure"`;
expect `workflowFailed` and no insertion.

### Saved Mouse, Menu Bar, and Activate Last Application

Use a reviewed, approved disposable import of
`v4/Scripts/Fixtures/LegacyManualActions.json` in an isolated signed Service.
For `saved-mouse`, focus a disposable window with an observable, harmless
click target at its center. Verify one click. Cover the center with a
non-activating overlay and verify no click goes through to the window.

In a copy of `saved-menu`, replace the fixture application with a disposable
test app and use a harmless menu action, such as opening a new TextEdit
document. Verify one action with the app frontmost, then use a missing menu
path and verify no action. Use a background shell for both runs.

For `saved-last-app`, activate two disposable apps in order after startup.
Verify the previous one becomes frontmost when the workflow runs. Repeat
after quitting that predecessor and verify it is not reopened.

### Saved UI Element

Use a reviewed, approved disposable import of
`v4/Scripts/Fixtures/LegacyManualActions.json` with an isolated signed Service
that has Accessibility. In a disposable app, focus a window with one enabled,
harmless button whose AX title is exactly `Continue`. From a background shell,
run `kc workflow run saved-ui-element --json` and verify one press.

Repeat with no matching button and expect a no-op. Repeat with two matching
buttons in that window and expect `workflowFailed` without pressing either.
Do not use a production dialog or a button with irreversible effects.

### Saved workflow calls

For a manual run, use `v4/Scripts/Fixtures/SavedNestedWorkflow.json` as a
template. A `runWorkflow` step references an exact saved `workflowID` in
the same configuration file. Its child runs inline in the caller's lane
and shares workflow variables. Keyboard and application triggers cannot
activate workflows containing enabled calls.

Set the fixture's Shortcut UUID to the same harmless Shortcut used above
and run `kc workflow run parent --json` with a disposable TextEdit document
frontmost. Expect `[Shortcut result: Hello]`. A missing Shortcut should
produce `workflowFailed` without inserting text. Changing `workflowID` to
`parent` (a cycle) or a nonexistent ID should return `unsupportedWorkflow`
before executing any steps.

### Saved App Focus

Import `v4/Scripts/Fixtures/LegacyAppFocusWorkflows.json` into a disposable
configuration and approve it. Open a disposable TextEdit document, focus a
different app, and use `kc workflow run focus-textedit --json`. Verify
`kc window focused --json` identifies the TextEdit window. Then run
`kc workflow run center-textedit --json` and verify that the window centers
without resizing. Repeat after replacing `center` with `fill` in the fixture
to verify native Fill; use an app and macOS version with those menu actions.
Do not use an app with personal windows open when testing tiling.

In disposable copies, replace the target bundle ID with `*.*.current`
and `*.*.previous` respectively. For Current App, test both values of
`createNewWindow` with an app that handles reopen requests. For Previous
App, activate two disposable apps after Service startup and verify that
each run switches to the other app without requiring a focused-window
history or Accessibility when no tiling is configured.

For multi-window tiling, replace `center` with `arrangeQuarters`. Start
with one disposable window and verify Fill. Repeat with two eligible
windows and verify a side-by-side layout. With Dynamic Quarters, place
the front window in a native left or right tile first and verify that the
result follows that side. Keep unrelated apps' windows off the test display.

Test Hide Other Apps on a disposable Space with two disposable apps and
no personal windows. Set `hideOtherApps` to `true` in the legacy fixture
before importing. Verify the target stays visible and the peer becomes
hidden, not terminated. If another display is available, keep a disposable
control window there and verify it stays visible.

### Retired Workspace commands

Import `v4/Scripts/Fixtures/LegacyWorkspaceWorkflows.json` and
`v4/Scripts/Fixtures/LegacyDynamicWorkspaceWorkflows.json` into disposable
configurations. Verify the Workspace steps are listed as unsupported on
import and none of their workflows run after approval. The v3 files should
remain unchanged. Test desktop switching separately with the
[Space commands](CLI.md#spaces-macos-27).

### Import and approve all

In a disposable macOS account with no v4 workflow file, import a v3 fixture
with supported and unsupported workflows. Choose **Import for Review** to
verify the file stays pending approval. In a fresh disposable account, choose
**Import and Approve All** and verify that supported, enabled workflows can
run manually without another approval. Nothing should run on import; legacy
triggers stay inactive, unsupported workflows still cannot run, and v3 stays
unchanged. Repeat the import and verify it cannot overwrite the v4 file.

### Selected text and focused document variables

Grant the signed Service Accessibility and use a disposable TextEdit file
with a space in the filename. In a copy of `SavedTextWorkflow.json`, set an
Instant step's input to `[$SELECTED_TEXT] <$FILEPATH>` and disable the other
steps. Select a distinctive marker in the saved file and run the workflow
without activating the terminal. Verify the selection is replaced by the
marker and the decoded local path. For a separate Open workflow, set the
destination to `$FILEPATH` and verify it opens the same file. In an unsaved
document, the Open workflow should fail without opening a destination.
Repeat with `[$FILE] [$FILENAME] [$EXTENSION] [$DIRECTORY] [$CURRENT_WORKING_DIRECTORY]`
and check each component against the same saved file. An extensionless
file should have an empty extension and use its parent as the working directory.
Test `$SELECTED_TEXT` in a disposable secure text field and verify the
workflow refuses the request without posting keys or changing the clipboard.

For `$PASTEBOARD`, copy a disposable marker and run a saved Text step
with `[$PASTEBOARD]` in a disposable editor. Verify it inserts the marker.
Then copy a disposable local file URL and run a saved Open step whose
destination is `$PASTEBOARD`; it should open only that file. A direct
`kc command run text.insert '$PASTEBOARD'` should insert the literal placeholder.

### Saved and direct Text

Start the authorized Service with `v4/Scripts/Fixtures/SavedTextWorkflow.json`
as its `--configuration`. Keep a disposable text editor frontmost while
running the three direct commands in the CLI reference and
`kc workflow run text-modes --json`. Verify the literal text and order.
For Paste, check that the clipboard's previous items and types are restored,
and that a newer copy made during the paste is left untouched. To check
typing abort, move focus to a different window during a long test string;
the remaining characters must not reach the new window.

### Saved keyboard sequence

Build and authorize the signed Service for Accessibility and event posting,
then launch it with `v4/Scripts/Fixtures/SavedKeyboardSequenceWorkflow.json`
as its `--configuration`. Keep a disposable window frontmost and run
`kc workflow run keyboard-sequence --json`. Verify one Control+A press and
release followed by one unmodified B press and release. With a fixture that
changes the focused window on Control+A, verify no B is sent and the run
reports `workflowFailed`. A separate explicit Control+A Window Focus trigger
must not fire on the Service’s posted chord.

### Escape tap / Control hold

Build the disposable modifier probe from `v4`, then grant it Accessibility and
Input Monitoring. The build command prints the exact bundle path:

```sh
sh Features/ModifierRemapping/Tools/run-tap-hold-probe.sh --build-only
sh Features/ModifierRemapping/Tools/run-tap-hold-probe.sh --escape
```

Follow the spoken cues in the probe window. Tap the source once; then hold
it until the probe disables the rule and confirms that logical Control was
released. Finally hold the source, tap A immediately, and release the source.
Use physical Escape or Caps Lock already mapped to Escape in macOS; record
which one you tested. The probe only rewrites input while its window is
focused and does not enable Service remapping.

### Experimental Service remap

Use the opt-in launch in the [Service README](README.md#modifier-remaps) and a
disposable foreground window. With an enabled Escape tap / Left Control hold
rule, verify one Escape pair for a quick tap and one Control+A chord when A is
pressed before the hold threshold. Repeat with Caps Lock mapped to Escape.
While holding the source, disable the rule from the editor using the mouse
and Save, or quit the Service. Verify Control clears before lifting the
source. On graceful quit, the Service waits up to five seconds for the
physical release so it can swallow Escape repeats and the key-up. Verify it
exits on release without delivering Escape. If the deadline expires while
Escape is still held, subsequent input is no longer intercepted. Force Quit
bypasses this cleanup.
Repeat with the remap file removed or invalid, then restore it and
verify the rule returns. Check that a normal launch never applies the saved
rule and that an opted-in launch needs the Service's own permissions.

Also verify a **Control+A** keyboard workflow receives one early chord through
the shared tap, not duplicate presses, and that holding physical Left Control across an
Escape release doesn't release it early. The Service attempts one recovery
after tap timeout; it stops after other tap disruptions, sleep, or session
switch. Quit and relaunch with the flag to resume after those stops.

### Live keyboard layout refresh smoke test

No manual layout setup is needed. From the repository root, run:

```sh
KC_LAYOUT_SMOKE=1 swift test --package-path v4/Service -c release \
  --filter liveKeyboardLayoutRefresh
```

The test temporarily switches to built-in French or US and checks that the
running Service layout session refreshes its cache. It restores the original
selection and disables the test source only if it was enabled for the test.
No event tap or keystrokes are used. Avoid changing input sources while it runs.

### Live input method fallback smoke test

Select an input method without Unicode layout data, such as **Japanese —
Romaji** in **Hiragana** mode. Keep it selected while the test runs from the
repository root:

```sh
KC_IME_FALLBACK_SMOKE=1 swift test --package-path v4/Service -c release \
  --filter liveKeyboardIMEFallback
```

The test compares unmodified key translations against the underlying macOS
keyboard layout. It does not change the input source, install a tap, or post
input. Switch back to your usual input source afterward.

### Live keyboard hardware refresh smoke test

Start with one keyboard in use and have a second keyboard that macOS reports
as a different hardware type (for example, ANSI versus ISO) ready to connect.
Keep the same input source selected. From the repository root:

```sh
KC_KEYBOARD_HARDWARE_SMOKE=1 swift test --package-path v4/Service -c release \
  --filter liveKeyboardHardwareRefresh
```

At the spoken cue, connect the other keyboard and tap and release Shift on it.
The test checks that an explicit refresh uses the new macOS keyboard type.
It does not install an event tap, post keys, or test automatic hardware-change
notifications. If macOS reports no type change, the result is inconclusive.

### Live shortcut posting smoke test

Focus a blank, disposable TextEdit document with the caret in its body. With
Accessibility and event posting access granted to the runner, run from the
repository root without switching focus:

```sh
KC_SHORTCUT_POSTING_SMOKE=1 swift test --package-path v4/Service -c release \
  --filter liveShortcutPosting
```

The test posts one **Left Shift+A** through the cached-layout shortcut
executor and checks that exactly `A` appears in the same document. Discard
the document afterward.

### Live shortcut recording smoke test

Grant the runner Accessibility and Input Monitoring, then run from the
repository root:

```sh
KC_SHORTCUT_RECORDING_SMOKE=1 swift test --package-path v4/Service -c release \
  --filter liveShortcutRecording
```

Use a disposable text field and press **Left Shift+A** once at each spoken
cue: **Capture ready** checks key delivery and **Recorder ready** checks
shortcut decoding. The test does not log or save the captured input. The
keystroke passes through to the foreground app. Escape cancels, and the
recorder stops after 20 seconds if no shortcut is captured.

### Live TextEdit typing smoke test

Grant event posting and Accessibility access to the runner, then focus the
text area of a blank, disposable TextEdit document. No layout setup is needed.
Run from the repository root without switching foreground apps:

```sh
KC_TEXTEDIT_TYPING_SMOKE=1 swift test --package-path v4/Service -c release \
  --filter liveTextEditTyping
```

The smoke test switches through **US, Norwegian, and Swedish Pro** and
uses the Text command's **Typing** mode to append one line per layout to
the same document. The US line includes all ten Nordic letters
(`åæøäö ÅÆØÄÖ`). Each step checks the cumulative text without logging it,
and the last step checks the complete document. The test restores the
original input source and disables only sources it temporarily enabled.
It does not save the document or change the clipboard.
Turn off **Capitalize words automatically** in macOS Text Input settings
for an exact lowercase check; Typing does not disable editor substitutions.

## Browser opening

### Saved and direct Open

Launch the Service with `v4/Scripts/Fixtures/SavedOpenWorkflow.json` as its
`--configuration`. Run `kc workflow run open-app --json` and
`kc workflow run open-url --json`, then try the corresponding direct
`open.app` and `open.url` commands in the [CLI reference](CLI.md).
Check that the app launches and the URL reaches the default handler. Passing
a non-HTTP(S) URL to the direct command should return `invalidRequest`.

For explicit app selection, open a harmless URL with
`kc command run open.url 'http://127.0.0.1:8080/' --app com.apple.Safari --json`
and a disposable text file with
`kc command run open.file '/tmp/kc-open-fixture.txt' --app com.apple.TextEdit --json`.
Verify the selected app, not just the Service outcome. A nonexistent app
must fail without opening the default handler. `open.file` rejects web URLs
and remote `file:` URLs.

### Saved Safari tab reuse

Copy `SavedOpenWorkflow.json` and update the `open-url` step to select
`com.apple.Safari` in its `application` field and set `"reuseBrowserTab": true`
alongside `path`. Use a disposable loopback URL. With the signed Service
running on the copy, open that exact URL in an inactive Safari tab. Open
another tab with a similar URL (for example a different query string or path
case) and make it active. Run `kc workflow run open-url --json`. Grant the
signed Service Automation access to Safari if prompted. Verify the exact
tab is selected and that no tab is added.

Close the exact tab and repeat: the URL should open normally. Repeat with
Automation denied and verify the saved workflow reports `workflowFailed`
without opening a new tab. `kc command run open.url` does not take the
tab-reuse path.

### Safari web app window preference

Grant Accessibility to the signed Service. Open two disposable windows in a
Safari web app, visit different in-scope URLs, and focus one window. Switch
to another app, then run `kc command run open.url '<url>' --app <web-app-id> --json`.
Request the URL already visible in the last active window and verify that
the same window ID regains focus (`kc window focused --json`). Then request
the other window's URL. If Safari reuses it there, verify the window
showing the requested page comes forward rather than leaving the old page
focused. For a new URL, verify the selected window when Safari honors the
preference; the Service cannot force Safari to navigate a particular window.

### Shortcut output into saved Open

Run a disposable HTTP receiver on loopback, for example
`python3 -m http.server 8080 --bind 127.0.0.1 --directory "$scratch"` with
an empty scratch directory. In a copy of
`v4/Scripts/Fixtures/SavedShortcutOutputOpenWorkflow.json`, replace the
placeholder UUID with a harmless shortcut that returns known text. Load the
copy as the signed Service's `--configuration` and run
`kc workflow run shortcut-output-to-open --json`. Verify the receiver gets
the expected `value` query parameter, including the Shortcut step's name.
Change the path to `$result` with a shortcut that yields non-URL text. The
Service should report `workflowFailed` without opening a destination.

### App lifecycle

Use an app with no open personal documents, such as Calculator. Open it,
then run `kc command run app.hide <bundle-id> --json`, `app.unhide`, and
`app.close` with the same bundle ID. Observe the app's visibility and exit,
not just the CLI outcome. Repeat hide while hidden and close after exit;
both should be `noOp`. Close must never force-quit.

### Debug browser smoke test

`HostOpen` composes the Open command for the future workflow runner. It accepts
an already-resolved path and leaves host interception to the caller. Browser
reuse tries Accessibility first, then uses Apple Events for tab search on a
clean miss. The default web-app route uses Accessibility to make matching
windows main and raise them.

From `v4`, build the Debug app once and start the log stream in another
terminal:

```sh
./smoke-open-browser.sh --build
./smoke-open-browser.sh --logs
```

Run `./smoke-open-browser.sh --check-accessibility` to see whether the packaged
Service is trusted. It reports to the same log stream without requesting
permission or opening a browser.

With Safari already running, launch a one-shot instance of the packaged Service:

```sh
./smoke-open-browser.sh com.apple.Safari \
  'https://example.com/?kc-smoke=match'
```

Repeat with `com.google.Chrome` or `org.chromium.Chromium`. Grant Accessibility
to the packaged Service in System Settings for the first two cases, and allow
Automation when macOS prompts for tab search.

| Setup | Expected result |
| --- | --- |
| URL is active in a background browser window | Window comes forward; `browser route succeeded` without `tab search started`. |
| URL is only in an inactive tab | `tab search started`, then `browser route succeeded`; the tab becomes active. |
| Accessibility is denied, browser is running | `browser route failed`, then `generic open started`, with no `tab search started`. |

The smoke instance quits after one command. Logs omit URLs and window titles.

To test a running Safari or Orion web app, pass its bundle identifier and a
URL within the app's site to the same script. With one AX window, expect
`Web-app polling skipped: at most one AX window`. With multiple windows, leave
the target page in a background window and check for
`Web-app AX main and raise succeeded`, then confirm that window came forward.
The log distinguishes a polling miss from a route failure and generic fallback.

## Window focus and management

### Window command batch

Use `kc command list` to see the installed Service's exact command IDs.
Verify native tiling on a disposable app with the macOS Window menu and an
unmanaged window. Check both halves and quarters, count-based arrangement
fallbacks, and Previous Size after native tiling. Check display transfer with
two displays and Tidy on a Space containing only disposable fixtures.
Run Fill All and Minimize All only in a disposable desktop session; they can
affect unrelated windows. Native menu acceptance is not proof of geometry;
inspect the resulting frames and focus separately.

### Ordered workflows and Window Center

Launch the authorized Service with `Scripts/Fixtures/SavedOrderedWorkflow.json`
as its `--configuration`. With a disposable resizable window frontmost, run
`kc workflow run fill-then-keys --json` and verify Fill happens before the
key sequence. The final Fill should be a no-op without changing the workflow
result from `succeeded`. An enabled unsupported tail should reject the run
before moving the window. Try `kc command run window.center --json` and
`kc workflow run window-center --json` on a small off-center window. Both
should move it without resizing, then return `noOp` when repeated.

### Saved and direct Window Fill

Build and authorize the v4 Service as for Window Focus. From the repository
root, launch it with the Fill fixture:

```sh
app="$(v4/Scripts/build-app.sh)"
open -n "$app" --args --configuration "$PWD/v4/Scripts/Fixtures/SavedWindowFillWorkflow.json"
```

Keep a small disposable resizable window frontmost while running
`kc command run window.fill --json`. Verify the window fills its display’s
usable area without entering fullscreen; repeating the run should return
`noOp`. Resize the window smaller, then verify the same behavior with
`kc workflow run window-fill --json`. If a tiling window manager is active,
exclude the disposable window for the duration of the test so it cannot
override the requested frame.

### Saved and direct Window Focus

Grant the assembled v4 Service Accessibility permission. Quit any other v4
Service instance first, so `kc` connects to the test instance. From the repository root:

```sh
app="$(v4/Scripts/build-app.sh)"
open -n "$app" --args --configuration "$PWD/v4/Scripts/Fixtures/SavedWindowFocusWorkflow.json"
```

With disposable test windows frontmost, use `kc workflow run` with
`window-stack`, `previous-in-stack`, `next-in-space`, or `previous-in-space`.
Use `kc command list` and `kc command run` to test the corresponding direct
commands. See the [CLI reference](CLI.md) for the command syntax and IDs.

To check an application-activation trigger, launch with a copy of the
fixture and set `applicationActivationBundleID` on `window-stack` to the
exact bundle identifier of a test app. Give that app at least two
overlapping windows. Switch away and back to observe the focus change.

### Keyboard Peek

Copy `v4/Scripts/Fixtures/SavedAppActivationWorkflow.json` to a test
configuration. Change its application step's `"action"` to `"peek"` and remove
`"modifiers": ["switchSpace"]` from the step. Keep the consuming keyboard
activation and launch the Service with the test configuration. Use a physical
keyboard for these checks:

1. Tap Fn+Shift+Q. Calculator opens and stays open. Hold the chord for over
   500 ms and release Q. Calculator hides with Stage Manager off. With Stage
   Manager on, start from another running app and verify focus returns to it.
2. Hold the chord, switch to another app before releasing Q, and verify the
   release doesn't change focus or hide Calculator.

#### Reload while held

Use a signed Release Service with Accessibility and Input Monitoring granted.
Turn Stage Manager off so an uninterrupted hold hides the target. Set up the
[Keyboard Fixture](#app-scoped-leader-key) and make it the Peek target: use
`com.zenangst.kc-keyboard-fixture`, `Keyboard Fixture`, and the fixture bundle's
absolute path in the application step. Start from a different app and verify
that holding Fn+Shift+Q for over 500 ms and releasing Q normally hides the
fixture.

1. Prepare a second copy of the test configuration with `keyboardActivation.keyCode`
   changed from `12` (Q) to `13` (W). In a background shell, schedule an atomic
   replacement of the file passed to `--configuration` (for example,
   `sleep 5 && mv -f "$replacement" "$configuration"`, with both files in the same
   directory). From a different app, physically press Fn+Shift+Q and keep Q
   held after the fixture comes forward. Don't switch apps during the reload.
2. Wait for a **new** `Configuration snapshot loaded` message in the
   [Service log](DEBUGGING.md#unified-logs) while Q is still held, with at least
   500 ms elapsed since key-down. Then release Q. The fixture must stay visible
   and frontmost. Its `keys.log` must show no `down 12` (including repeats) or
   `up 12` from the held chord.
3. Let go of Fn and Shift, then tap plain Q. The fixture must log exactly
   one `down 12` and one `up 12`. Hold Fn+Shift+W and release W after 500 ms
   to verify that the replacement binding hides the fixture.
4. Restore the Q configuration and repeat with a replacement that disables
   the only workflow instead of rebinding it. Expect the same visibility and
   Q event results: the Service must keep intercepting the owned key pair
   until release even with no replacement keyboard binding.

### Two-chord keyboard activation

In a copy of `SavedWindowFocusWorkflow.json`, add this to `window-stack`:

```json
"keyboardSequenceActivation": {
  "chords": [
    { "keyCode": 12, "modifiers": ["control", "option"] },
    { "keyCode": 1, "modifiers": ["control", "option"] }
  ]
}
```

Use a disposable app with overlapping windows and keys that aren't already
bound in v3 or macOS. With the approved copy loaded, Control–Option–Q then
Control–Option–S should move focus once. The first key, a wrong second key,
and a second key pressed after 750 ms must not run the workflow. Hold Q long
enough to repeat, then press S after 750 ms: the repeats must not refresh the
deadline. Repeat with an app switch or config reload between the two chords.
Verify both chords still reach the test app. Give `previous-in-stack` a
single chord equal to the prefix and reload: only the single chord should run.

### Three-chord activation

In a separate copy of that configuration, append
`{ "keyCode": 2, "modifiers": ["control", "option"] }` to `chords`. In
the disposable app, Control–Option–Q, then S, then D should cycle focus
only on D, with up to 750 ms between each pair of chords. Verify all three
chords pass through. Try Q then S without D, a wrong final chord, and a final
chord after the timeout: none should run.

For the app-scoped leader variant below, Q then S must stay suppressed
while the Service waits for D. A match consumes all three chords. On
mismatch, timeout, or reload after S, expect one balanced down/up pair
for Q and then S, and no replayed repeats. Switching apps after S must
drop the whole buffered prefix.

### App-scoped leader key

Use a signed Service with Accessibility and Input Monitoring approved. The
fixture below logs delivered key-downs, key-ups, repeats, and focus changes.
It does not install an event tap or require input permissions.

From the repository root:

```sh
scratch="$(mktemp -d "${TMPDIR:-/tmp}/kc-leader.XXXXXXXX")"
fixture="$scratch/Keyboard Fixture.app"
mkdir -p "$fixture/Contents/MacOS"
plist="$fixture/Contents/Info.plist"
plutil -create xml1 "$plist"
plutil -insert CFBundleIdentifier -string com.zenangst.kc-keyboard-fixture "$plist"
plutil -insert CFBundleName -string 'Keyboard Fixture' "$plist"
plutil -insert CFBundleExecutable -string Fixture "$plist"
plutil -insert CFBundlePackageType -string APPL "$plist"
swiftc -swift-version 6 -parse-as-library v4/Scripts/KeyboardActivationSmokeFixture.swift \
  -o "$fixture/Contents/MacOS/Fixture"
codesign --force --sign - "$fixture"
open -n --stdout "$scratch/keys.log" "$fixture"
```

In the two-chord configuration above, set `leaderKey` to `true` and
`bundleIdentifier` to `com.zenangst.kc-keyboard-fixture`. Load that copy
before starting. Use physical keys and check only the new trace lines for
each case; the initial `focus` lines come from fixture setup.

| Case | Expected trace |
| --- | --- |
| Control–Option–Q then Control–Option–S within 750 ms | One `focus` change; no `down` or `up` for Q (12) or S (1). |
| Q chord alone, held past 750 ms | Exactly one `down 12` and one `up 12`; no repeats or focus change. Releasing the held key does not add an `up` line. |
| Q chord then Control–Option–W within 750 ms | One balanced pair for Q and one for W (13); no focus change. |
| Reload within 750 ms with Q still held; then release and press S | One balanced pair for Q; no extra Q repeat or release. S passes through without a focus change. |
| Switch apps by mouse within 750 ms with Q still held; then release and press S | No Q event in either app and no focus cycle. S passes through in the destination. |

For the app-switch case, give the peer its own bundle identifier so macOS
treats it as a separate app:

```sh
peer="$scratch/Keyboard Peer.app"
ditto "$fixture" "$peer"
plutil -replace CFBundleIdentifier -string com.zenangst.kc-keyboard-peer "$peer/Contents/Info.plist"
plutil -replace CFBundleName -string 'Keyboard Peer' "$peer/Contents/Info.plist"
codesign --force --sign - "$peer"
open -n --stdout "$scratch/peer.log" "$peer" --args --peer
```

Start in a **Keyboard Fixture** window and click
a **Keyboard Peer** window without releasing Q. Release Control and Option
before clicking so macOS does not treat it as a Control-click. If needed,
rearrange the windows so both titles are visible. Ignore the focus line from
the click itself.
Both fixture windows show the key instructions; follow one case at a time.
Use `/usr/bin/say` for the ready signal, each timed action, and completion.
Quit both fixture instances and the test Service before removing the scratch
directory.

### Ordered keyboard activation

In a copy of `SavedWindowFocusWorkflow.json`, add an explicit
`keyboardActivation` to `window-stack` and give it two stack cycle commands
with distinct IDs. For interruption checks, set the first command's
`meta.delay` to `2000` (milliseconds) and keep the workflow serial. Use
four overlapping windows in one disposable app.

- With `requiresActivationReview` set, the chord must not move focus. After
  approval, one press moves focus twice in order; holding the chord must not
  start another run.
- During the delay, reload the configuration with a different chord. The
  first focus change stays, the second never runs, and the old chord stops
  working.
- In separate runs, switch apps or quit the Service during the delay. The
  second step must not run. On app switch, the Service logs `workflowFailed`.
- Bind `previous-in-stack` to a different chord and verify both chords run
  their own workflows. Assign a third eligible workflow the `window-stack`
  chord with its modifiers in reverse order. Reload: the conflicting chord
  must do nothing, and the independent chord must still run. Remove the
  conflict and verify the original chord works again.
- Give two eligible workflows the same chord, adding the exact
  `keyboardActivation.bundleIdentifier` of one disposable app to only one
  workflow. Verify that app runs the scoped workflow and another app runs
  the global one. Add a second binding scoped to the first app and reload:
  neither workflow should run there, but the global binding should still
  run in the other app. Clear the conflict and verify the scoped run returns.

### Editor: create and run a workflow without `kc`

For isolated UI development, run `./dev_ui.sh` from `v4/`. The full Debug
Editor reads and writes a disposable workflow file under
`WorkflowEditor/.build/window-focus-dev/editor-home`, not your live configuration.
It cannot import or run workflows through the Service. Use `./dev_ui.sh --restart`
to quit and relaunch this checkout’s **Workflow Editor Dev** without resetting its
fixture. Save any open drafts first. To quit the app, restore the original
fixture, and relaunch in one go, run `./dev_ui.sh --reset --restart`. If the
app is already closed, `./dev_ui.sh --reset` is enough.

Use `./dev_ui.sh --playground` for the in-memory **Window Focus Dev** playground.
Choose **Window Focus** or **Text** in the Feature picker, then edit
`WindowFocusFields.swift` or `TextCommandFields.swift` under
`WorkflowEditor/Sources/FeatureViews/` to check live reload without restarting.
Switch between features and confirm that each keeps its own draft. With
InjectionNext installed in `/Applications`, both apps use its bundled watcher
whether or not the menu-bar app is running.

Use the signed bundle in a disposable macOS account or VM. Start the Service
without `--configuration` (overrides are read-only), grant it Accessibility
and Input Monitoring, and relaunch. Open **Edit Workflows…**. Check that opening
the Editor alone does not create a workflow file.

1. Use **Add Workflow** to create **Next Window**. Select the workflow and
   verify the command appears below its shortcut section. Change the action
   to Previous Window and back, saving each change. Use **New Command → Window**
   in a separate disposable workflow to check that an added command appears
   without replacing the existing one.
   Add **Insert Text** to a separate disposable workflow, save a multiline
   draft, and reopen it to check that the exact text was saved. Edit the
   draft again and cancel to confirm the saved text stays unchanged.
2. Assign one unused chord. Try assigning that same chord to another eligible
   workflow in the same scope; confirm the conflict is shown before saving.
   Cancel the conflicting draft and verify the original binding remains.
3. Open **Review Activation…**, approve the configuration, and put two
   disposable windows from the same app on the current Space. Invoke the
   chord and verify focus changes to the other window. Before approval,
   the chord must not run. Approval itself must not change focus.
4. Repeat using only keyboard navigation and then with VoiceOver. Verify the
   key and modifier controls, Save and Cancel, pending approval and conflict
   messages, and the selected workflow after saving. Report which step is
   unreachable or unclear rather than treating a successful save as a pass.
5. Disable the workflow and verify it keeps its shortcut but no longer runs.
   Re-enable it and check that it still needs activation review before running.
   Remove the ordinary shortcut and confirm it stays gone after reopening.
   Cancel a command removal once, then confirm it and check that only the
   selected command disappeared.

### Keyboard modes

Use the same chord for an ordinary workflow and a `keyboardModeActivation`
workflow with a different observable focus effect. Verify the ordinary
workflow runs before `kc command run mode.set layout` and after
`kc command run mode.clear`; the mode workflow runs only while `kc status`
reports `layout`. Add an app-specific binding in that mode and repeat the
app precedence and conflict checks above. Reload the configuration with
the mode active and verify ordinary bindings resume.

### Debug window-ID smoke test

Run this read-only check from the repository root. Set `pid` to the PID of a
running app with an open window. Grant Accessibility to the exact Debug bundle
if the log says `Accessibility trusted: false`; the check does not prompt.

```sh
app="$(v4/Scripts/build-app.sh)"
open -g -n -W "$app" --args --smoke-window-id "$pid"
log show --last 1m --style compact \
  --predicate 'subsystem == "com.zenangst.keyboardcowboy.v4" AND category == "WindowIDSmoke"'
```

The result reports AX windows, matching CG owners, lookup misses, IDs absent
from the fresh CG snapshot, and wrong owners. It does not log individual IDs
or titles, raise a window, or post input. Repeat after closing a window or
changing Spaces. A match verifies ownership in the current snapshot, not that
the window is on the active Space or that the association remains valid later.
Release builds do not recognize this launch option.

### Debug next-window smoke test

For an automated check, grant Accessibility to the signed Debug bundle, then
run `v4/Scripts/smoke-next-window.sh` from the repository root. This opens a
disposable AppKit fixture with three windows at identical positions. It checks
cycling and wraparound, prefers the last focused window for Previous Window,
and falls back to reverse cycling when that window is minimized. It also
checks that a lone eligible window keeps focus and a restored window rejoins
the cycle.
The fixture briefly takes focus; leave it frontmost until the script finishes.
Pass the bundle path as the only argument to test a different signed Debug
artifact. The script prints the macOS version and exits nonzero on failure.

Use `v4/Scripts/smoke-next-window.sh --spatial [app-path]` to check center
focus, two top-left presses on overlapping windows (Focus Behind), and rightward
focus from both unequal left windows to a target at the top, middle, and bottom.
On a display with at least 1010×770 visible points, it also checks all 16 hops
around a nine-window grid and out-and-back from its center in all four directions.
The smoke operation only targets the fixture process and checks actual AppKit
key-window changes. Keep at least 880×540 visible points on the starting screen
and leave the fixture frontmost during the spoken cues.

For required cross-display verification, run
`v4/Scripts/smoke-next-window.sh --multi-display [app-path]`. This exits nonzero
unless two separate displays can fit three windows along both facing edges.
It verifies all three crossings in both directions for the connected layout,
using actual window positions to predict the next row or column. Rearrange
the displays and rerun to cover a different axis.

Use `v4/Scripts/smoke-next-window.sh --cross-app [app-path]` for app-to-app
focus. Right must activate the disposable peer app and make its target
window key instead of its previously focused decoy; Left must return to the
original app and window. The smoke limits selection to the two fixture
processes and requires at least 920×590 visible points.

Use `v4/Scripts/smoke-next-window.sh --stack [app-path]` to verify that
Cycle Window Stack follows three overlapping windows across apps, including a
compact window, wraps in both directions, and skips the compact window after
it closes mid-cycle. It opens and closes disposable fixture windows.

To check moves mid-cycle, start with three overlapping disposable windows.
Move one clear of the others, refocus a window still in the stack, and use
`kc command run window.focus.cycle-stack` and
`kc command run window.focus.previous-in-stack`. The moved window should
be skipped in both directions. Drag it back to overlap at least half the
smaller window's area, refocus a member, and verify it rejoins without
reordering the other windows.

Use `v4/Scripts/smoke-next-window.sh --space-ring [app-path]` to verify
current-Space Next and Previous cycling across the same disposable
apps. A single session performs five moves; the fixture verifies the exact
key-window sequence and that a minimized decoy stays minimized. This mode
does not switch Spaces.

For a manual Space round trip, prepare a second empty desktop on the same
display, then run `v4/Scripts/smoke-next-window.sh --space-switch [app-path]`
from the original desktop. Keep both fixture apps on that desktop (not
assigned to all desktops). Follow the spoken cues to switch away and back;
if needed, click the original fixture window on return. The focus session resets
automatically on Space-change notifications. The smoke checks that the fixture
windows are no longer on-screen while away, and verifies that Previous uses
fresh ring order after returning. Each transition has a 45-second timeout.

If you use yabai, add a fixture-only rule before launching the smoke test so
yabai does not tile the test windows:

```sh
yabai -m rule --add label=kc-smoke-fixtures app='^(Center Fixture|Next Window Fixture|Next Window Peer)$' manage=off
```

This rule lasts until yabai restarts. To remove it sooner, run
`yabai -m rule --remove kc-smoke-fixtures`. It isolates the fixtures from
tiling; it does not guarantee that the smoke test passes.

The same rule covers the standalone Fill timing probe. Run
`v4/Scripts/smoke-window-fill.sh` from an Accessibility-trusted terminal and
leave the disposable fixture frontmost until the probe finishes. It compares
AX readback and Core Graphics bounds across several delays. The shorter
samples are diagnostic; the 500 ms controls and the bounded CG-settling
checks must reach the expected frames.
The settling checks exercise the Window Management Fill API and verify the
result against the fixture's own window ID in Core Graphics. They also
switch focus to a second fixture window after the move and verify that
neither window is resized. Pass `secondary` to run just those checks on
the first extended display after the primary. The probe prints that display's
AX bounds. Set `CONFIGURATION=release` to exercise the optimized feature
build. The fixture also checks that directional Move preserves the window's
size, that top-leading Grow and Shrink reverse each other, and that shrinking
at a display edge preserves the opposite edges and reports any fixture
minimum-size clamp. It also verifies a position-only Center toggle,
explicit Fill restore from a centered frame, and a Fill toggle round trip
from a frame near a display edge.
The unrestricted fixture also checks a bottom-trailing Anchor snap and
cycles through all three size bands. A top-edge cycle in a smaller snap
area checks that Anchor honors the fixture's known minimum height and
can continue cycling when the app clamps a band without a supplied minimum.
The standalone repeat session also checks that resetting starts a fresh snap.
With exactly two displays it checks both centered and proportional
display-transfer round trips. The test does not run the Service or a saved
workflow.

To smoke-test native Dynamic Quarters, put exactly four disposable,
unmanaged Finder windows on the second display in the current Space, with
no other windows on that display. Leave one focused and run from the
repository root without switching foreground apps:

```sh
KC_TILING_DYNAMIC_SMOKE=1 swift test --package-path v4/Features/Window \
  -c release --filter liveDynamicQuarters
```

The runner needs Accessibility permission. It rearranges the windows, seeds
native Quarters, then switches focus between tiles and checks both Dynamic
Quarters directions. It leaves the resulting layout in place.

To smoke-test another app manually:

Build the Debug app as above and grant it Accessibility. Put at least two
ordinary windows of the same test app on the current Space, set `pid` to that
app's PID, and leave it frontmost when running the command (for example, run
it from a separate terminal session without bringing the terminal forward):

```sh
open -g -n -W "$app" --args --smoke-next-window "$pid"
log show --last 1m --style compact \
  --predicate 'subsystem == "com.zenangst.keyboardcowboy.v4" AND category == "WindowFocusSmoke"'
```

Run repeatedly to check that the same windows cycle and wrap. The command
raises at most one window, only if the specified app is still active and the
current and target windows are still verified on-screen. With one eligible
window or a different active app, expect `Next window focus succeeded: false`.
When a cycle fails, compare the fixture's before, expected, and actual key
window IDs with the Service log. `Cycle ... skipped` identifies a failed
precondition. After `AX accepted raise`, the Service waits briefly to verify
that the exact target is focused and still on-screen. The fixture independently
checks which window became key.
It does not activate an app, post input, or cache window IDs. Standard Release
builds do not recognize this launch option.

To test Previous Window, replace the launch arguments with
`--smoke-previous-window "$pid" "$current_id" "$previous_id"`. The history IDs
are supplied explicitly because each smoke invocation is a new process.
Omit both IDs to test reverse cycling without history.

#### Opt-in Window Focus validation build

The Window Focus library exposes native execution in standard Release, where
the Service can run saved Window Focus workflows through `kc`. To run
the separate signed Window Focus fixtures, build an optimized,
hardened-runtime bundle with the smoke entry points enabled.
Set `developer_id` to your Developer ID Application signing identity:

```sh
app="$(CONFIGURATION=release WINDOW_FOCUS_VALIDATION=1 SIGNING_IDENTITY="$developer_id" v4/Scripts/build-app.sh)"
v4/Scripts/smoke-next-window.sh "$app"
```

The candidate is under `v4/Service/.build/app/window-focus-validation/`. It
contains only the next-, previous-, and spatial-focus smoke commands, not the other
Debug commands.
Grant Accessibility to the exact candidate if needed. Notarization is not
required for this validation. Keep this artifact separate from builds intended
for distribution; notarize the app when it is ready to ship.

## Accessibility and capture

### Debug hit-test smoke check

From `v4`, build the Debug app and grant that bundle Accessibility access.
Then run:

```sh
open -g -n -W 'Service/.build/app/debug/Keyboard Cowboy.app' --args --smoke-hit-test
log show --last 1m --style compact \
  --predicate 'subsystem == "com.zenangst.keyboardcowboy.v4" AND category == "HitTestSmoke"'
```

Move the pointer over a known control within five seconds of launch. The
check logs the AX point and role, not the control's title or contents. Try
a button on the primary display, then repeat on a secondary display arranged
to the left or above it. Check that the role matches the control and that
the corresponding coordinate is negative on the secondary display. For a
control that exposes geometry, its AX frame should contain the pointer.

### Debug Command-click capture smoke check

From `v4`, grant the packaged Debug Service Accessibility and Input
Monitoring, then run:

```sh
open -g -n -W 'Service/.build/app/debug/Keyboard Cowboy.app' --args --smoke-capture
log show --last 1m --style compact \
  --predicate 'subsystem == "com.zenangst.keyboardcowboy.v4" AND category == "CaptureSmoke"'
```

Command-click a harmless control within 15 seconds. The Service suppresses
the click and logs the control’s role and frame, not its title or contents.
Press Escape to cancel. The smoke instance stops its tap and quits after one
result, cancellation, disruption, or timeout.

Add `--show-in-editor` after `--smoke-capture` to open a read-only preview
in a separate bundled Debug Editor instance. The Service stops the capture tap
before opening the preview and passes only the role and frame, not an AX handle.

### Debug UI-element activation smoke check

With the packaged Debug Service trusted, focus a Safari window with its
sidebar hidden. Run from `v4` without bringing the terminal to the front
(or add `sleep 5;` before `open` and switch back to Safari):

```sh
open -g -n -W 'Service/.build/app/debug/Keyboard Cowboy.app' --args --smoke-ui-element
log show --last 1m --style compact \
  --predicate 'subsystem == "com.zenangst.keyboardcowboy.v4" AND category == "UIElementSmoke"'
```

The check matches an English Safari button whose Accessibility title or
description contains `Sidebar` or `sidebar`. Expect the sidebar to open and
`UIElement activated: true` in the log. Append `--miss` for a nonmatching predicate;
it should log `UIElement activated: false` without changing the window.

If the button does not activate, append `--inspect` instead and hover over
**Show Sidebar** within five seconds. This read-only mode reports whether
the hovered role and label match the predicate and whether the focused-window
search found it. It does not log the label itself.

For the click-and-restore path, run the same `open` command with
`--smoke-static-text` instead. Keep the **Static Text Click Smoke Test** window
focused and move the pointer outside it within five seconds. Hold the pointer
still until the window reports the result. A pass shows `Clicks: 1` and confirms
that the pointer returned to its original position. Close the window to exit.

Append `--mouse-post left`, `--mouse-post right`, or `--mouse-post double`
to exercise Mouse event posting in the same fixture. A pass also verifies
the delivered mouse button and click state.

### Debug text-range geometry smoke check

Focus a disposable TextEdit document, select some text, then run from `v4`:

```sh
open -g -n -W 'Service/.build/app/debug/Keyboard Cowboy.app' --args --smoke-selected-text --bounds
log show --last 1m --style compact \
  --predicate 'subsystem == "com.zenangst.keyboardcowboy.v4" AND category == "SelectedTextSmoke"'
```

Repeat with an empty selection. The log reports the AX screen bounds and
whether the range is a caret. This mode does not read the text or post clicks.

For Xcode, focus a source editor with a selection and use `--xcode-anchors`
instead of `--bounds`. The log reports the leading, center, and trailing
target points without editing the document or posting clicks.

### Saved Stage Manager Next/Previous (physical check)

Use a disposable session with two Stage Manager groups on the same Space.
In the active group, open at least three windows larger than 300 × 200 points
across two apps. Leave another large window in the other group. Run the two
saved commands manually from a surface that keeps the source app frontmost.

1. Run Next repeatedly. Verify the focused window (including its owner),
   wraparound, and whether the other group stays out of the cycle. This is a
   check of the legacy visibility heuristic on this OS, not a membership guarantee.
2. Click a different eligible window, then run Previous: focus should return
   to the window you just left. Close or minimize that predecessor and repeat;
   Previous should fall back to the preceding surviving ring entry.
3. Close or minimize windows while cycling. Windows gone before selection
   should drop out of the ring; a window that disappears after selection
   should not be replaced mid-attempt. Separately, add a delay to the saved
   command and switch apps during it: the command should leave focus alone.
   Switch Spaces and confirm old focus history is not reused.
