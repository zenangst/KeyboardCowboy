#!/bin/zsh
set -euo pipefail

root="${0:A:h:h}"
if [[ $# != 2 ]]; then
  print -u2 "Usage: $0 <signed Release app> <signed replacement Release app>"
  exit 2
fi
if ! command -v jq > /dev/null; then
  print -u2 "This smoke test requires jq."
  exit 1
fi

requirement='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
for source_app in "$@"; do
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
  result="$(kc "$@" --json)" || actual_exit=$?
  if [[ "$actual_exit" != "$expected_exit" ]] || ! jq -e "$check" <<< "$result" > /dev/null; then
    print -u2 "kc $*: expected exit $expected_exit and $check; got exit $actual_exit: $result"
    exit 1
  fi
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

stop_service
check_offline
mv "$app" "$scratch/Original.app"
/usr/bin/ditto "$2" "$app"
start_service
check_online
print "PASS: unchanged PATH link reaches the restarted Service after bundle replacement"
