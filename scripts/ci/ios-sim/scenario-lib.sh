#!/bin/bash
# shellcheck disable=SC2034

# Helpers for scripts/ci/ios-sim/pr-scenario.sh. Copy this file next to the scenario in the test commit and source it:
#   . "$(dirname "$0")/scenario-lib.sh"
# Ran on the runner (PR 8187, runs 43601841361 and 43605709695): connect_peer and its helpers, peer_cmd, peer_contact_id,
# open_chat, paste_link, wait_match, to_list, close_sheet, text_blocks, find_block. Not yet confirmed there: open_info,
# find_scroll, back_to_app. See /home/user/code/testing/ios.md, "Writing a scenario".

ui=$(dirname "${BASH_SOURCE[0]}")/ui
: "${SIM_UDID:?}" "${UI_OUT:?}" "${RUNNER_TEMP:?}"
cli=$RUNNER_TEMP/backend/bin/simplex-chat
backend=$RUNNER_TEMP/backend
work=${work:-$RUNNER_TEMP/scenario}
mkdir -p "$work"

case "${GITHUB_REF_NAME:-}" in
  *-before) build="base" ;;
  *) build="pr" ;;
esac
echo "scenario build: $build (${GITHUB_REF_NAME:-no branch})"

# setup failures only; a check never calls it
fail() {
  echo "SCENARIO ERROR: $1"
  "$ui" shot scenario-error || true
  exit 1
}

result() {
  echo "SCENARIO: $1 build=$build observed=\"$2\" $3"
}

# --- tree lines: <Type> "<label>" value=<v> at X,Y size WxH

center() {
  local x y w h
  read -r x y w h < <(sed -E 's/.* at (-?[0-9]+),(-?[0-9]+) size ([0-9]+)x([0-9]+).*/\1 \2 \3 \4/' <<< "$1")
  echo "$((x + w / 2)) $((y + h / 2))"
}

line_y() {
  sed -E 's/.* at -?[0-9]+,(-?[0-9]+) size .*/\1/' <<< "$1"
}

tap_line() {
  local c
  c=$(center "$1")
  "$ui" tap-xy "${c% *}" "${c#* }"
}

tap_match() {
  local t line
  t=$("$ui" tree) || return 1
  line=$(grep -E -- "$1" <<< "$t" | head -n 1) || true
  [ -n "$line" ] || return 1
  tap_line "$line"
}

# system alerts can be missing from the tree; their buttons are also looked for by point
tap_alert_button() {
  local label p element
  for label in "$@"; do
    if "$ui" tap "$label" 1 > /dev/null 2>&1; then
      return 0
    fi
  done
  for p in "275 430" "275 460" "275 490" "275 518" "275 550" "275 580"; do
    # shellcheck disable=SC2086
    element=$("$ui" point $p 2> /dev/null || true)
    for label in "$@"; do
      if grep -qF "\"$label\"" <<< "$element"; then
        # shellcheck disable=SC2086
        "$ui" tap-xy $p
        return 0
      fi
    done
  done
  return 1
}

# waits for a tree line matching the regex; answers paste permission alerts meanwhile
wait_match() {
  local want=$1 secs=$2 deadline t
  deadline=$((SECONDS + secs))
  while :; do
    t=$("$ui" tree 2> /dev/null) || t=""
    if grep -qE -- "$want" <<< "$t"; then
      return 0
    fi
    [ "$SECONDS" -lt "$deadline" ] || return 1
    tap_alert_button "Allow Paste" Allow > /dev/null 2>&1 || true
    sleep 1
  done
}

find_scroll() {
  local line y
  for _ in 1 2 3 4 5 6 7 8; do
    line=$("$ui" tree | grep -E -- "$1" | head -n 1) || true
    if [ -n "$line" ]; then
      y=$(line_y "$line")
      if [ "$y" -ge 100 ] && [ "$y" -le 800 ]; then
        echo "$line"
        return 0
      fi
    fi
    "$ui" swipe 201 650 201 350
  done
  return 1
}

# message texts and file names in chat items have empty labels: StaticText "" ... size WxH.
# text_blocks MIN MAX: the on-screen StaticText lines whose height is in [MIN, MAX] points
text_blocks() {
  "$ui" tree | grep -E '^StaticText ' | while IFS= read -r l; do
    read -r _ y _ h < <(sed -E 's/.* at (-?[0-9]+),(-?[0-9]+) size ([0-9]+)x([0-9]+).*/\1 \2 \3 \4/' <<< "$l")
    if [ "$h" -ge "$1" ] && [ "$h" -le "$2" ] && [ "$y" -ge 90 ] && [ "$y" -le 780 ]; then
      echo "$l"
    fi
  done
}

# scrolls toward older, then newer messages until a text block in the range is on screen
find_block() {
  local found
  for dir in none older older older older newer newer newer newer newer newer newer newer newer; do
    case $dir in
      older) "$ui" swipe 201 250 201 650 ;;
      newer) "$ui" swipe 201 650 201 250 ;;
    esac
    found=$(text_blocks "$1" "$2" | tail -n 1) || true
    if [ -n "$found" ]; then
      echo "$found"
      return 0
    fi
  done
  return 1
}

# --- navigation

in_list() {
  "$ui" tree | grep -qE '^Button "Compose" '
}

dismiss_lock() {
  if "$ui" tree | grep -qF '"SimpleX Lock"'; then
    tap_match '^Button "Cancel" ' || "$ui" tap Cancel 3 || true
  fi
}

