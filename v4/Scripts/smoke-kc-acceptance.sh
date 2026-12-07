#!/bin/zsh
set -euo pipefail

root="${0:A:h:h}"
mode="${3:-}"
usage() {
  print -u2 "Usage: $0 <signed Release app> <signed replacement Release app> [--rollback|--run-lifecycle|--inventory|--selectors|--window-fields|--reverse-queries|--list-fields|--current|--indexes|--ordered]"
  exit 2
}
(( $# >= 2 && $# <= 3 )) || usage
case "$mode" in
  ""|--rollback|--run-lifecycle|--inventory|--selectors|--window-fields|--reverse-queries|--list-fields|--current|--indexes|--ordered) ;;
  *) usage ;;
esac
if ! command -v jq > /dev/null; then
  print -u2 "This smoke test requires jq."
  exit 1
fi

requirement='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
verify_signed_bundle() {
  /usr/bin/codesign --verify --deep --strict -R="$requirement" "$1"
  /usr/bin/codesign --verify --strict -R="$requirement" "$1/Contents/MacOS/kc"
}
for source_app in "$1" "$2"; do
  verify_signed_bundle "$source_app"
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

expect_window_projection() {
  local columns="$1" before after result attempt before_exit after_exit result_exit
  local filter='($columns | split(",")) as $keys |
    .windowList.windows | map(. as $row | reduce $keys[] as $key ({}; .[$key] = $row[$key]))'
  shift
  for attempt in {1..5}; do
    before_exit=0 after_exit=0 result_exit=0
    before="$(kc window list "$@" --json)" || before_exit=$?
    result="$(kc window list "$@" --fields "$columns" --json)" || result_exit=$?
    after="$(kc window list "$@" --json)" || after_exit=$?
    if (( before_exit || after_exit || result_exit )); then
      if jq -se '
        any(.[]; .error == "queryMembershipUnavailable" or .error == "queryTargetNotFound") and
        all(.[]; (.error // "") | IN("", "queryMembershipUnavailable", "queryTargetNotFound"))
      ' <<< "$before"$'\n'"$result"$'\n'"$after" > /dev/null; then
        continue
      fi
      print -u2 "Projection failed: kc window list $*, exits $before_exit/$result_exit/$after_exit"
      return 1
    fi
    before="$(jq -ec --arg columns "$columns" "$filter" <<< "$before")"
    after="$(jq -ec --arg columns "$columns" "$filter" <<< "$after")"
    [[ "$before" == "$after" ]] || continue
    if ! jq -e --argjson expected "$before" '
      ($expected | length > 0) and .inventoryProjection.rows == $expected
    ' <<< "$result" > /dev/null; then
      print -u2 "Projected window rows don't match the stable, nonempty ordinary inventory: $*"
      return 1
    fi
    return 0
  done
  print -u2 "Window inventory did not stabilize during the projected list check: $*"
  return 1
}

reverse_query_fixture() {
  local topology displays
  topology="$(kc space list --json)"
  displays="$(kc display list --json)"
  kc window list --json | jq -c --argjson topology "$topology" --argjson displays "$displays" '
    .windowList.windows as $windows |
    first(
      $topology.spaceList.groups[] | select(.displayID and .currentSpaceID) as $group |
      ($group.spaces | map(.id)) as $ids |
      $displays.displayList.displays[] | select(.id == $group.displayID) as $display |
      $windows[] | select(.isOnScreen and .layer == 0 and
        (.spaceIDs // [] | index($group.currentSpaceID) != null) and
        all(.spaceIDs[]; . as $id | $ids | index($id) != null)) |
      .spaceIDs as $memberships |
      {windowID: .id, spaceID: $group.currentSpaceID, display: $display,
       group: ($group | .spaces |= map(select(.id as $id | $memberships | index($id) != null)))}
    )
  '
}

focused_window_reference() {
  local result exit_code=0
  result="$(kc window focused --json)" || exit_code=$?
  if (( exit_code )); then
    [[ "$exit_code" == 4 ]] && jq -ce 'select(.error == "accessibilityRequired") | {error}' <<< "$result"
  else
    jq -ce '.windowList |
      if .focusedWindowID then {id: .focusedWindowID} else {error: "queryCurrentUnavailable"} end
    ' <<< "$result"
  fi
}

expect_current_window() {
  local before after result exit_code attempt
  for attempt in {1..5}; do
    before="$(focused_window_reference)"
    exit_code=0
    result="$(kc window get current --json)" || exit_code=$?
    after="$(focused_window_reference)"
    [[ "$before" == "$after" ]] || continue
    if jq -e 'has("id")' <<< "$before" > /dev/null; then
      [[ "$exit_code" == 0 ]]
      jq -e --argjson reference "$before" '
        .windowList | .focusedWindowID == $reference.id and
          (.windows | length == 1 and .[0].id == $reference.id)
      ' <<< "$result" > /dev/null
      print "PASS: current window matches stable verified Accessibility focus"
    else
      [[ "$exit_code" == 4 ]]
      jq -e --argjson reference "$before" '.error == $reference.error' <<< "$result" > /dev/null
      print "PASS: current window does not guess when Accessibility focus is unavailable"
    fi
    return 0
  done
  print -u2 "Window focus did not stabilize during the current-selector check."
  return 1
}

expect_yabai_current() {
  local domain="$1" jq_filter="$2" before after actual attempt
  for attempt in {1..5}; do
    before="$("$KC_SMOKE_YABAI_REFERENCE" -m query "--${domain}s" id "--$domain" | jq -er '.id')"
    actual="$(kc "$domain" get current --json | jq -er "$jq_filter")"
    after="$("$KC_SMOKE_YABAI_REFERENCE" -m query "--${domain}s" id "--$domain" | jq -er '.id')"
    [[ "$before" == "$after" ]] || continue
    if [[ "$actual" != "$before" ]]; then
      print -u2 "Current $domain differed from the stable yabai reference: kc=$actual yabai=$before"
      return 1
    fi
    print "PASS: current $domain matches independent yabai read"
    return 0
  done
  print -u2 "Reference $domain did not stabilize during the current-selector check."
  return 1
}

expect_yabai_indexes() {
  local domain="$1" jq_filter="$2" before after rows index id result failed attempt beyond beyond_exit
  for attempt in {1..5}; do
    before="$("$KC_SMOKE_YABAI_REFERENCE" -m query "--${domain}s" index,id | jq -ec 'sort_by(.index) | select(length > 0)')"
    if ! jq -e 'all(to_entries[]; .value.index == (.key + 1) and .value.id > 0)' <<< "$before" > /dev/null; then
      print -u2 "The yabai $domain reference must contain contiguous one-based indexes and nonzero IDs."
      return 1
    fi
    rows="$(jq -r '.[] | [.index, .id] | @tsv' <<< "$before")"
    failed=0
    while IFS=$'\t' read -r index id; do
      if ! result="$(kc "$domain" get "index:$index" --json)" ||
         ! jq -e --argjson expected "$id" "($jq_filter) == \$expected" <<< "$result" > /dev/null; then
        failed=1
      fi
    done <<< "$rows"
    beyond="$(jq -er 'length + 1' <<< "$before")"
    beyond_exit=0
    result="$(kc "$domain" get "index:$beyond" --json)" || beyond_exit=$?
    if [[ "$beyond_exit" != 4 ]] || ! jq -e '.error == "queryTargetNotFound"' <<< "$result" > /dev/null; then
      failed=1
    fi
    after="$("$KC_SMOKE_YABAI_REFERENCE" -m query "--${domain}s" index,id | jq -ec 'sort_by(.index) | select(length > 0)')"
    [[ "$before" == "$after" ]] || continue
    if [[ "$failed" == 1 ]]; then
      print -u2 "Native $domain indexes disagree with the stable yabai reference. Verify that yabai uses native display order."
      return 1
    fi
    print "PASS: all signed $domain indexes match the stable yabai reference"
    return 0
  done
  print -u2 "Reference $domain ordering did not stabilize during the index check."
  return 1
}

yabai_ordered_anchor() {
  local domain="$1" selector="$2" jq_filter="$3" reference_order native_id reference_id
  reference_order="$("$KC_SMOKE_YABAI_REFERENCE" -m query "--${domain}s" index,id | jq -ec '
    sort_by(.index) | select(length > 0 and all(to_entries[]; .value.index == (.key + 1))) | map(.id)
  ')"
  reference_id="$("$KC_SMOKE_YABAI_REFERENCE" -m query "--${domain}s" id "--$domain" | jq -er '.id')"
  native_id="$(kc "$domain" get current --json | jq -er "$jq_filter")"
  jq -nec --argjson order "$reference_order" --argjson reference "$reference_id" --argjson native "$native_id" \
    --arg selector "$selector" '
      ($order | index($reference)) as $index |
      select($index != null) |
      {reference: $reference, native: $native,
       atEdge: ($index == (if $selector == "prev" then 0 else ($order | length) - 1 end))}
    '
}

yabai_ordered_reference() {
  local domain="$1" selector="$2" anchor="$3" result exit_code=0 neighbor=next
  [[ "$selector" != prev ]] || neighbor=previous
  result="$("$KC_SMOKE_YABAI_REFERENCE" -m query "--${domain}s" id "--$domain" "$selector" 2>&1)" || exit_code=$?
  if [[ "$exit_code" == 0 ]]; then
    jq -ce 'select(.id > 0) | {id}' <<< "$result"
  elif [[ "$exit_code" == 1 && "$result" == "could not locate the $neighbor $domain." ]] &&
       jq -e '.atEdge == true' <<< "$anchor" > /dev/null; then
    print -r -- '{"error":"queryTargetNotFound"}'
  else
    print -u2 "Unexpected yabai result for $domain $selector: $result"
    return 1
  fi
}

expect_yabai_ordered() {
  local domain="$1" selector="$2" jq_filter="$3" before after result exit_code attempt anchor
  for attempt in {1..5}; do
    anchor=null
    if [[ "$selector" == prev || "$selector" == next ]]; then
      anchor="$(yabai_ordered_anchor "$domain" "$selector" "$jq_filter")"
      if jq -e '.native != .reference' <<< "$anchor" > /dev/null; then
        [[ "$anchor" == "$(yabai_ordered_anchor "$domain" "$selector" "$jq_filter")" ]] || continue
        print "SKIP: kc and yabai use different current $domain anchors for $selector"
        return 0
      fi
    fi
    before="$(yabai_ordered_reference "$domain" "$selector" "$anchor")"
    exit_code=0
    result="$(kc "$domain" get "$selector" --json)" || exit_code=$?
    if [[ "$anchor" != null ]]; then
      [[ "$anchor" == "$(yabai_ordered_anchor "$domain" "$selector" "$jq_filter")" ]] || continue
    fi
    after="$(yabai_ordered_reference "$domain" "$selector" "$anchor")"
    [[ "$before" == "$after" ]] || continue
    if jq -e 'has("id")' <<< "$before" > /dev/null; then
      [[ "$exit_code" == 0 ]]
      jq -e --argjson expected "$before" "($jq_filter) == \$expected.id" <<< "$result" > /dev/null
    else
      [[ "$exit_code" == 4 ]]
      jq -e --argjson expected "$before" '.error == $expected.error' <<< "$result" > /dev/null
    fi
    print "PASS: signed $domain $selector matches the stable yabai reference"
    return 0
  done
  print -u2 "The yabai $domain $selector result did not stabilize."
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

check_discovery() {
  expect_json 0 '.status.configuration == "loaded" and .status.hasSnapshot' status
  expect_json 0 '
    (.workflowList.isStale == false) and
    (.workflowList.workflows | length == 1 and
      .[0].id == "close-absent-app" and .[0].isEnabled)
  ' workflow list
  expect_json 0 '.commandList | index("app.close") != null' command list
}

check_online() {
  check_discovery
  expect_app_absent
  expect_json 0 '.workflowRun == "noOp"' workflow run close-absent-app
  expect_app_absent
  expect_json 0 '.commandRun == "noOp"' command run app.close "$absent_app"
  expect_app_absent
}

bundle_hash() {
  /usr/bin/codesign -d --verbose=4 "$app" 2>&1 | sed -n 's/^CDHash=//p'
}

check_path_link() {
  if [[ "$(command -v kc)" != "$scratch/bin/kc" ||
        "$(/usr/bin/stat -f '%d:%i:%Y' "$scratch/bin/kc")" != "$original_link" ]]; then
    print -u2 "The disposable PATH link changed."
    exit 1
  fi
}

/usr/bin/ditto "$1" "$app"
ln -s "$app/Contents/MacOS/kc" "$scratch/bin/kc"
if [[ "$mode" == "--rollback" ]]; then
  unset KC_SMOKE_CLIENT
  verify_signed_bundle "$app"
  original_hash="$(bundle_hash)"
  [[ -n "$original_hash" ]]
  original_link="$(/usr/bin/stat -f '%d:%i:%Y' "$scratch/bin/kc")"
  check_path_link
  cp "$config" "$scratch/configuration.before.json"
fi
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
if [[ "$mode" == "--reverse-queries" ]]; then
  new_kc="$2/Contents/MacOS/kc"
  KC_SMOKE_CLIENT="$new_kc" expect_json 4 '.error == "unsupportedMethod"' display list --space 1
  KC_SMOKE_CLIENT="$new_kc" expect_json 4 '.error == "unsupportedMethod"' display list --window 1
  KC_SMOKE_CLIENT="$new_kc" expect_json 4 '.error == "unsupportedMethod"' space list --window 1
  print "PASS: older Service refuses reverse selectors rather than returning unfiltered lists"
fi
if [[ "$mode" == "--list-fields" ]]; then
  new_kc="$2/Contents/MacOS/kc"
  KC_SMOKE_CLIENT="$new_kc" expect_json 4 '.error == "unsupportedMethod"' display list --fields id
  KC_SMOKE_CLIENT="$new_kc" expect_json 4 '.error == "unsupportedMethod"' space list --fields id
  KC_SMOKE_CLIENT="$new_kc" expect_json 4 '.error == "unsupportedMethod"' window list --fields id
  print "PASS: older Service refuses list projection rather than returning unprojected data"
fi
if [[ "$mode" == "--current" ]]; then
  new_kc="$2/Contents/MacOS/kc"
  for domain in display space window; do
    KC_SMOKE_CLIENT="$new_kc" expect_json 4 '.error == "unsupportedMethod"' "$domain" get current
  done
  print "PASS: older Service refuses current selectors without guessing or falling back"
fi
if [[ "$mode" == "--indexes" ]]; then
  new_kc="$2/Contents/MacOS/kc"
  for domain in display space; do
    KC_SMOKE_CLIENT="$new_kc" expect_json 4 '.error == "unsupportedMethod"' "$domain" get index:1
  done
  print "PASS: older Service refuses index selectors rather than treating them as IDs"
fi
if [[ "$mode" == "--ordered" ]]; then
  new_kc="$2/Contents/MacOS/kc"
  KC_SMOKE_CLIENT="$new_kc" expect_json 4 '.error == "unsupportedMethod"' display get first
  KC_SMOKE_CLIENT="$new_kc" expect_json 4 '.error == "unsupportedMethod"' space get prev
  print "PASS: older Service refuses ordered selectors without fallback"
fi

stop_service
check_offline
mv "$app" "$scratch/Original.app"
/usr/bin/ditto "$2" "$app"
if [[ "$mode" == "--rollback" ]]; then
  verify_signed_bundle "$app"
  replacement_hash="$(bundle_hash)"
  if [[ -z "$replacement_hash" || "$replacement_hash" == "$original_hash" ]]; then
    print -u2 "Rollback requires a different signed replacement bundle."
    exit 1
  fi
  check_path_link
fi
start_service
check_online
print "PASS: unchanged PATH link reaches the restarted Service after bundle replacement"

if [[ "$mode" == "--rollback" ]]; then
  stop_service
  check_offline
  cmp "$scratch/configuration.before.json" "$config"
  mv "$app" "$scratch/Replacement.app"
  mv "$scratch/Original.app" "$app"
  verify_signed_bundle "$app"
  [[ "$(bundle_hash)" == "$original_hash" ]]
  check_path_link
  start_service
  check_discovery
  stop_service
  cmp "$scratch/configuration.before.json" "$config"
  print "PASS: restored the original signed bundle at the same path; status and discovery work through the unchanged PATH link and configuration is byte-identical"
fi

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

if [[ "$mode" == "--reverse-queries" ]]; then
  if [[ "$(/usr/bin/sw_vers -productVersion)" == 27.* ]]; then
    stable=0
    for attempt in {1..5}; do
      fixture="$(reverse_query_fixture)"
      if [[ -z "$fixture" ]]; then
        print -u2 "Reverse-query smoke needs an on-screen app window whose Spaces all resolve to one display."
        exit 1
      fi
      current_space="$(jq -er '.spaceID' <<< "$fixture")"
      window_id="$(jq -er '.windowID' <<< "$fixture")"
      failed=0
      owner_by_space="$(kc display list --space "$current_space" --json)" || failed=1
      owner_by_window="$(kc display list --window "$window_id" --json)" || failed=1
      spaces_by_window="$(kc space list --window "$window_id" --json)" || failed=1
      [[ "$fixture" == "$(reverse_query_fixture)" ]] || continue
      if [[ "$failed" == 1 ]]; then
        print -u2 "Reverse query failed with a stable fixture: $owner_by_space $owner_by_window $spaces_by_window"
        exit 1
      fi
      jq -e --argjson fixture "$fixture" '.displayList.displays == [$fixture.display]' <<< "$owner_by_space" > /dev/null
      jq -e --argjson fixture "$fixture" '.displayList.displays == [$fixture.display]' <<< "$owner_by_window" > /dev/null
      jq -e --argjson fixture "$fixture" '.spaceList.groups == [$fixture.group]' <<< "$spaces_by_window" > /dev/null
      stable=1
      break
    done
    if [[ "$stable" != 1 ]]; then
      print -u2 "Window membership and display topology did not stabilize during the reverse-query check."
      exit 1
    fi
    print "PASS: signed reverse queries match native display, Space, and window membership"
  else
    window_id="$(kc window list --json | jq -er '.windowList.windows[0].id')"
    expect_json 4 '.error == "queryMembershipUnavailable"' display list --space 1
    expect_json 4 '.error == "queryMembershipUnavailable"' display list --window "$window_id"
    expect_json 4 '.error == "queryMembershipUnavailable"' space list --window "$window_id"
    print "PASS: reverse ownership reports unavailable outside macOS 27"
  fi
fi

if [[ "$mode" == "--list-fields" ]]; then
  display_rows="$(kc display list --json | jq -ec '.displayList.displays | select(length > 0) | map({id, uuid})')"
  expect_json 0 ".inventoryProjection.rows == $display_rows" display list --fields id,uuid
  expect_window_projection id,app --all
  if [[ "$(/usr/bin/sw_vers -productVersion)" == 27.* ]]; then
    fixture="$(reverse_query_fixture)"
    if [[ -z "$fixture" ]]; then
      print -u2 "List projection smoke needs an on-screen app window whose Spaces resolve to one display."
      exit 1
    fi
    space_id="$(jq -er '.spaceID' <<< "$fixture")"
    display_id="$(jq -er '.display.id' <<< "$fixture")"
    space_rows="$(kc space list --display "$display_id" --json | jq -ec '
      [.spaceList.groups[] | .displayID as $display | .spaces[] | {id, displayID: $display}]
      | select(length > 0)
    ')"
    expect_json 0 ".inventoryProjection.rows == $space_rows" space list --display "$display_id" --fields id,displayID
    expect_window_projection id,app,spaceIDs --space "$space_id"
    print "PASS: signed filtered Space and window list projections"
  else
    expect_json 4 '.error == "spaceQueryUnavailable"' space list --fields id
    print "PASS: projected Space list reports unavailable outside macOS 27"
  fi
  print "PASS: signed display and unfiltered window list projections"
fi

if [[ "$mode" == "--current" ]]; then
  if [[ "$(/usr/bin/sw_vers -productVersion)" == 27.* ]]; then
    display="$(kc display get current --json | jq -ec '.displayList.displays | select(length == 1) | .[0]')"
    space="$(kc space get current --json | jq -ec '
      .spaceList.groups | select(length == 1) | .[0] |
      select((.spaces | length == 1) and .spaces[0].id == .currentSpaceID and .spaces[0].isVisible)
    ')"
    group_id="$(jq -ec '.displayIdentifier' <<< "$space")"
    space_id="$(jq -er '.currentSpaceID' <<< "$space")"
    space_row="$(jq -ec '.spaces[0]' <<< "$space")"
    expect_json 0 ".displayList.displays | index($display) != null" display list
    expect_json 0 ".spaceList.groups | any(.[]; .displayIdentifier == $group_id and
      .currentSpaceID == $space_id and (.spaces | index($space_row) != null))" space list
    print "PASS: active display and globally active Space are verified inventory entries"
    if [[ -n "${KC_SMOKE_YABAI_REFERENCE:-}" ]]; then
      expect_yabai_current display '.displayList.displays[0].id'
      expect_yabai_current space '.spaceList.groups[0].spaces[0].id'
    fi
  else
    expect_json 4 '.error == "queryCurrentUnavailable"' display get current
    expect_json 4 '.error == "queryCurrentUnavailable"' space get current
    print "PASS: current display and Space do not guess on unsupported macOS"
  fi
  expect_current_window
fi

if [[ "$mode" == "--indexes" ]]; then
  if [[ "$(/usr/bin/sw_vers -productVersion)" == 27.* ]]; then
    indexed_display="$(kc display get index:1 --json | jq -er '.displayList.displays | select(length == 1) | .[0].id')"
    indexed_space="$(kc space get index:1 --json | jq -er '
      .spaceList.groups | select(length == 1) | .[0].spaces | select(length == 1) | .[0].id
    ')"
    expect_json 0 ".displayList.displays | any(.[]; .id == $indexed_display)" display list
    expect_json 0 ".spaceList.groups | [.[] | .spaces[]][0].id == $indexed_space" space list
    expect_json 4 '.error == "queryTargetNotFound"' display get index:4294967295
    expect_json 4 '.error == "queryTargetNotFound"' space get index:4294967295
    print "PASS: indexed rows match inventory membership and out-of-range lookups fail"
    if [[ -n "${KC_SMOKE_YABAI_REFERENCE:-}" ]]; then
      expect_yabai_indexes display '.displayList.displays | select(length == 1) | .[0].id'
      expect_yabai_indexes space '
        .spaceList.groups | select(length == 1) | .[0].spaces | select(length == 1) | .[0].id
      '
    fi
  else
    expect_json 4 '.error == "queryOrderUnavailable"' display get index:1
    expect_json 4 '.error == "queryOrderUnavailable"' space get index:1
    print "PASS: index selectors report unavailable outside macOS 27"
  fi
fi

if [[ "$mode" == "--ordered" ]]; then
  if [[ "$(/usr/bin/sw_vers -productVersion)" == 27.* ]]; then
    display_filter='.displayList.displays | select(length == 1) | .[0].id'
    space_filter='.spaceList.groups | select(length == 1) | .[0].spaces | select(length == 1) | .[0].id'
    for domain in display space; do
      filter="$display_filter"
      [[ "$domain" != space ]] || filter="$space_filter"
      first_id="$(kc "$domain" get index:1 --json | jq -er "$filter")"
      expect_json 0 "($filter) == $first_id" "$domain" get first
      if [[ -n "${KC_SMOKE_YABAI_REFERENCE:-}" ]]; then
        for selector in first last prev next; do
          expect_yabai_ordered "$domain" "$selector" "$filter"
        done
      else
        print "SKIP: $domain last, prev, and next validation needs KC_SMOKE_YABAI_REFERENCE"
      fi
    done
    print "PASS: first display and Space match index 1"
  else
    expect_json 4 '.error == "queryOrderUnavailable"' display get first
    expect_json 4 '.error == "queryOrderUnavailable"' space get last
    print "PASS: ordered selectors report unavailable outside macOS 27"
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
