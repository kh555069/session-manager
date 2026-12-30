#!/usr/bin/env bash
source "$(dirname "$0")/lib.sh"

export TM_BACKGROUND_MIN=0

# A fake claude that starts one command the way Claude Code does (a zsh with a
# shell-snapshots preamble and the command in eval), plus one helper process
claude_with_command() {
  mkdir -p "$HOME/.claude/shell-snapshots" "$TEST_TMP/work"
  : > "$HOME/.claude/shell-snapshots/s.sh"
  # The wrapper text comes from a file, so quotes in $1 reach zsh unchanged
  printf '%s' "source $HOME/.claude/shell-snapshots/s.sh 2>/dev/null || true && eval '$1' < /dev/null && pwd -P >| /dev/null" > "$TEST_TMP/wrapper"
  cat > "$TEST_TMP/bin/claude" <<EOF
#!/bin/bash
cd "$TEST_TMP/work"
/bin/zsh -c "\$(cat "$TEST_TMP/wrapper")" &
/bin/sh -c "sleep 601; echo helper" &
wait
EOF
  chmod +x "$TEST_TMP/bin/claude"
  tmux new-session -d -s "$2" -c "$TEST_TMP" "$TEST_TMP/bin/claude"
  sleep 0.6
}

# Run tm without the color codes in its output
plain() {
  "$TM" "$@" 2>&1 | sed $'s/\x1b\\[[0-9;]*m//g'
}

programs() {
  json "[p['command'] for s in d['sessions'] if s['name'] == '$1' for w in s['windows'] for q in w['panes'] for p in q['background']]" < "$TEST_TMP/bin/snapshots/sessions.json"
}

test_records_agent_command_only() {
  claude_with_command 'sleep 602; echo "done"' a
  assert_contains "$(plain save)" "1 background programs" count
  assert_eq '["sleep 602; echo \"done\""]' "$(programs a)" original-command
  local dir; dir=$(json "d['sessions'][0]['windows'][0]['panes'][0]['background'][0]['path']" < "$TEST_TMP/bin/snapshots/sessions.json")
  assert_eq "$(cd "$TEST_TMP/work" && pwd -P)" "$dir" directory
}

test_records_program_in_shell_pane() {
  tmux -f /dev/null new-session -d -s a -c "$TEST_TMP" /bin/bash
  tmux send-keys -t a "sleep 603" Enter
  sleep 0.6
  "$TM" save >/dev/null
  assert_eq '["sleep 603"]' "$(programs a)" program
}

test_idle_shell_has_none() {
  tmux -f /dev/null new-session -d -s a -c "$TEST_TMP" /bin/bash
  sleep 0.3
  assert_contains "$(plain save)" "0 background programs" count
  assert_eq '[]' "$(programs a)" empty
  assert_contains "$("$TM" background)" "No background programs" message
}

# cron runs tm with a PATH that has neither tmux nor lsof
test_records_under_cron_path() {
  claude_with_command 'sleep 607' a
  env -i HOME="$HOME" TMUX_TMPDIR="$TMUX_TMPDIR" TM_BACKGROUND_MIN=0 PATH=/usr/bin:/bin /bin/bash "$TM" save >/dev/null
  assert_eq '["sleep 607"]' "$(programs a)" program
  local dir; dir=$(json "d['sessions'][0]['windows'][0]['panes'][0]['background'][0]['path']" < "$TEST_TMP/bin/snapshots/sessions.json")
  assert_eq "$(cd "$TEST_TMP/work" && pwd -P)" "$dir" directory
}

test_unreadable_process_list_is_not_none() {
  new_session a
  printf '#!/bin/bash\nexit 1\n' > "$TEST_TMP/bin/ps"; chmod +x "$TEST_TMP/bin/ps"
  local out; out=$(PATH="$TEST_TMP/bin:$PATH" plain save)
  assert_contains "$out" "Could not list background programs" warning
  assert_eq "null" "$(json "d['sessions'][0]['windows'][0]['panes'][0]['background']" < "$TEST_TMP/bin/snapshots/sessions.json")" unknown
}

test_short_commands_left_out() {
  new_session a
  TM_BACKGROUND_MIN=60 "$TM" save >/dev/null
  assert_eq '[]' "$(programs a)" too-young
}

test_secrets_masked_and_owner_only() {
  claude_with_command 'sleep 604; API_TOKEN=abc123 PATH=/keepme x --password hunter2 https://u:pw9@h/ "Authorization: Bearer zzz9"' a
  "$TM" save >/dev/null
  local out; out=$(programs a)
  local s; for s in abc123 hunter2 pw9 zzz9; do assert_not_contains "$out" "$s" "secret-$s"; done
  assert_contains "$out" "PATH=/keepme" kept
  assert_eq "-rw-------" "$(ls -l "$TEST_TMP/bin/snapshots/sessions.json" | cut -c1-10)" mode
}

test_restore_lists_but_does_not_restart() {
  # First, so the server's own command line does not match the pgrep below
  new_session keep
  claude_with_command 'sleep 605' a
  "$TM" save >/dev/null
  local pid; for pid in $(pgrep -f "$TEST_TMP/bin/claude") $(pgrep -f 'sleep 605'); do kill "$pid" 2>/dev/null; done
  sleep 0.6
  local out; out=$(plain restore)
  assert_contains "$out" "1 background programs were running and have NOT been restarted" title
  assert_contains "$out" "a:0.0" pane
  assert_contains "$out" "sleep 605" command
  assert_not_contains "$out" "keep:0.0" existing-session-left-out
  [[ -z "$(pgrep -f 'sleep 605')" ]] || fail "program was restarted"
}

test_background_command() {
  claude_with_command 'sleep 606' a
  new_session b
  "$TM" save >/dev/null
  local out; out=$("$TM" background a)
  assert_contains "$out" "sleep 606" command
  assert_not_contains "$out" "b:0.0" other-session
  "$TM" background nosuch >/dev/null 2>&1 && fail "unknown session accepted"
  "$TM" background --bad >/dev/null 2>&1 && fail "unknown option accepted"
  return 0
}

test_old_snapshot_without_record() {
  new_session a
  "$TM" save >/dev/null
  python3 - "$TEST_TMP/bin/snapshots/sessions.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for s in d["sessions"]:
    for w in s["windows"]:
        for p in w["panes"]:
            del p["background"]
json.dump(d, open(sys.argv[1], "w"))
PY
  assert_contains "$("$TM" background)" "without this record" message
}

run_tests
