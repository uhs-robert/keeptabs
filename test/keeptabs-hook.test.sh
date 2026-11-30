#!/usr/bin/env bash
# Feed sample hook payloads to keeptabs-hook against a temp state dir.
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export XDG_RUNTIME_DIR HOME
XDG_RUNTIME_DIR="$(mktemp -d)"
HOME="$XDG_RUNTIME_DIR/home"
mkdir -p "$HOME/.claude/sessions" "$XDG_RUNTIME_DIR/bin"
# A hyprctl that reports no active window, so no session counts as focused and every case
# asserts one exact state whether or not the test runs inside a focused agent session.
printf '#!/bin/sh\necho {}\n' >"$XDG_RUNTIME_DIR/bin/hyprctl"
chmod +x "$XDG_RUNTIME_DIR/bin/hyprctl"
PATH="$XDG_RUNTIME_DIR/bin:$PATH"
# No TMUX or NVIM in its environment, so the hook has no pane or buffer to ask about.
env -u TMUX -u TMUX_PANE -u NVIM sleep 600 &
agent_pid=$!
trap 'kill $agent_pid 2>/dev/null; rm -rf "$XDG_RUNTIME_DIR"' EXIT
state_file="$XDG_RUNTIME_DIR/keeptabs/s1.json"
fails=0

# expect <label> <expected state or "none"> <hook arg> <payload>
expect() {
  rm -f "$state_file"
  AGENT_PID=$agent_pid "$root/bin/keeptabs-hook" "$3" <<<"$4"
  local got=none
  [[ -f "$state_file" ]] && got="$(jq -r .state "$state_file")"
  if [[ "$got" == "$2" ]]; then echo "ok   $1"; else
    echo "FAIL $1: want $2, got $got"
    fails=$((fails + 1))
  fi
}

expect "main PostToolUse writes running" running running '{"session_id":"s1","hook_event_name":"PostToolUse"}'
expect "main PreToolUse AskUserQuestion writes waiting" waiting waiting '{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"AskUserQuestion"}'
expect "subagent PostToolUse writes nothing" none running '{"session_id":"s1","hook_event_name":"PostToolUse","agent_id":"a1","agent_type":"Explore"}'
expect "subagent PostToolUseFailure writes nothing" none tool-failure '{"session_id":"s1","hook_event_name":"PostToolUseFailure","agent_id":"a1","agent_type":"Explore"}'

stop='"session_id":"s1","hook_event_name":"Stop"'
task='{"id":"t1","type":"shell","status":"running","description":"d"}'
expect "Stop with Working. and a task stays running" running done "{$stop,\"last_assistant_message\":\"Working.\",\"background_tasks\":[$task]}"
expect "Stop with Waiting. and a task stays running" running done "{$stop,\"last_assistant_message\":\"Waiting.\",\"background_tasks\":[$task]}"
expect "Stop with padded Working. stays running" running done "{$stop,\"last_assistant_message\":\"  Working.\\n\",\"background_tasks\":[$task]}"
expect "Stop with Idle. is done" done done "{$stop,\"last_assistant_message\":\"Idle.\",\"background_tasks\":[$task]}"
expect "Stop with Working. and no tasks is done" done done "{$stop,\"last_assistant_message\":\"Working.\",\"background_tasks\":[]}"
expect "Stop with Working. and null tasks is done" done done "{$stop,\"last_assistant_message\":\"Working.\",\"background_tasks\":null}"
expect "Stop with Working. and missing tasks is done" done done "{$stop,\"last_assistant_message\":\"Working.\"}"
expect "Stop with null message and a task is done" done done "{$stop,\"last_assistant_message\":null,\"background_tasks\":[$task]}"
expect "Stop with missing message and a task is done" done done "{$stop,\"background_tasks\":[$task]}"
expect "Stop with a longer message ending in Working. is done" done done "{$stop,\"last_assistant_message\":\"All set. Working.\",\"background_tasks\":[$task]}"
expect "Working. outside Stop is done" done done "{\"session_id\":\"s1\",\"hook_event_name\":\"SubagentStop\",\"last_assistant_message\":\"Working.\",\"background_tasks\":[$task]}"

