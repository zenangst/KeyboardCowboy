# `kc` command reference

[Service setup](README.md) · [Connection troubleshooting](DEBUGGING.md#kc-connection-and-configuration) · [Window Focus smoke test](SMOKE_TESTS.md#saved-and-direct-window-focus)

## Usage

Start the v4 Service first; `kc` does not launch it. The command syntax is:

```text
kc status [--json]
kc workflow list [--json]
kc workflow run <workflow-id> [--json]
kc command list [--json]
kc command run <command-id> [--json]
```

`kc --help` works without the Service. To run `kc` via SwiftPM, use these
examples from the repository root:

```sh
swift run --package-path v4/CLI kc workflow list --json
swift run --package-path v4/CLI kc workflow run window-stack --json
swift run --package-path v4/CLI kc command run window.focus.cycle-stack --json
swift run --package-path v4/CLI kc command run window.fill --json
```

## Status and saved workflows

`status` reports the Service version, configuration state, and whether a
snapshot exists. `workflow list` reports scoped IDs, names, and configured
enabled state in saved order. It reads the Service's snapshot, not the file.
No snapshot returns `noConfigurationSnapshot`; a retained list after a
reload failure is marked `isStale`. An empty loaded configuration returns
an empty list.

`workflow run` requires a unique workflow ID, an enabled workflow and group,
and an approved, current v4 snapshot. The Service supports one enabled
Window Focus or Window Fill command per workflow. Use
`Scripts/Fixtures/SavedWindowFillWorkflow.json` as a saved Fill example.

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

Raising a window does not reorder the stack. Newly visible overlapping
windows join before their closest existing member behind them in live
z-order, or at the end if none is behind them. Closed windows are skipped.
The current-Space ring has separate history. The saved `Global` focus kinds
refer to the current Space; Stage Manager and frontmost-app variants are
not supported.

Fill does not enter macOS fullscreen, toggle back to the original size, or
target other windows. It is available through direct commands and manual
saved workflow runs; application and keyboard triggers remain Window Focus only.

## Output and exit codes

By default, results go to stdout and errors to stderr. With `--json`, a
Service-backed command prints one JSON response to stdout, including on
connection or execution failure. Invalid arguments still print usage to
stderr. The JSON includes `protocolVersion`, a `requestID` when available,
and a command-specific result or an `error` code.

| Exit code | Meaning |
| --- | --- |
| `0` | Success, including a run that returns `noOp` |
| `2` | Invalid arguments |
| `3` | Service unavailable |
| `4` | Other IPC or execution failure |

Runs cannot overlap. `workflowRun` and `commandRun` report `succeeded` when
focus or the window frame changes, or `noOp` when neither changes. If the
connection drops or the reply times out after submission, the outcome is
unknown. `kc` does not cancel or retry the run.
