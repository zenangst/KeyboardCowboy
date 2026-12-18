# `kc` command reference

[Service setup](README.md) · [Connection troubleshooting](DEBUGGING.md#kc-connection-and-configuration) · [Window Focus smoke test](SMOKE_TESTS.md#saved-and-direct-window-focus)

## Usage

Use the bundled binary or [put it on `PATH`](README.md#put-kc-on-path).
Start the v4 Service first; `kc` does not launch it. The command syntax is:

```text
kc status [--json]
kc display list [--fields <name,name,...>] [--json]
kc display list --space <space-id> [--json]
kc display list --window <window-id> [--json]
kc display get <display-id|current|index:N|first|last|prev|next|north|east|south|west|mouse> [--json]
kc space list [--fields <name,name,...>] [--json]
kc space list --display <display-id> [--json]
kc space list --window <window-id> [--json]
kc space get <space-id|current|index:N|first|last|prev|next|mouse> [--json]
kc window list [--all] [--fields <name,name,...>] [--json]
kc window list --display <display-id> [--json]
kc window list --space <space-id> [--json]
kc window get <window-id|current|mouse> [--json]
kc window get <window-id> --fields <name,name,...> [--json]
kc window focused [--json]
kc workflow list [--json]
kc workflow run <workflow-id> [--detach] [--run-id <uuid>] [--json]
kc run status <run-id> [--json]
kc run cancel <run-id> [--json]
kc command list [--json]
kc command run <command-id> [--detach] [--run-id <uuid>] [--json]
kc command run open.app <bundle-id> [--switch-space] [--json]
kc command run open.app.in-space <bundle-id> [--json]
kc command run app.close|app.hide|app.unhide <bundle-id> [--json]
kc command run window.focus.last [--across-spaces] [--json]
kc command run open.url <http-or-https-url> [--app <bundle-id>] [--json]
kc command run open.file <absolute-path-or-file-url> [--app <bundle-id>] [--json]
kc command run text.insert|text.paste|text.type <text> [--json]
kc command run shortcut.run <uuid> [--output] [--json]
kc command run mode.set <mode-id> [--json]
kc command run mode.clear [--json]
kc command run space.next|space.previous [--wrap] [--json]
kc command run space.back [--json]
kc command run space.desktop <number> [--json]
kc command run window.move.to-desktop <number> [--json]
kc command run system.notifications.dismiss [--json]
kc command run system.notifications.open [--json]
kc command run system.notifications.openDetails [--json]
```

`kc --help` works without the Service. To run `kc` via SwiftPM, use these
examples from the repository root:

```sh
swift run --package-path v4/CLI kc workflow list --json
swift run --package-path v4/CLI kc workflow run window-stack --json
swift run --package-path v4/CLI kc workflow run keyboard-sequence --json
swift run --package-path v4/CLI kc command run window.focus.cycle-stack --json
swift run --package-path v4/CLI kc command run window.fill --json
```

## Display and Space inventories

```sh
kc display list --json
kc space list --json
```

`display list` reads online Core Graphics displays. `displayList.displays`
contains each display's numeric `id`, optional `uuid`, and `frame` in
global Core Graphics coordinates. Core Graphics display IDs are not
display indexes or persistent hardware identifiers.

On macOS 27, `space list` reads `spaceList.groups` in macOS's reported
order, including Spaces without windows. Each group has a
`displayIdentifier`, optional Core Graphics `displayID` and `displayUUID`,
optional `currentSpaceID`, and its ordered `spaces`. Space rows report raw
`id`, optional `uuid` and raw `type`, a per-group `desktopNumber` where
known, and optional `isFullscreen` and `isVisible`. A visible Space on a
display is not necessarily the globally focused Space. A shared Space
group can lack a Core Graphics display ID. A successful empty list is distinct
from `spaceQueryUnavailable`, which includes unsupported macOS versions.
Neither query needs Accessibility or changes focus or Spaces.

Plain output is tab-separated, with no header and empty columns for
unknown values. Display columns are ID, UUID, x, y, width, and height.
Space output has one row per Space: display identifier, display ID,
display UUID, current Space ID, Space ID, Space UUID, type, desktop
number, fullscreen, and visible. Use JSON to preserve empty groups.

Use `display get` or `space get` with an ID from the inventory to narrow
the existing response to one display or Space. The Space reply retains
its group context. `space list --display` returns the matched managed
group, including empty Spaces. These arguments are native numeric IDs,
not desktop numbers or display indexes. `queryTargetNotFound` means the
ID is absent. `queryMembershipUnavailable` means the Service couldn't
establish the relationship, for example when displays share a Space
group that cannot be mapped to an individual display.

`display list --space` reports the display that owns the Space.
`space list --window` reports all known Spaces containing the window,
grouped in native order; a window known to have no memberships returns
an empty list. `display list --window` returns one display only if all
reported memberships resolve to that same online display. These
reverse lookups require macOS 27, work with off-screen windows, and do not need
Accessibility. They do not pick a display based on the window's frame.

On macOS 27, `display get current` reports the active menu-bar display,
and `space get current` reports the globally active Space. These are not
the display under the pointer or an arbitrary visible Space. If the
Service cannot verify a stable native result, it returns
`queryCurrentUnavailable` rather than guessing.

`display get index:N` uses the one-based native managed-display order.
An online display that macOS doesn't include in this order (such as a
mirror) can still appear in `display list` without having an index.
`space get index:N` uses the one-based Mission Control order across
displays, including fullscreen Spaces. These lookups require macOS 27
and return `queryOrderUnavailable` if the Service cannot verify the
order. A known order with no such index returns `queryTargetNotFound`.
Bare numbers still select native IDs. Space indexes are not the
per-display desktop numbers used by `space.desktop`; indexes can change
when displays or Spaces are rearranged.

`display get first` and `last` select the ends of native display order;
`space get first` and `last` select the ends of Mission Control order.
`prev` and `next` select a neighbor of the verified current display or
Space, without wrapping. Space neighbors can cross displays. An unknown
current item returns `queryCurrentUnavailable`; a known edge with no
neighbor returns `queryTargetNotFound`. These lookups do not switch
displays or Spaces.

On macOS 27, `display get north|east|south|west` selects the nearest
active display in that direction from the verified menu-bar display.
Displays must overlap on the perpendicular axis; equal edge distances
keep Core Graphics order. A known edge returns `queryTargetNotFound`.

`display get mouse` selects the display containing the pointer.
`space get mouse` selects that display's current Space (macOS 27), not
the globally active Space. `window get mouse` requires Accessibility:
it hit-tests once at the pointer and verifies the window ID and owner
against on-screen Quartz data. It does not check or change focus.
Ambiguous displays (including overlapping mirrors), unlinked Space
groups, and unverifiable window hits return `queryPointerUnavailable`
instead of falling back. These selectors reuse the existing inventory
response shapes and require a Service that supports them.

## Window queries

`kc window list` lists on-screen WindowServer windows on all displays, in
front-to-back order. `--all` includes off-screen windows, such as those on
other Spaces. The inventory includes overlays and panels; it is not filtered
to the windows eligible for focus commands.

```sh
kc window list --json | jq '.windowList.windows[] | select(.layer == 0)'
kc window list --all --json | jq '.windowList.windows[] | select(.bundleID == "com.apple.finder")'
kc window focused --json | jq -r '.windowList.focusedWindowID // empty'
```

Rows contain the WindowServer `id`, owner `pid`, `app`, optional `bundleID`,
`layer`, `isOnScreen`, and `frame` (`x`, `y`, `width`, `height` in global points
with a top-left origin). On macOS 27, `spaceIDs` contains Space IDs, not desktop
numbers, when the system reports membership. IDs describe a snapshot and may
become stale. Window titles are not returned.

`window focused` returns at most one row and requires Accessibility. `window
list` does not require it, but `focusedWindowID` is omitted when the Service
cannot verify the focused window. Plain output is tab-separated ID, PID, and
application name.

`window get` looks up a native window ID, including off-screen windows.
`window list --space` and `--display` use reported Space membership, not
frame coordinates, and already include off-screen windows. Don't combine
them with `--all`. A window on multiple Spaces appears at most once per
query. A Space known to have no matching windows returns an empty list;
unknown membership returns an error rather than an incomplete list.
`window get current` returns the verified focused window and requires
Accessibility. If focus cannot be verified, it returns
`queryCurrentUnavailable`; the existing `window focused` command can still
return an empty list. `current` applies only to the plain `get` forms;
`window get --fields` and list filters still take explicit IDs.

### Single-window field selection

```sh
kc window get 42 --fields id,app,spaceIDs,displayID --json
kc window get 42 --fields canMove,canResize --json
```

The projection returns `windowDetails` with the native window `id` and
a `fields` object containing exactly the requested keys. Unavailable
optional values are `null`. If a requested `pid`, `app`, `frame`, or
`layer` cannot be read, the query fails. Without `--json`, each requested
field is printed in request order as its name, a tab, and its JSON value.
The unprojected `window get` and both window lists are unchanged. Services
without projection support return `unsupportedMethod`; Services that support
projection return `invalidRequest` for field names they don't recognize.

Available fields: `id`, `pid`, `app`, `bundleID`, `frame`, `layer`,
`isOnScreen`, `spaceIDs`, `displayID`, `alpha`, `isAppHidden`, `isMinimized`,
`canMove`, `canResize`, `role`, `subrole`, and `title`.

On macOS 27, `displayID` is a native UInt32 display ID when all reported Space
memberships resolve uniquely to the same online managed display, as with
`display list --window`. It is `null` for empty, unavailable, or ambiguous
membership. It uses neither the window frame nor Accessibility, and `spaceIDs`
still reports the native membership even if the display cannot be verified.

WindowServer alpha is not a measure of occlusion.
`isAppHidden` is the owning app's Hide state; `isMinimized` is a separate
Accessibility attribute for the window. Neither is inferred from
`isOnScreen`. `canMove` and `canResize` report whether Accessibility allows
setting the verified window's position and size, respectively. `false` means
the attribute is confirmed to be read-only. These fields and `title` are read
only when explicitly requested.

If an Accessibility read fails, access is denied, the window's identity cannot
be verified, or the AX worker is busy or exceeds the query's 750 ms enrichment
budget, unavailable AX fields are `null`. Native fields are still returned.

### List field selection

Add `--fields` after the list's existing filter (if used) and before `--json`:

```sh
kc display list --fields id,index,hasFocus,spaceIDs --json
kc space list --display 1 --fields id,index,hasFocus,isVisible --json
kc window list --space 42 --fields id,app,spaceIDs --json
```

The Service returns only the selected columns in `inventoryProjection.rows`,
in inventory order. Each Space is one row, including Spaces with no
windows. Empty groups do not produce rows; use unprojected `space list`
if group structure matters. Optional values that are missing are `null`.
Plain output has one tab-separated line per row with JSON values in
request order and no header. Existing unprojected lists are unchanged.

| List | Fields |
| --- | --- |
| Display | `id`, `uuid`, `frame`, `index`, `hasFocus`, `spaceIDs` |
| Space | `id`, `uuid`, `type`, `desktopNumber`, `isFullscreen`, `isVisible`, `displayIdentifier`, `displayID`, `displayUUID`, `currentSpaceID`, `index`, `hasFocus` |
| Window | `id`, `pid`, `app`, `bundleID`, `frame`, `layer`, `isOnScreen`, `spaceIDs` |

On macOS 27, `index` is the one-based position used by `get index:N`: native
arrangement order for displays and Mission Control order across displays for
Spaces, including fullscreen Spaces. Filtering does not renumber rows, and
requesting `index` does not reorder them. The value is `null` if the order
cannot be verified or the row is not in that order (for example, a mirror
follower omitted from the display order).

`hasFocus` uses the same verified identity as `get current`: the display with
the globally active menu bar or the globally active Space. It is `true` for
that row, `false` for other rows, and `null` when the current identity cannot
be verified. A Space can be visible on its display without having global focus.

For displays, `spaceIDs` reports the raw managed Space IDs in native group
order, including fullscreen Spaces. Display filters still report the display's
whole group. An empty verified group returns `[]`; unavailable or ambiguous
membership returns `null`.

List field selection does not look up Accessibility metadata or titles.
Use `window get --fields` for an individual window's AX fields. Services
without projection support return `unsupportedMethod`. Services that support
projections but do not recognize a requested field return `invalidRequest`.
`kc` does not fall back to an unprojected list.

## Status and saved workflows

`status` reports the Service version, configuration state, and whether a
snapshot exists. `workflow list` reports scoped IDs, names, and configured
enabled state in saved order. It reads the Service's snapshot, not the file.
No snapshot returns `noConfigurationSnapshot`; a retained list after a
reload failure is marked `isStale`. An empty loaded configuration returns
an empty list.

`kc status --json` also reports `status.remapping`. `requested` is the
effective global setting (including a launch override), `tapEnabled` is the
current shared remapping tap state, and `tabOptedIn` is the Tab preset's
opt-in for this launch. `tabInactiveReason` gives a reason code when inactive,
such as `notOptedIn`, `secureInput`, or `interrupted`. Older services omit
`remapping`; a missing field means the runtime state is unknown.

While the Tab preset is opted in, `tabLastOutcome` reports only the latest
attempt. `noTabCallback` means no Tab reached the preset since opt-in; the tap
bypasses the Service's signed or same-process input. `noInitialDown` means
only a release or repeat reached the preset. `rejectedStale`,
`rejectedModifiers`, `rejectedTarget`, `rejectedBlocker`, and `rejectedOwnership`
describe why an initial down wasn't claimed. A claimed attempt can be
`cancelled`, or its action `queued` then `dispatched`. `dispatched` means the
launch was requested or replacement Tab posted; it doesn't confirm visible UI.
A thrown launch error gives `launchFailed`. Opt-out clears the field.

From `v4/`, `swift test --package-path Service --filter TabPresetIntegrationTests`
exercises these decisions through a synthetic tap and fake action handlers.

`command run mode.set <mode-id>` selects one configured keyboard mode for
the current Service session. `command run mode.clear` returns to ordinary
bindings. `status` shows the selected mode (`keyboardModeID` in its JSON
payload when set). Configuration reload and Service restart reset the mode.
See [Keyboard modes](README.md#keyboard-modes) for binding syntax.

`workflow run` requires a unique workflow ID, an enabled workflow and group,
and an approved, current v4 snapshot. Supported commands include Window Focus,
Window Management, Window Tiling, Window Tidy, Fill All, Minimize All,
literal Open, plain app launches, text insertion, Apple Shortcuts, and fixed keyboard sequences.
The Service validates every
enabled step before starting, skips disabled steps, and runs supported steps
in saved order. An enabled unsupported or invalid step rejects the whole
workflow. An execution failure stops the run without undoing earlier effects.
Unlike v3, which could continue after a failed step, v4 skips later steps
after an execution error. A step that completes without an effect is not
an error and does not stop the workflow.
See `Scripts/Fixtures/SavedOrderedWorkflow.json` for a mixed workflow.

### Repeat Last Workflow

A fresh v3 import recognizes the standalone **Repeat Last Workflow** action.
Approve the import and run the saved workflow with `kc workflow run <workflow-id>`.
Previously imported opaque rows stay inert. An explicit ordinary single chord
can also run the action; its target must satisfy the existing keyboard
execution rules. Keyboard replay supports a single foreground Open App step
and reviewed Open Notification, Dismiss Notification, menu, window-focus,
Fill All, Minimize All and edge-resize workflows. Native Previous Space,
Last Focused Window, Previous Window in Space and Previous Window in App
also replay from the current focus. A resize targets the
currently focused window, including when four edges form one resize.
Standalone, untimed keyboard sequences can replay once per press; held
key edges and keyboard submissions do not qualify. These additional targets
require their own approved binding and must still match the current
application. Open Notification Details does not replace the remembered workflow.

The Service remembers one eligible saved workflow per process when it schedules
the run, even if that run later fails, is cancelled, or has no effect. Direct
commands, application triggers, nested workflows, and replays do not replace
the slot. Unrunnable workflows and workflows containing disallowed rows (even
disabled ones) do not replace it either.

Repeat Last returns `noOp` if the slot is empty. It runs the current saved target
with fresh focus, context, and variables. A keyboard replay is dropped if the
frontmost application changes between the Repeat press and dispatch, even
if the new process reuses the same PID. Any changed configuration clears
the slot; a failed reload blocks replay until the configuration recovers.

### Fixed keyboard sequences

`Scripts/Fixtures/SavedKeyboardSequenceWorkflow.json` is an explicit v4
example. A `keyboardSequence` command contains 1–32 physical macOS key
codes (0–127, excluding modifier keys), each with a `modifiers` array
of `command`, `control`, `option`, and/or `shift`. Use `[]` for an unmodified
key. Key codes select physical keys, not characters in the current layout.

Run sequences manually with `kc workflow run <workflow-id>`. No direct
arbitrary-key command or automatic trigger is provided, and legacy shortcuts
are not converted. The Service needs Accessibility and event posting access.
Workflows containing playback are pinned to the app frontmost at the start of
the run. Each sequence captures that app’s focused window and checks it before
every tagged down/up pair. If the target changes during playback, the run stops
and reports `workflowFailed`. Earlier pairs are not rolled back. macOS does
not acknowledge event delivery.

### Apps and URLs

```sh
kc command run open.app com.apple.TextEdit
kc command run app.hide com.apple.TextEdit
kc command run app.unhide com.apple.TextEdit
kc command run app.close com.apple.TextEdit
kc command run open.url 'https://example.com/'
kc command run open.url 'https://example.com/' --app com.apple.Safari
kc command run open.file '/tmp/notes.txt' --app com.apple.TextEdit
```

`open.url` accepts HTTP(S). `open.file` accepts a local `file:` URL, absolute
path, or quoted `~/` path. Both use the macOS default handler unless
`--app <bundle-id>` selects an installed app. If the selected app is missing
or rejects the destination, the command fails without falling back. Direct
destinations are literal. Plain opens do not need Accessibility or Automation.
Saved `applicationCommand` steps support
`open`, `hide`, `unhide`, and `close`. Saved app launches can use `background`,
`hidden`, `onlyIfNotRunning`, and `waitForAppToLaunch`.

Hide and unhide are no-ops when the app is already in the requested state.
Hide, unhide, and close are no-ops when the app isn't running; they reject
multiple running instances of the same bundle ID rather than choosing one.
Close is an ordinary quit request, not a force quit. An app may show a save
prompt or decline to exit. The Service cannot be closed, hidden, or unhidden
through these commands; use its Quit menu. Peek requires a physical
[keyboard activation](README.md#keyboard).

A saved `openCommand` supports the same destinations, optionally with an
installed app selected by bundle ID. A destination can use `$name` from an
earlier enabled step in the same workflow. Values are substituted once as
text, not URL-encoded as individual components. The resolved destination must
pass the same checks before the Service opens it. An invalid result fails
the workflow without opening it or running later steps. See
`Scripts/Fixtures/SavedShortcutOutputOpenWorkflow.json` for an example.
Opening the v4 Service itself opens its Workflow Editor instead of launching
another Service process.

Opening reports that macOS accepted the request; it doesn't guarantee a
window gained focus or a web page loaded. For an explicitly selected Safari
web app, an Accessibility-authorized Service prefers the last active window
on the current Space. It reuses that window directly if it already shows
the exact URL. If Safari sends the URL to another window, the Service tries
to bring forward the most recently focused window that shows the requested
URL. Safari ultimately chooses where to open it. No Automation permission
is needed for this preference.

For regular Safari, set `"reuseBrowserTab": true` on a saved `openCommand`
that explicitly selects `com.apple.Safari`. With Safari running, the Service
uses macOS Automation to select an existing tab with the exact resolved
HTTP(S) URL, including its path, query, and fragment. The Service opens the
URL normally after a confirmed miss, when Safari is not running, or if the
script cannot be created or compiled. If execution fails (including an
Automation denial) or the result is inconclusive, the workflow fails
without opening the URL again. This opt-in does not affect direct `kc`
commands, files, Safari web apps, or other browsers. Custom URL schemes
remain unsupported.

### Saved workflow context variables

Saved Text and Open steps can use `$PASTEBOARD`, `$SELECTED_TEXT`, and
document variables. The Service captures only the requested values at the
start of the workflow, before any steps run. Selection and document
capture require Accessibility; reading the pasteboard alone does not.
Direct `kc` arguments remain literal.

- `$PASTEBOARD` uses plain text from the general clipboard. If no plain
  text is available, Text leaves the placeholder as written and Open
  rejects a destination that needs it.
- `$SELECTED_TEXT` uses the focused element's Accessibility selection, or
  an empty string when there is no selection. Secure input is rejected;
  the Service does not simulate Copy or fall back to the clipboard.
- `$FILEPATH` uses the focused window's local document path as reported by
  macOS. Non-file URLs are not used.
- `$FILE` is the last path component, `$FILENAME` removes its final
  extension, and `$EXTENSION` is that extension without the dot.
- `$DIRECTORY` is the path's parent directory. `$CURRENT_WORKING_DIRECTORY`
  uses that parent for a file, or the directory itself for a directory
  document. It is not the terminal's working directory.

When no local document is available, Text leaves its document placeholders
as written and Open rejects a destination that needs them.

Captured values take precedence over workflow outputs with the same name.
They are substituted as text and are not expanded again or URL-encoded as
individual components. The v3 `$LAST_KEY` and `$LAST_KEY_CODE` variables
are not wired into the Service yet.

### Text insertion

With a disposable editable window focused, run one of:

```sh
kc command run text.insert 'hello'
kc command run text.paste 'hello'
kc command run text.type 'hello'
```

`text.insert` tries Accessibility selected-text insertion, falling back to
paste when that interface is not available. It does not retry a failed AX
write. `text.paste` uses the clipboard. `text.type` sends layout-aware key
pairs, with Unicode fallback. The Service checks the original app and window,
rejects secure input, and needs Accessibility and event posting access.

Paste restores the materialized items and types that were present before the
paste, including an empty clipboard, only while the Service still owns its
change count. A newer copy takes precedence. If the original clipboard
cannot be captured, paste does not replace it. On graceful shutdown, the
Service restores the clipboard if it still owns it, waiting out any
remaining portion of the 200 ms grace period after Paste was queued.
A forced exit can interrupt restoration.

Saved `textCommand` steps use `Instant`, `Paste`, or `Typing` and can opt
in to `insertEnter`. `$name` in saved Text can use a variable set by an
earlier step in the same workflow. A `$` with no matching variable name is
left unchanged, and inserted values are not re-expanded. Direct `kc` Text
arguments stay literal. To insert the text `--json`, use
`kc command run text.insert -- --json`; append another `--json` to request
JSON output. Typing is limited to 256 characters, saved input to 16 KiB
(including after expansion), and direct arguments to 2 KiB. Avoid passing
secrets on the command line.

### Apple Shortcuts

Use `shortcuts list --show-identifiers` to find a shortcut's UUID, then run
`kc command run shortcut.run <uuid>`. The Service invokes the installed
shortcut without needing Accessibility. The shortcut itself may prompt for
permissions or interaction. By default the run reports only the outcome.
Request stdout explicitly:

```sh
kc command run shortcut.run <uuid> --output
kc command run shortcut.run <uuid> --output --json
```

Plain mode writes the UTF-8 text without adding a newline. JSON includes
`commandOutput` alongside `commandRun`, with `""` for successful empty
stdout. A failed shortcut returns `commandFailed` without output. If the
shortcut succeeded but stdout isn't UTF-8 or the JSON response exceeds
1 MiB, `kc` reports `shortcutOutputUnavailable` or `responseTooLarge`
respectively. In either case the shortcut has already run. An older Service
rejects `--output` before launching the shortcut. An IPC timeout does not
imply that the shortcut stopped.

Saved `runShortcut` steps can use a UUID or an exact legacy name. A legacy
name must match exactly one installed shortcut; missing or ambiguous matches
fail the workflow. A failed shortcut prevents later steps from running.
Set a saved step's `meta.variableName` to let later Text steps use its
output. As in v3, the value is the saved command name, a space, and stdout
with leading and trailing newlines removed. If stdout is unavailable, the
value is just the command name. Saved workflow runs do not export variables
or Shortcut stdout to `kc`.

### Saved AppleScript

An approved workflow can run a regular inline AppleScript through
`kc workflow run`. Its source is literal. Set the step's `meta.variableName`
to pass the result to a later Text step; saved workflow runs do not return
that value to `kc`. Script errors stop the workflow. Cancelling a run can
prevent later steps, but does not interrupt an AppleScript already executing.
File-backed scripts, shell, JXA, and automatic triggers are not supported by
this route. There is no direct script command in `kc`.

### Saved Mouse, Menu Bar, and Activate Last Application

These steps run in approved manual workflows, not as direct `kc` commands
or automatic triggers:

- **Mouse:** Submit one left click at a relative anchor in the original
  app's still-focused window. Requires Accessibility and permission to
  post input. It doesn't click through an overlay or retarget another app.
- **Menu Bar:** Press one enabled leaf in a saved menu path for the
  original frontmost app. Requires Accessibility. A missing path is a
  no-op; a failed press is not retried.
- **Activate Last Application:** Activate the exact previous distinct app
  instance observed by the Service, if it is still running. With no live
  predecessor, the step does nothing. It does not relaunch an app or
  retarget later keyboard or Text steps.

### Saved UI Element

An approved manual workflow can press one enabled button in the original
app's still-focused window. It requires Accessibility and accepts one exact
button title, AX identifier, or AX description. Zero matches after a complete
search is a no-op. Duplicate matches, an incomplete search, or a changed
target fail without pressing anything. An AX press attempt is never retried.

Fresh v3 imports also recognize exact matches for radio buttons, pop-up
buttons, and menu buttons that support AXPress. Imported predicates are
read-only. Pointer fallback, element capture, nested workflow calls to a
UI Element workflow, automatic triggers, and direct `kc` commands are not
supported.

### Saved App Focus

An imported v3 App Focus step can focus an app by exact bundle ID, the
current app (`*.*.current`), or the previous distinct app observed since
the Service started (`*.*.previous`). With no previous app, the step is a
no-op. It opens the target if it has no eligible on-screen windows.
Current App also requests reopening by default unless the saved
`createNewWindow` option is `false`; the app decides whether to make a
window. Optional tiling uses the app's native Window menu and requires
Accessibility. Multi-window layouts use the eligible window count, with
the legacy fallbacks to simpler layouts when there are too few windows.
**Hide Other Apps** hides eligible apps with visible windows on the target's
display, without hiding the target. It stops hiding more apps if the target
loses focus. As in v3, App Focus skips both hiding and tiling when AeroSpace
is running. App Focus is manual-only and does not retarget later keyboard
or text steps.

## Spaces (macOS 27)

v4 uses macOS Spaces for desktop switching. Legacy Workspace, Previous
Workspace, Assign to Workspace, and Move to Workspace steps are retained
as unsupported; they are not converted into Space commands. Workflows
with an enabled unsupported step cannot run until that step is removed
or disabled.

```sh
kc command run space.next
kc command run space.previous
kc command run space.next --wrap
kc command run space.previous --wrap
kc command run space.desktop 3
kc command run space.back
```

These commands operate on the display under the pointer and need
Accessibility and event-posting access. Desktop numbers start at 1 on
that display. Full-screen Spaces count as swipe steps but not as numbered
desktops.

While dragging a window, Space switches use the shortcuts in macOS Keyboard
Shortcuts → Mission Control. On a single Space group, an enabled **Switch to
Desktop N** shortcut can jump directly; otherwise, the enabled **Move left a
space** and **Move right a space** shortcuts move one Space at a time. Keep
the pointer on the active display and hold the button until the switch finishes.

`space.back` returns to the origin of the last confirmed v4 Space switch on
that display. After `space.desktop 3` from Desktop 1, successive `space.back`
runs go to Desktop 1, then Desktop 3. History resets on Service restart and
does not track switches made outside these commands.

At an edge, `--wrap` makes `space.next` go from the last Space to the
first, and `space.previous` go from the first to the last. Without
`--wrap`, edge moves are no-ops. A jump to the current desktop and Back
without usable history are also no-ops. The gesture avoids the standard long
slide, but brief transition motion can still be visible. Speed tuning is
not exposed.

## Fast app switching

```sh
kc command run open.app com.superlogical.rex --switch-space
```

On macOS 27, `--switch-space` tries the last window v4 saw focused in the
running app, then the app's Accessibility window. When the target is off
screen, `kc` jumps to its Space before activating the app, then raises that
window without moving or resizing it. Keep the pointer on the target display.
If there is no known, unambiguous target, the app is hidden or not running,
or fast switching is unavailable, the command opens the app normally.
The same operation is available as `open.app.in-space <bundle-id>` in the
direct command list, or as the `switchSpace` modifier on a saved foreground
Open App step. It cannot be combined with `background` or `hidden`.

## Direct commands

`command list` reports the IDs supported by the running Service.
`command run` uses the same dispatcher as saved workflows without loading
or editing a workflow. All window commands require Accessibility.

| Direct command ID | Action |
| --- | --- |
| `window.focus.cycle-stack` | Next window in the captured stack |
| `window.focus.previous-in-stack` | Previous window in the same stack |
| `window.focus.next-in-space` | Next visible window on the current Space |
| `window.focus.previous-in-space` | Previous visible window on the current Space |
| `window.fill` | Resize the focused window to its display’s usable area |
| `window.center` | Center the focused window on its display without resizing it |
| `window.focus.left`, `.right`, `.up`, `.down` | Focus by direction |
| `window.focus.top-left`, `.top-right`, `.bottom-left`, `.bottom-right`, `.center` | Focus by screen region |
| `window.focus.next-in-app`, `.previous-in-app` | Cycle visible windows of the frontmost app |
| `window.tile.left`, `.right`, `.top`, `.bottom`, `.top-left`, `.top-right`, `.bottom-left`, `.bottom-right` | Native half or quarter placement |
| `window.arrange.left-right`, `.right-left`, `.top-bottom`, `.bottom-top`, `.left-quarters`, `.right-quarters`, `.top-quarters`, `.bottom-quarters`, `.dynamic-quarters`, `.quarters` | Native multi-window arrangements |
| `window.zoom`, `window.previous-size` | Native Zoom and previous tiling size |
| `window.move.next-display`, `window.move.next-display-relative` | Transfer to the next display, centered or relative |
| `window.move.to-desktop <number>` | Move the focused window to a numbered desktop and follow it (macOS 27) |
| `window.tidy` | Arrange windows on the focused window’s display with default rules |
| `window.fill-all`, `window.minimize-all` | Request the window-only System bulk operations |
| `system.notifications.dismiss` | Close one notification, or expand a collapsed notification group |
| `system.notifications.open` | Open the first visible banner or alert directly |
| `system.notifications.openDetails` | Show Options for the first visible banner or alert, otherwise open it |

`system.notifications.openDetails` prefers Options or expands Show Details to reveal
response buttons. It never chooses a response. If details are already visible,
it leaves them open. Otherwise, notifications without options open normally.
It checks visibility without moving the pointer and returns `noOp` if no
visible notification is available.

`system.notifications.dismiss` does not open Notification Center, move the
pointer, or use **Clear All**. The first call on a collapsed group expands
it without dismissing anything. Run it again to close one exposed notification
at a time. If no supported action is available, it returns `noOp`. Localized
action names not recognized as Close are skipped. In v3, a Shell Script workflow
that calls this command can be rerun with **Repeat Last Workflow**.

Next and Previous in Space traverse the same window order in opposite
directions. Use `window.focus.last` to toggle with the last focused window.

`window.move.to-desktop` uses the same desktop numbering as `space.desktop`.
Keep the pointer on the focused window's display. On macOS 27.0–27.2 the
command first requests a direct move and follows only after confirmation.
On 27.3 and later 27.x releases, or when a direct move is unavailable or
unconfirmed, the service briefly drags a blank title-bar area and uses
the enabled Mission Control shortcut for that desktop. If macOS already
allows Control-Command dragging (`NSWindowShouldDragOnGesture`), the
service uses that gesture and can also grab a noninteractive background.
This fallback requires a single Space group and a movable standard
window. Leave the pointer still until the move finishes. If the move succeeds but
following or focusing fails, the window is not moved back automatically.

Directional focus stays put and returns `noOp` when no eligible window
lies in the requested direction. Use the cycle commands to wrap or move
between overlapping windows.

Raising a window does not reorder the stack. Each cycle drops windows that
closed or no longer overlap the stack's reference window. Windows that
newly overlap join before their closest existing member behind them in live
z-order, or at the end if none is behind them.
The current-Space ring has separate history. The saved `Global` focus kinds
refer to the current Space. Saved Stage Manager Next/Previous actions are
manual only. They use v3’s heuristic: layer-zero, on-screen windows wider
than 300 and taller than 200 points with positive opacity, excluding window
manager and border overlays. The ring starts in Window Server order;
Previous prefers the last focused window if it still qualifies. This does
not verify Stage Manager group membership. App cycling uses verified visible app windows;
Previous can use history recorded by Service app-cycle runs.

Fill does not enter macOS fullscreen, and neither Fill nor Center restores
the previous frame on repeat. `window.previous-size` uses the app’s native
tiling history, not an undo history for AX frame changes. Other native tiling
actions require an enabled macOS Window menu item; missing actions are no-ops.
Native tiling and bulk commands report that the action was invoked, not that
every window has settled. An application trigger accepts one saved stack or
current-Space focus command. An explicit keyboard chord can run several of
those focus commands in saved order. Other command families remain manual.

Use saved workflows for move/grow/shrink distances, constraints, anchor
positions and padding, padded Fill, and custom Tidy rules. The legacy
Window Management `fullscreen` kind means Fill with padding, not a native
fullscreen Space. Animation settings and automatic anchor-repeat routing are
not applied by the dispatcher.

## Output and exit codes

By default, successful command and workflow runs are silent, including
no-ops. Status and list commands still write to stdout; errors go to
stderr. With `--json`, a Service-backed command prints one JSON response to
stdout, including on connection or execution failure. Invalid arguments
still print usage to stderr. The JSON includes `protocolVersion`, a
`requestID` when available, and a command-specific result or an `error` code.

| Exit code | Meaning |
| --- | --- |
| `0` | Success, including a run that returns `noOp` |
| `2` | Invalid arguments |
| `3` | Service unavailable |
| `4` | Other IPC or execution failure |

Direct commands run one at a time. Focus and Space commands share one
waiting slot: a newer navigation command replaces the waiting one without
interrupting the active command. A replaced request returns `noOp`, not an
error. Other direct commands still wait in order. Commands that wait seven
seconds expire without running. Saved workflows retain their existing busy behavior.
A completed run reports `succeeded` if any step changed
focus or a window frame or submitted keys; a later no-op does not erase an
earlier effect. A run with no applicable effect reports `noOp`. If the
connection drops or the reply does not arrive within ten seconds of
submission, `kc` exits `4` and reports `workflowOutcomeUnknown` or
`commandOutcomeUnknown`. Interrupting `kc` stops the client, not an
already-submitted run. `kc` does not cancel or retry the run automatically.

## Run IDs, detachment, and cancellation

Saved and direct runs still wait by default. The JSON `requestID` on a run
reply also identifies the run. To query a blocking run from a second shell,
choose its ID before submission:

```sh
id="$(uuidgen)"
kc workflow run <workflow-id> --run-id "$id" --json
# From another shell:
kc run status "$id" --json
kc run cancel "$id" --json
```

Add `--detach` to get a run ID without waiting for completion. The reply
confirms acceptance, not success. Place run flags after the command's own
arguments and before `--json`. Do not combine `--detach` with
`shortcut.run --output`: captured stdout is available only in the blocking
reply and is not stored in run history. Explicit `--run-id` and `--detach`
require a Service that supports run tracking; older Services reject those
requests without running them.

`run cancel` requests cooperative cancellation. `cancellationRequested`
does not mean the run has stopped; query its status again for the terminal
state. It can still finish successfully if completion won the race.
Already-started operations, such as an Apple Shortcut, may continue, and
completed effects are not undone.

Run history is in memory and cleared on restart. The Service keeps up to
256 completed runs for 15 minutes and accepts at most 64 active runs.
Explicit and detached run IDs stay reserved even after their status expires,
up to 4,096 such IDs per Service session. If a submission loses its reply,
look up the known ID rather than retrying automatically. A missing record
does not prove the run never happened. Always generate a new UUID for a
different run, including after a restart.
