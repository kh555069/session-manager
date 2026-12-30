#!/usr/bin/env bash
source "$(dirname "$0")/lib.sh"

test_tm_version() {
  assert_contains "$("$TM" --version)" "tm v1.0.0" version
}

test_tmux_is_isolated() {
  new_session iso
  assert_eq "iso" "$(tmux ls -F '#{session_name}')" sessions
}

# Interactive shells ignore TERM; a server left behind here stays for good
test_teardown_ends_interactive_shells() {
  tmux -f /dev/null new-session -d -s a -c "$TEST_TMP" /bin/bash
  tmux split-window -d -t a /bin/zsh
  sleep 0.5
  local server; server=$(tmux display-message -p '#{pid}')
  teardown_env
  kill -0 "$server" 2>/dev/null && fail "tmux server still running"
  return 0
}

run_tests