# check <label> <want> <got>
check() {
  if [[ "$3" == "$2" ]]; then echo "ok   $1"; else
    echo "FAIL $1: want '$2', got '$3'"
    fails=$((fails + 1))
  fi
}
# hook <state> <payload>: run the hook as the sleep process standing in for the agent.
hook() { AGENT_PID=$agent_pid "$root/bin/keeptabs-hook" "$1" <<<"$2"; }
summary() { jq -r '"\(.state) \(.since) \(.background // false)"' "$state_file"; }
# Claude's own status file: idle, stamped far in the future so it is newer than any since.
printf '{"status":"idle","statusUpdatedAt":99999999999999}' >"$HOME/.claude/sessions/$agent_pid.json"
tick() {
  rm -f "$XDG_RUNTIME_DIR/keeptabs-status/seen-s1"
  "$root/bin/keeptabs-status" --once >/dev/null
}
working="{$stop,\"last_assistant_message\":\"Working.\",\"background_tasks\":[$task]}"
report="{$stop,\"last_assistant_message\":\"Report.\",\"background_tasks\":[]}"

rm -f "$state_file"
hook running '{"session_id":"s1","hook_event_name":"UserPromptSubmit"}'
jq '.since = 1000' "$state_file" >"$state_file.t" && mv "$state_file.t" "$state_file"
hook done "$working"
check "Working. Stop keeps running, the since clock and sets background" "running 1000 true" "$(summary)"
tick
check "watcher leaves a Working. session running" "running 1000 true" "$(summary)"
hook done "$working"
check "a repeated Working. Stop changes nothing" "running 1000 true" "$(summary)"
hook running '{"session_id":"s1","hook_event_name":"PostToolUse"}'
check "the next tool call clears background" "running false" "$(summary | cut -d" " -f1,3)"
tick
check "watcher still marks an interrupted session done afterwards" "done" "$(jq -r .state "$state_file")"

rm -f "$state_file"
hook running '{"session_id":"s1","hook_event_name":"UserPromptSubmit"}'
hook done "$working"
hook done "$report"
check "a later Stop with a report writes done" "done false" "$(summary | cut -d" " -f1,3)"

# An unseen report stays done through a notice turn, and Working. then keeps it done.
unseen() { jq -r '.unseen_report // false' "$state_file"; }
rm -f "$state_file"
hook running '{"session_id":"s1","hook_event_name":"UserPromptSubmit"}'
hook done "$report"
check "a real report marks the session unseen" "done true" "$(jq -r '"\(.state) \(.unseen_report // false)"' "$state_file")"
hook running '{"session_id":"s1","hook_event_name":"UserPromptSubmit"}'
hook running '{"session_id":"s1","hook_event_name":"PostToolUse"}'
check "a notice turn with tools keeps the mark while running" "running true" "$(jq -r '"\(.state) \(.unseen_report // false)"' "$state_file")"
hook done "$working"
check "Working. after an unseen report stays done" "done true false" "$(jq -r '"\(.state) \(.unseen_report // false) \(.background // false)"' "$state_file")"
hook done "$working"
check "a repeated Working. leaves it done" "done true" "$(jq -r '"\(.state) \(.unseen_report // false)"' "$state_file")"

# Seen through the idle path, then Working. is running.
hook idle '{"session_id":"s1","hook_event_name":"SessionStart"}'
check "idle clears the mark" "idle false" "$(jq -r '"\(.state) \(.unseen_report // false)"' "$state_file")"
hook running '{"session_id":"s1","hook_event_name":"PostToolUse"}'
hook done "$working"
check "Working. after a seen report is running" "running false" "$(jq -r '"\(.state) \(.unseen_report // false)"' "$state_file")"

# Working. with no earlier report is running; the report that follows is unseen.
rm -f "$state_file"
hook done "$working"
check "Working. without a report is running" "running false" "$(jq -r '"\(.state) \(.unseen_report // false)"' "$state_file")"
hook done "$report"
check "the report after Working. is unseen" "done true" "$(jq -r '"\(.state) \(.unseen_report // false)"' "$state_file")"

# Working. while the owner looks at the window: seen, so running.
rm -f "$state_file"
hook done "$report"
printf '#!/bin/sh\necho "{\\"pid\\": %s}"\n' "$agent_pid" >"$XDG_RUNTIME_DIR/bin/hyprctl"
hook running '{"session_id":"s1","hook_event_name":"PostToolUse"}'
hook done "$working"
check "Working. on a focused session with an unseen report is running" "running false" "$(jq -r '"\(.state) \(.unseen_report // false)"' "$state_file")"
printf '#!/bin/sh\necho {}\n' >"$XDG_RUNTIME_DIR/bin/hyprctl"

exit $((fails > 0))