to_list() {
  for _ in 1 2 3 4; do
    dismiss_lock
    if in_list; then
      return 0
    fi
    "$ui" tap Back 2 || tap_match '^Button "[^"]*" .* at ([0-9]|[1-5][0-9]),([5-9][0-9]|1[01][0-9]) size [0-9]{1,2}x' || true
    sleep 1
  done
  "$ui" relaunch || fail "the app did not restart"
  in_list || fail "no chat list after a restart"
}

close_sheet() {
  if ! in_list && ! grep -qE '"Arrow Up Circle"|"Mic"|"Connect"' <<< "$("$ui" tree)"; then
    "$ui" swipe 201 90 201 820
    sleep 2
  fi
}

# the chat list row containing the text; chat rows have labels, chat items do not
open_chat() {
  local line
  to_list
  line=$("$ui" tree | grep -F -- "$1" | while IFS= read -r l; do
    y=$(line_y "$l")
    if [ "$y" -ge 100 ] && [ "$y" -le 820 ]; then
      echo "$l"
    fi
  done | head -n 1)
  [ -n "$line" ] || return 1
  tap_line "$line"
  sleep 2
}

# the channel or contact name in the chat toolbar opens its info
open_info() {
  tap_match "^[A-Za-z]+ \"[^\"]*$1[^\"]*\" .* at -?[0-9]+,([0-9]|[1-9][0-9]|1[0-9][0-9]) "
}

# a link opened in Safari sends the app to the background
back_to_app() {
  xcrun simctl launch "$SIM_UDID" chat.simplex.app > /dev/null 2>&1 || true
  sleep 3
}

set_clipboard() {
  for _ in 1 2 3 4; do
    if "$ui" clipboard "$1"; then
      return 0
    fi
    sleep 5
  done
  fail "could not set the clipboard"
}

tap_paste() {
  local deadline=$((SECONDS + 60))
  until "$ui" tap "Tap to paste link" 2; do
    [ "$SECONDS" -lt "$deadline" ] || fail "could not tap \"Tap to paste link\""
    tap_alert_button Allow OK || true
    sleep 1
  done
}

# pastes a link in the connect sheet; the caller waits for the sheet's next screen
paste_link() {
  to_list
  set_clipboard "$1"
  "$ui" tap Compose || fail "no Compose button"
  "$ui" tap "Scan / Paste link" 15 || fail "no \"Scan / Paste link\""
  wait_match '"Tap to paste link"' 30 || fail "no connect sheet"
  tap_paste
}

# --- CLI peers (the test backend's simplex-chat; needs -f backend=true)

# peer_cmd DB NAME SECS CMD: one command, then online for SECS; output in $work/out
peer_cmd() {
  local db=$1 name=$2 secs=$3 cmd=$4 status=0
  [ -x "$cli" ] || fail "no $cli: start the run with -f backend=true"
  "$cli" -d "$work/$db" -e "$cmd" -t "$secs" --user-display-name "$name" < /dev/null > "$work/out" 2>&1 || status=$?
  echo "::group::$name: $(cut -c1-120 <<< "$cmd")"
  cut -c1-300 "$work/out"
  echo "::endgroup::"
  return "$status"
}

# a background client that accepts connections; its console log does not show events
peer_online() {
  nohup "$cli" -d "$work/$1" -e "/contacts" -t 3600 --user-display-name "$2" < /dev/null > "$work/$1-online.log" 2>&1 &
  echo $! > "$work/$1.pid"
  sleep 5
}

# stops the background client, so that peer_cmd can open its database
peer_offline() {
  [ -f "$work/$1.pid" ] || return 0
  kill -INT "$(cat "$work/$1.pid")" 2> /dev/null || true
  for _ in $(seq 1 30); do
    kill -0 "$(cat "$work/$1.pid")" 2> /dev/null || break
    sleep 1
  done
  rm -f "$work/$1.pid"
}

peer_contacts_ready() {
  [ "$(sqlite3 "$work/$1_chat.db" "SELECT count(*) FROM connections WHERE conn_status = 'ready' AND contact_id IS NOT NULL" 2> /dev/null)" -gt 0 ] 2> /dev/null
}

# the id of the peer's newest contact, for /_send @<id> json [...]
peer_contact_id() {
  sqlite3 "$work/$1_chat.db" "SELECT contact_id FROM contacts WHERE is_user = 0 AND deleted = 0 ORDER BY contact_id DESC LIMIT 1"
}

# connect_peer DB NAME: the app connects by the peer's 1-time link; the peer is offline afterwards
connect_peer() {
  local db=$1 name=$2 inv deadline
  peer_cmd "$db" "$name" 5 "/c" || fail "$name could not create a 1-time link"
  inv=$(grep -m 1 -oE 'https://[^ ]+/i#[^ ]+' "$work/out") || inv=$(grep -m 1 -oE 'simplex:/invitation#[^ ]+' "$work/out") || true
  [ -n "$inv" ] || fail "no 1-time link in $name's output"
  peer_online "$db" "$name"
  paste_link "$inv"
  wait_match '"Open new chat"|"Connect"' 90 || fail "no \"Open new chat\" after pasting $name's link"
  "$ui" tap "Open new chat" 5 || true
  wait_match '"Connect"' 30 || fail "no \"Connect\" button"
  tap_match '^Button "Connect" ' || "$ui" tap Connect || fail "could not tap \"Connect\""
  deadline=$((SECONDS + 300))
  until peer_contacts_ready "$db"; do
    [ "$SECONDS" -lt "$deadline" ] || fail "$name did not connect in 300 s"
    sleep 3
  done
  peer_offline "$db"
  echo "$name is connected"
}

stop_peers() {
  local f
  for f in "$work"/*.pid; do
    [ -f "$f" ] && kill -INT "$(cat "$f")" 2> /dev/null || true
  done
}
trap stop_peers EXIT
