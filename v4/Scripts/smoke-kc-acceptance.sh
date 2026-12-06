#!/bin/zsh
set -euo pipefail

root="${0:A:h:h}"
mode="${3:-}"
if (( $# < 2 || $# > 3 )) || [[ -n "$mode" && "$mode" != "--run-lifecycle" && "$mode" != "--inventory" &&
                                "$mode" != "--selectors" && "$mode" != "--window-fields" ]]; then
  print -u2 "Usage: $0 <signed Release app> <signed replacement Release app> [--run-lifecycle|--inventory|--selectors|--window-fields]"
  exit 2
fi
if ! command -v jq > /dev/null; then
  print -u2 "This smoke test requires jq."
  exit 1
fi

requirement='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
for source_app in "$1" "$2"; do
  /usr/bin/codesign --verify --deep --strict -R="$requirement" "$source_app"
  /usr/bin/codesign --verify --strict -R="$requirement" "$source_app/Contents/MacOS/kc"
done

# Use the macOS per-user temp directory so the Unix socket path stays short.
scratch="$(mktemp -d "$(getconf DARWIN_USER_TEMP_DIR)kca.XXXXXXXX")"
service_pid=""
stop_service() {
  if [[ -n "$service_pid" ]]; then
    kill "$service_pid" 2>/dev/null || true
    local attempt
    for attempt in {1..20}; do
      kill -0 "$service_pid" 2>/dev/null || break
      sleep 0.1
    done
    kill -KILL "$service_pid" 2>/dev/null || true
    wait "$service_pid" 2>/dev/null || true
    service_pid=""
  fi
}

