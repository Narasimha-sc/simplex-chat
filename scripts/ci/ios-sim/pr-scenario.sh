#!/bin/bash

# PR 8259: readable error text in alerts.
#   C1  Bob sends a file; the app receives it; the stored encrypted file is overwritten with zeros; tapping the file
#       shows "Error decrypting file". pr: the decryption error from the core; base: "The operation couldn't be completed.
#       (SimpleXChat.RuntimeError error 1.)"
# Exits 0 whatever the checks show; non-zero only when the setup could not run.

set -euo pipefail
work=$RUNNER_TEMP/pr8259
# shellcheck source=scenario-lib.sh
. "$(dirname "$0")/scenario-lib.sh"

# the file icon: an unlabelled image 30 points high (23x30 for doc.fill, run 49002079045)
file_tile() {
  "$ui" tree | grep -E '^Image "" value=null at [0-9]+,[0-9]+ size [0-9]+x30$' | while IFS= read -r l; do
    y=$(line_y "$l")
    if [ "$y" -ge 90 ] && [ "$y" -le 790 ]; then
      echo "$l"
    fi
  done | tail -n 1
}

tap_file() {
  local line
  line=$(file_tile) || line=""
  [ -n "$line" ] || return 1
  tap_line "$line"
}

stored_file() {
  local data group
  data=$(xcrun simctl get_app_container "$SIM_UDID" chat.simplex.app data 2> /dev/null) || data=""
  group=$(xcrun simctl get_app_container "$SIM_UDID" chat.simplex.app group.chat.simplex.app 2> /dev/null) || group=""
  find ${data:+"$data"} ${group:+"$group"} -path '*app_files*' -name 'quarterly-report*' -type f 2> /dev/null | head -n 1
}

# setup: may fail
head -c 3000 /dev/urandom > "$work/quarterly-report.bin"
connect_peer bob Bob
ct=$(peer_contact_id bob)
msg=$(jq -cn --arg p "$work/quarterly-report.bin" '[{filePath: $p, msgContent: {type: "file", text: ""}}]')
peer_cmd bob Bob 60 "/_send @$ct json $msg" || fail "Bob could not send the file"
close_sheet
open_chat Bob || fail "no chat with Bob"
"$ui" shot C1-file-offered
tap_file || fail "no file item"
if wait_match '"Close"|"Save to Files"|"Copy"' 180; then
  "$ui" shot C1-share-sheet
  tap_match '^Button "Close" ' || "$ui" swipe 201 300 201 820 || true
  sleep 2
else
  "$ui" shot C1-no-share-sheet
fi
f=$(stored_file)
[ -n "$f" ] || fail "the received file is not stored"
size=$(wc -c < "$f" | tr -d ' ')
echo "stored file: $(basename "$f"), $size bytes"
dd if=/dev/zero of="$f" bs="$size" count=1 conv=notrunc 2> /dev/null || fail "could not overwrite the stored file"

# C1: never calls fail
if ! tap_file; then
  "$ui" shot C1-no-file
  c1="no file item"
elif wait_match '"Error decrypting file"' 30; then
  "$ui" shot C1-alert
  c1=$("$ui" tree | grep -oE '"Error: [^"]*"' | head -n 1) || c1=""
  [ -n "$c1" ] || c1="alert without an Error: line in the tree"
  tap_alert_button OK Ok || true
else
  "$ui" shot C1-no-alert
  c1="no alert"
fi
result C1 "$c1" "(pr: the core's decryption error; base: The operation couldn't be completed. (SimpleXChat.RuntimeError error 1.))"
to_list