cleanup() {
  local exit_code=$?
  stop_service
  if [[ $exit_code != 0 && -s "$scratch/service.log" ]]; then
    cat "$scratch/service.log" >&2
  fi
  rm -rf "$scratch"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

app="$scratch/Keyboard Cowboy.app"
config="$scratch/configuration.json"
export KC_SOCKET_DIRECTORY="$scratch/socket"
export PATH="$scratch/bin:$PATH"
mkdir "$scratch/bin"

# Reuse the saved App schema with a fresh bundle ID that was never launched.
absent_app="com.zenangst.kc-acceptance.$(/usr/bin/uuidgen)"
jq --arg bundle "$absent_app" --arg app_path "$scratch/Absent.app" '
  .configurations[0].groups[0].workflows |= [first] |
  .configurations[0].groups[0].workflows[0] |= (
    .id = "close-absent-app" |
    .name = "Close Absent App" |
    .commands[0].content.application._0 |= (
      .application = {bundleIdentifier: $bundle, bundleName: "Absent App", path: $app_path} |
      .action = "close"
    )
  )
' "$root/Scripts/Fixtures/SavedOpenWorkflow.json" > "$config"

expect_json() {
  local expected_exit="$1" check="$2" result actual_exit=0
  shift 2
  result="$("${KC_SMOKE_CLIENT:-kc}" "$@" --json)" || actual_exit=$?
  if [[ "$actual_exit" != "$expected_exit" ]] || ! jq -e "$check" <<< "$result" > /dev/null; then
    print -u2 "kc $*: expected exit $expected_exit and $check; got exit $actual_exit: $result"
    exit 1
  fi
}

expected_window_membership() {
  kc window list --all --json | jq -ce --argjson spaces "$1" '
    .windowList as $list |
    ($list.windows | map(select(any(.spaceIDs[]?; . as $id | $spaces | index($id) != null)) | .id)) as $ids |
    {ids: $ids, focus: (if $ids | index($list.focusedWindowID) != null then $list.focusedWindowID else null end)}
  '
}

expect_membership_filter() {
  local spaces="$1" before after result actual attempt
  shift
  for attempt in {1..5}; do
    before="$(expected_window_membership "$spaces")"
    result="$(kc window list "$@" --json)"
    after="$(expected_window_membership "$spaces")"
    [[ "$before" == "$after" ]] || continue
    actual="$(jq -ce '.windowList | {ids: (.windows | map(.id)), focus: (.focusedWindowID // null)}' <<< "$result")"
    if ! jq -e '.ids | length > 0' <<< "$before" > /dev/null || [[ "$actual" != "$before" ]]; then
      print -u2 "kc window list $*: expected a nonempty membership match $before, got $actual"
      return 1
    fi
    return 0
  done
  print -u2 "Window membership did not stabilize during the read-only check."
  return 1
}

expect_app_absent() {
  local match
  match="$(/usr/bin/lsappinfo find "bundleID=$absent_app")"
  if [[ -n "$match" ]]; then
    print -u2 "Expected no running app with bundle ID $absent_app: $match"
    exit 1
  fi
}

start_service() {
  # Running the bundled binary directly lets us target only this process at cleanup.
  "$app/Contents/MacOS/KeyboardCowboy" --configuration "$config" > "$scratch/service.log" 2>&1 &
  service_pid=$!
  local attempt result
  for attempt in {1..100}; do
    kill -0 "$service_pid" 2>/dev/null || break
    if result="$(kc status --json)" && jq -e '
      .status.configuration == "loaded" and .status.hasSnapshot
    ' <<< "$result" > /dev/null; then
      return
    fi
    sleep 0.1
  done
  print -u2 "The test Service did not load its configuration: ${result:-no response}"
  exit 1
}

check_offline() {
  expect_json 3 '.error == "unavailable"' status
  expect_json 3 '.error == "unavailable"' workflow run close-absent-app
  expect_json 3 '.error == "unavailable"' command run app.close "$absent_app"
  expect_app_absent
}

check_online() {
  expect_json 0 '.status.configuration == "loaded" and .status.hasSnapshot' status
  expect_json 0 '
    (.workflowList.isStale == false) and
    (.workflowList.workflows | length == 1 and
      .[0].id == "close-absent-app" and .[0].isEnabled)
  ' workflow list
  expect_json 0 '.commandList | index("app.close") != null' command list
  expect_app_absent
  expect_json 0 '.workflowRun == "noOp"' workflow run close-absent-app
  expect_app_absent
  expect_json 0 '.commandRun == "noOp"' command run app.close "$absent_app"
  expect_app_absent
}

/usr/bin/ditto "$1" "$app"
ln -s "$app/Contents/MacOS/kc" "$scratch/bin/kc"
help="$(kc --help)"
[[ "$help" == *'Usage: kc status'* ]]
check_offline
print "PASS: offline help and unavailable status, workflow run, and command run"

start_service
check_online
print "PASS: status, discovery, and saved and direct no-op runs against an absent app"

if [[ "$mode" == "--run-lifecycle" ]]; then
  old_service_id="$(/usr/bin/uuidgen)"
  KC_SMOKE_CLIENT="$2/Contents/MacOS/kc" \
    expect_json 0 '.workflowRun == "noOp"' workflow run close-absent-app
  KC_SMOKE_CLIENT="$2/Contents/MacOS/kc" \
    expect_json 0 '.commandRun == "noOp"' command run app.close "$absent_app"
  KC_SMOKE_CLIENT="$2/Contents/MacOS/kc" \
    expect_json 4 '.error == "unsupportedMethod"' workflow run close-absent-app --run-id "$old_service_id"
  KC_SMOKE_CLIENT="$2/Contents/MacOS/kc" \
    expect_json 4 '.error == "unsupportedMethod"' command run app.close "$absent_app" --run-id "$old_service_id"
  expect_app_absent
  print "PASS: the new client keeps ordinary runs compatible and refuses tracked runs on the older Service"
fi
if [[ "$mode" == "--inventory" ]]; then
  KC_SMOKE_CLIENT="$2/Contents/MacOS/kc" expect_json 4 '.error == "unsupportedMethod"' display list
  KC_SMOKE_CLIENT="$2/Contents/MacOS/kc" expect_json 4 '.error == "unsupportedMethod"' space list
  print "PASS: new read-only inventory clients fail clearly against the older Service"
fi
if [[ "$mode" == "--selectors" ]]; then
  KC_SMOKE_CLIENT="$2/Contents/MacOS/kc" expect_json 4 '.error == "unsupportedMethod"' display get 1
  KC_SMOKE_CLIENT="$2/Contents/MacOS/kc" expect_json 4 '.error == "unsupportedMethod"' space get 1
  KC_SMOKE_CLIENT="$2/Contents/MacOS/kc" expect_json 4 '.error == "unsupportedMethod"' window list --space 1
  print "PASS: older Service refuses selectors rather than returning unfiltered lists"
fi
if [[ "$mode" == "--window-fields" ]]; then
  KC_SMOKE_CLIENT="$2/Contents/MacOS/kc" \
    expect_json 4 '.error == "unsupportedMethod"' window get 1 --fields id,alpha
  print "PASS: older Service refuses field selection rather than returning unprojected data"
fi

stop_service
check_offline
mv "$app" "$scratch/Original.app"
/usr/bin/ditto "$2" "$app"
start_service
check_online
print "PASS: unchanged PATH link reaches the restarted Service after bundle replacement"

if [[ "$mode" == "--inventory" ]]; then
  expect_json 0 '
    .displayList.displays | type == "array" and length > 0 and
      all(.[]; (.id | type == "number") and (.frame | has("x") and has("width")))
  ' display list
  if [[ "$(/usr/bin/sw_vers -productVersion)" == 27.* ]]; then
    expect_json 0 '
      .spaceList.groups | type == "array" and any(.[]; (.spaces | length > 0)) and
        all(.[]; (.displayIdentifier | type == "string") and
          (.spaces | type == "array" and all(.[]; (.id | type == "number"))))
    ' space list
  else
    expect_json 4 '.error == "spaceQueryUnavailable"' space list
  fi
  print "PASS: signed display and Space inventory replies"
fi

if [[ "$mode" == "--selectors" ]]; then
  display_id="$(kc display list --json | jq -er '.displayList.displays[0].id')"
  expect_json 0 ".displayList.displays | length == 1 and .[0].id == $display_id" display get "$display_id"

  window_id="$(kc window list --all --json | jq -er '.windowList.windows | map(select(.isOnScreen and .layer == 0))[0].id')"
  expect_json 0 ".windowList.windows | length == 1 and .[0].id == $window_id" window get "$window_id"

  if [[ "$(/usr/bin/sw_vers -productVersion)" == 27.* ]]; then
    group="$(kc space list --json | jq -ec '.spaceList.groups | map(select(.displayID and .currentSpaceID))[0]')"
    display_id="$(jq -er '.displayID' <<< "$group")"
    space_id="$(jq -er '.currentSpaceID' <<< "$group")"
    display_spaces="$(jq -ec '.spaces | map(.id)' <<< "$group")"
    expect_json 0 ".spaceList.groups == [$group]" space list --display "$display_id"
    expect_json 0 ".spaceList.groups | length == 1 and (.[0].spaces | length == 1 and .[0].id == $space_id)" space get "$space_id"
    expect_membership_filter "[$space_id]" --space "$space_id"
    expect_membership_filter "$display_spaces" --display "$display_id"
    print "PASS: signed Space lookup and complete ordered WindowServer membership filters"
  else
    expect_json 4 '.error == "queryMembershipUnavailable"' window list --display "$display_id"
    print "PASS: membership filters report unavailable outside macOS 27"
  fi
  print "PASS: signed display and window ID lookup"
fi

if [[ "$mode" == "--window-fields" ]]; then
  base_window="$(kc window list --json | jq -ec '
    .windowList.windows | map(select(.isOnScreen and .layer == 0 and .bundleID))[0]
  ')"
  window_id="$(jq -er '.id' <<< "$base_window")"
  details="$(kc window get "$window_id" --fields id,pid,app,frame,alpha,isOnScreen,isAppHidden,isMinimized,role,subrole --json)"
  jq -e --argjson window "$base_window" '
    .windowDetails | .id == $window.id and
      (.fields | keys == ["alpha", "app", "frame", "id", "isAppHidden", "isMinimized",
                          "isOnScreen", "pid", "role", "subrole"]) and
      (.fields | .id == $window.id and .pid == $window.pid and .app == $window.app and .frame == $window.frame and
        .isOnScreen == $window.isOnScreen and (.alpha | type == "number" and . >= 0 and . <= 1) and
        (.isAppHidden | type == "boolean") and
        (.isMinimized | type == "boolean" or type == "null") and
        (.role | type == "string" or type == "null") and
        (.subrole | type == "string" or type == "null"))
  ' <<< "$details" > /dev/null
  print "PASS: signed window field projection matches native inventory and omits unrequested fields"

  focus_status=0
  focus="$(kc window focused --json)" || focus_status=$?
  if [[ "$focus_status" == 0 ]]; then
    focused_id="$(jq -r '.windowList.focusedWindowID // empty' <<< "$focus")"
    if [[ -n "$focused_id" ]]; then
      expect_json 0 ".windowDetails.id == $focused_id and
        (.windowDetails.fields.role | type == \"string\" and length > 0)" window get "$focused_id" --fields role
      print "PASS: signed projected AX role for the focused window"
    else
      print "SKIP: live AX projection requires an identifiable focused window"
    fi
  else
    [[ "$focus_status" == 4 ]]
    jq -e '.error == "accessibilityRequired"' <<< "$focus" > /dev/null
    print "SKIP: live AX projection requires existing Accessibility access"
  fi
fi

if [[ "$mode" == "--run-lifecycle" ]]; then
  # Delay after a no-op step gives us a cancellation point without changing the desktop.
  jq '.configurations[0].groups[0].workflows += [
    (.configurations[0].groups[0].workflows[0]
    | .id = "delayed-close"
    | .commands[0].content.application._0.meta.delay = 30000)
  ]' "$config" > "$scratch/reload.json"
  mv "$scratch/reload.json" "$config"
  loaded=0
  for attempt in {1..50}; do
    if result="$(kc workflow list --json)" && jq -e '
      .workflowList | (.isStale == false and any(.workflows[]; .id == "delayed-close"))
    ' <<< "$result" > /dev/null; then
      loaded=1
      break
    fi
    sleep 0.1
  done
  [[ "$loaded" == 1 ]]

  direct_id="$(/usr/bin/uuidgen)"
  expect_json 0 '.commandRun == "noOp"' command run app.close "$absent_app" --run-id "$direct_id"
  expect_json 0 '.run.state == "noOp"' run status "$direct_id"

  saved_id="$(/usr/bin/uuidgen)"
  expect_json 0 ".run.id == \"$saved_id\" and .run.state == \"running\"" \
    workflow run delayed-close --detach --run-id "$saved_id"
  expect_json 0 '.run.state == "running"' run status "$saved_id"
  expect_json 4 '.error == "runIDAlreadyExists"' workflow run delayed-close --detach --run-id "$saved_id"
  busy=0
  for attempt in {1..50}; do
    # A second workflow can see the busy gate only after the detached run entered the host.
    result="$(kc workflow run close-absent-app --json)" || true
    if jq -e '.error == "workflowBusy"' <<< "$result" > /dev/null; then
      busy=1
      break
    fi
    sleep 0.1
  done
  [[ "$busy" == 1 ]]
  expect_json 0 '.run.state == "cancellationRequested" or .run.state == "cancelled"' run cancel "$saved_id"
  cancelled=0
  for attempt in {1..50}; do
    if result="$(kc run status "$saved_id" --json)" && jq -e '.run.state == "cancelled"' <<< "$result" > /dev/null; then
      cancelled=1
      break
    fi
    sleep 0.1
  done
  [[ "$cancelled" == 1 ]]
  expect_app_absent

  stop_service
  start_service
  expect_json 4 '.error == "runNotFound"' run status "$saved_id"
  print "PASS: run IDs, detached status, duplicate refusal, cancellation, and session-only history"
fi
