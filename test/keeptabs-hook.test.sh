#!/usr/bin/env bash
# Feed sample hook payloads to keeptabs-hook against a temp state dir.
# Nothing here may reach the owner's own tmux, nvim, kitty or Hyprland.
unset TMUX TMUX_PANE NVIM NVIM_LISTEN_ADDRESS KITTY_LISTEN_ON KITTY_PID KITTY_WINDOW_ID KITTY_PUBLIC_KEY \
  HYPRLAND_INSTANCE_SIGNATURE WAYLAND_DISPLAY DISPLAY CLAUDE_PID CLAUDE_PROJECT_DIR KEEPTABS_CONFIG \
  XDG_CONFIG_HOME KT_CLAUDE_WINDOW KT_COLOR AGENT_PID
# Every variable the hook or lib.sh reads to find a pid, pane, socket or config is gone, and so is
# every CLAUDE_CODE_* one.
while IFS= read -r leaked; do unset "$leaked"; done < <(compgen -v | grep -E '^(CLAUDE_CODE_|KT_|KITTY_)')
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export XDG_RUNTIME_DIR HOME
XDG_RUNTIME_DIR="$(mktemp -d)"
HOME="$XDG_RUNTIME_DIR/home"
mkdir -p "$HOME/.claude/sessions" "$XDG_RUNTIME_DIR/bin"
# A hyprctl that reports no active window, so no session counts as focused and every case
# asserts one exact state whether or not the test runs inside a focused agent session.
printf '#!/bin/sh\necho {}\n' >"$XDG_RUNTIME_DIR/bin/hyprctl"
chmod +x "$XDG_RUNTIME_DIR/bin/hyprctl"
# A tmux that records its calls and does nothing else, so no run reaches a real server.
printf '#!/bin/sh\necho "$*" >>"$XDG_RUNTIME_DIR/tmux_calls"\n' >"$XDG_RUNTIME_DIR/bin/tmux"
chmod +x "$XDG_RUNTIME_DIR/bin/tmux"
PATH="$XDG_RUNTIME_DIR/bin:$PATH"
# No TMUX or NVIM in its environment, so the hook has no pane or buffer to ask about.
env -u TMUX -u TMUX_PANE -u NVIM sleep 600 &
agent_pid=$!
# Every hook, pick and drop call finds this process, never the one that runs the test.
export AGENT_PID=$agent_pid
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
expect "Stop with Idle. and a task stays running" running done "{$stop,\"last_assistant_message\":\"Idle.\",\"background_tasks\":[$task]}"
expect "Stop with Working. and no tasks is idle" idle done "{$stop,\"last_assistant_message\":\"Working.\",\"background_tasks\":[]}"
expect "Stop with Working. and null tasks is idle" idle done "{$stop,\"last_assistant_message\":\"Working.\",\"background_tasks\":null}"
expect "Stop with Working. and missing tasks is idle" idle done "{$stop,\"last_assistant_message\":\"Working.\"}"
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
claude_idle() { printf '{"status":"idle","statusUpdatedAt":99999999999999}' >"$HOME/.claude/sessions/$agent_pid.json"; }
claude_gone() { rm -f "$HOME/.claude/sessions/$agent_pid.json"; }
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
check "Working. after an unseen report stays done" "done true true" "$(jq -r '"\(.state) \(.unseen_report // false) \(.background // false)"' "$state_file")"
hook done "$working"
check "a repeated Working. leaves it done" "done true" "$(jq -r '"\(.state) \(.unseen_report // false)"' "$state_file")"

# Seen through the idle path (pick, status), then Working. is running.
hook idle '{"session_id":"s1"}'
check "an event-less idle write (pick, status) on a held session shows running" "running false" "$(jq -r '"\(.state) \(.unseen_report // false)"' "$state_file")"
hook done '{"session_id":"s1","hook_event_name":"Stop","last_assistant_message":"Report."}'
hook idle '{"session_id":"s1"}'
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

fields() { jq -r '"\(.state) unseen=\(.unseen_report // false) bg=\(.background // false) working=\(.working // false)"' "$state_file"; }
focus() { printf '#!/bin/sh\necho "{\\"pid\\": %s}"\n' "$agent_pid" >"$XDG_RUNTIME_DIR/bin/hyprctl"; }
unfocus() { printf '#!/bin/sh\necho {}\n' >"$XDG_RUNTIME_DIR/bin/hyprctl"; }
agent_task='{"id":"a1","type":"subagent","status":"running","description":"d"}'
agent_working="{$stop,\"last_assistant_message\":\"Working.\",\"background_tasks\":[$agent_task]}"
prompt='{"session_id":"s1","hook_event_name":"UserPromptSubmit"}'
tool='{"session_id":"s1","hook_event_name":"PostToolUse"}'

claude_gone

# Claude stays busy while an agent runs, so only shells and monitors get the watcher guard.
rm -f "$state_file"
hook running "$prompt"
hook done "$agent_working"
check "Working. with an agent task sets no watcher guard" "running unseen=false bg=false working=true" "$(fields)"
claude_idle
tick
claude_gone
check "watcher still ends an interrupted agent session" "done" "$(jq -r .state "$state_file")"

# Looking at the window during a notice turn clears the mark, and the later Working. is running.
rm -f "$state_file"
hook running "$prompt"
hook done "$report"
hook running "$tool"
focus
tick
check "focus while running clears the unseen mark" "running unseen=false bg=false working=false" "$(fields)"
unfocus
hook done "$working"
check "Working. after the look is running" "running unseen=false bg=true working=true" "$(fields)"

# Opening a held done session while work runs shows running at once.
rm -f "$state_file"
hook running "$prompt"
hook done "$report"
hook running "$tool"
hook done "$agent_working"
check "a held Working. stays done and records the work" "done unseen=true bg=false working=true" "$(fields)"
focus
tick
check "opening a held session shows running" "running unseen=false bg=false working=true" "$(fields)"
unfocus

# A done session with no work in flight drops to idle when opened.
rm -f "$state_file"
hook running "$prompt"
hook done "$report"
focus
tick
check "opening a plain done session shows idle" "idle unseen=false bg=false working=false" "$(fields)"
unfocus

# Compaction writes SessionStart idle; it must not hide an unseen report.
rm -f "$state_file"
hook done "$report"
hook idle '{"session_id":"s1","hook_event_name":"SessionStart","source":"compact"}'
check "SessionStart compact keeps the mark" "idle unseen=true bg=false working=false" "$(fields)"
hook idle '{"session_id":"s1","hook_event_name":"SessionStart","source":"startup"}'
check "SessionStart startup clears the mark" "idle unseen=false bg=false working=false" "$(fields)"

# The watcher can write done before the Stop hook does; the report is still unseen.
rm -f "$state_file"
hook running "$prompt"
hook done '{"session_id":"s1"}'
hook done "$report"
check "a Stop after the watcher's done still marks the report" "done unseen=true bg=false working=false" "$(fields)"
rm -f "$state_file"
hook done "{\"session_id\":\"s1\",\"hook_event_name\":\"StopFailure\"}"
check "StopFailure marks the error unseen" "done unseen=true bg=false working=false" "$(fields)"

# The color rule. Each row of: a Stop is a report unless its message is Working., Idle. or
# Waiting.; a report is done until looked at; otherwise running work shows running, else idle.
stop_with() { # <message> [task json]: a Claude Stop payload
  jq -nc --arg m "$1" --argjson t "[${2:-}]" '{session_id: "s1", hook_event_name: "Stop", last_assistant_message: $m, background_tasks: $t}'
}
look='{"session_id":"s1"}'
rm -f "$state_file"
hook done "$(stop_with "Report." "$task")"
check "rule: a report with work running is done and unseen" "done unseen=true bg=true working=true" "$(fields)"
rm -f "$state_file"
hook done "$(stop_with "Report.")"
check "rule: a report with no work is done and unseen" "done unseen=true bg=false working=false" "$(fields)"
rm -f "$state_file"
hook done "$(stop_with "Working." "$task")"
check "rule: Working. with work and no report is running" "running unseen=false bg=true working=true" "$(fields)"
rm -f "$state_file"
hook done "$(stop_with "Idle." "$agent_task")"
check "rule: Idle. with work and no report is running" "running unseen=false bg=false working=true" "$(fields)"
rm -f "$state_file"
hook done "$(stop_with "Idle.")"
check "rule: Idle. with no earlier report is idle" "idle unseen=false bg=false working=false" "$(fields)"
rm -f "$state_file"
hook done "$(stop_with "Waiting.")"
check "rule: the old Waiting. with no work is idle" "idle unseen=false bg=false working=false" "$(fields)"
rm -f "$state_file"
hook done "$(stop_with $'  Idle.  \n')"
check "rule: Idle. with trailing whitespace is idle" "idle unseen=false bg=false working=false" "$(fields)"
rm -f "$state_file"
hook done "$(stop_with "All set. Working." "$task")"
check "rule: a report that ends in Working. is done" "done unseen=true bg=true working=true" "$(fields)"

rm -f "$state_file"
hook done "$(stop_with "Report.")"
hook done "$(stop_with "Idle.")"
check "rule: Idle. keeps an unseen report done" "done unseen=true bg=false working=false" "$(fields)"
hook done "$(stop_with "Working." "$task")"
check "rule: Working. keeps an unseen report done and records the work" "done unseen=true bg=true working=true" "$(fields)"
hook done "$(stop_with "Second report.")"
check "rule: a second report before the first is seen stays done" "done unseen=true bg=false working=false" "$(fields)"

# A report that arrives while the window has focus is already looked at.
focus
rm -f "$state_file"
hook done "$(stop_with "Report." "$agent_task")"
check "rule: a focused report with work is running" "running unseen=false bg=false working=true" "$(fields)"
rm -f "$state_file"
hook done "$(stop_with "Report.")"
check "rule: a focused report with no work is idle" "idle unseen=false bg=false working=false" "$(fields)"
unfocus

# Looking at an unseen report goes to running with work, else idle.
rm -f "$state_file"
hook done "$(stop_with "Report." "$task")"
hook idle "$look"
check "rule: seeing a report with work running is running" "running unseen=false bg=true working=true" "$(fields)"
rm -f "$state_file"
hook done "$(stop_with "Report.")"
hook idle "$look"
check "rule: seeing a report with no work is idle" "idle unseen=false bg=false working=false" "$(fields)"

# Codex sends no background field.
codex_hook() { AGENT_PID=$agent_pid "$root/bin/keeptabs-hook" done codex <<<"$1"; }
rm -f "$state_file"
codex_hook "{$stop,\"last_assistant_message\":\"Report.\"}"
check "rule: a Codex Stop with no background field is done" "done unseen=true bg=false working=false" "$(fields)"
rm -f "$state_file"
codex_hook "{$stop,\"last_assistant_message\":\"Idle.\"}"
check "rule: a Codex Idle. Stop with no background field is idle" "idle unseen=false bg=false working=false" "$(fields)"

# Concurrent writers of one session. A shim pauses the first hook at a chosen program until
# the test has seen the second hook try, so every interleaving here is forced, not timed.
status_dir="$XDG_RUNTIME_DIR/keeptabs-status"
lock_file="$status_dir/lock-s1"
shims="$XDG_RUNTIME_DIR/shims"
export GATE="$XDG_RUNTIME_DIR/gate"
real_jq="$(type -P jq)" real_flock="$(type -P flock)" real_mv="$(type -P mv)"

# make_shim <name> <program>: read the shim's shell code from stdin. Its `pause [stage]` waits
# for the stage's go file, and records when it gives up after 10 s.
make_shim() {
  mkdir -p "$shims/$1"
  {
    # shellcheck disable=SC2016
    printf '#!/bin/sh\n%s\n' 'pause() {
      : >"$GATE/$1reached"
      n=0
      until [ -e "$GATE/$1go" ]; do
        [ $((n += 1)) -gt 500 ] && { : >"$GATE/expired"; return; }
        sleep 0.02
      done
    }'
    cat
  } >"$shims/$1/$2"
  chmod +x "$shims/$1/$2"
}
make_shim paused_writer jq <<<"[ \"\$1\" = -n ] && pause; exec $real_jq \"\$@\""
make_shim paused_rename mv <<<"pause; exec $real_mv \"\$@\""
make_shim paused_focus_check hyprctl <<<'pause; echo {}'
make_shim paused_locker flock <<<"pause; exec $real_flock \"\$@\""
make_shim paused_second_gather flock <<<"[ -e \"\$GATE/go\" ] && { shift 2; : >\"\$GATE/tried\"; exec $real_flock -w 20 \"\$@\"; }; pause; exec $real_flock \"\$@\""
make_shim paused_second_gather hyprctl <<<'pause second_; echo {}'
make_shim paused_tmux tmux <<<'[ "$3" = list-panes ] && pause; exit 0'
# A long wait, so a slow machine never turns a race case into the timeout case.
make_shim patient_locker flock <<<"shift 2; : >\"\$GATE/tried\"; exec $real_flock -w 20 \"\$@\""
make_shim failing_rename mv <<<'echo "mv: no" >&2; exit 1'
make_shim failing_writer jq <<<"[ \"\$1\" = -n ] && { echo 'jq: no' >&2; exit 1; }; exec $real_jq \"\$@\""

reset() {
  rm -f "${state_file:?}" "${state_file:?}".tmp*
  mkdir -p "$GATE"
  reset_gate
}
reset_gate() {
  local name
  for name in reached go second_reached second_go tried finished expired output; do rm -f "${GATE:?}/$name"; done
}
# await <name>...: wait until one of the gate files exists, for at most 10 s.
await() {
  local name n=0
  until ((n++ > 500)); do
    for name in "$@"; do [[ -e "$GATE/$name" ]] && return; done
    sleep 0.02
  done
  echo "FAIL gave up waiting for $*"
  fails=$((fails + 1))
}
# release [stage]: let the paused program go on, unless it already went on by itself.
release() {
  check "the pause lasted until its release" yes "$([[ -e "$GATE/expired" ]] && echo no || echo yes)"
  : >"$GATE/${1:-}go"
}
# shim_hook <shim> <state> <payload>: run the hook with one program replaced.
shim_hook() { PATH="$shims/$1:$PATH" hook "$2" "$3" >>"$GATE/output" 2>&1; }
# start_hook <shim> <state> <payload>: for use with &. The exec makes $! the hook itself.
start_hook() {
  export PATH="$shims/$1:$PATH" AGENT_PID=$agent_pid
  exec "$root/bin/keeptabs-hook" "$2" <<<"$3" >>"$GATE/output" 2>&1
}
fields_or_none() { if [[ -e "$state_file" ]]; then fields 2>&1; else echo none; fi; }
temp_files() { compgen -G "$state_file.tmp*" || echo none; }
lock_state() { if "$real_flock" -n "$lock_file" true; then echo free; else echo held; fi; }

# race <label> <want> <first state> <first payload> <second state> <second payload>
race() {
  local first second
  start_hook paused_writer "$3" "$4" &
  first=$!
  await reached
  {
    shim_hook patient_locker "$5" "$6"
    : >"$GATE/finished"
  } &
  second=$!
  await tried finished
  release
  wait "$first" "$second"
  check "$1" "$2" "$(fields_or_none)"
  check "$1: no output" "" "$(<"$GATE/output")"
  check "$1: no temp file" none "$(temp_files)"
}
look='{"session_id":"s1"}'
end='{"session_id":"s1","hook_event_name":"SessionEnd"}'
set_up_report() {
  reset
  hook running "$prompt"
  hook done "$report"
}

set_up_report
race "a prompt, then seen" "running unseen=false bg=false working=false" running "$prompt" seen "$look"
set_up_report
race "seen, then a prompt" "running unseen=false bg=false working=false" seen "$look" running "$prompt"
reset
hook running "$prompt"
race "the watcher's done, then a Stop report" "done unseen=true bg=false working=false" done "$look" done "$report"
reset
hook running "$prompt"
race "a Stop report, then the watcher's done" "done unseen=true bg=false working=false" done "$report" done "$look"
set_up_report
hook running "$tool"
race "a held Working. Stop, then seen" "running unseen=false bg=true working=true" done "$working" seen "$look"
set_up_report
hook running "$tool"
race "seen, then a Working. Stop" "running unseen=false bg=true working=true" seen "$look" done "$working"
set_up_report
race "seen, then SessionEnd" none seen "$look" end "$end"
reset
hook running "$prompt"
race "the watcher's done, then SessionEnd" none done "$look" end "$end"

set_up_report
hook end "$end"
for late in done idle seen; do
  hook "$late" "$look"
  check "$late with no event after SessionEnd leaves no ghost" none "$(fields_or_none)"
done

reset
hook running "$prompt"
start_hook paused_focus_check done "$look" &
watcher=$!
await reached
hook end "$end"
release
wait "$watcher"
check "SessionEnd between the watcher's first read and its lock leaves no ghost" none "$(fields_or_none)"

# A hook that first reads a state with nothing to change decides again under the lock.
reset
hook running "$prompt"
start_hook paused_locker running "$tool" &
late_tool=$!
await reached finished
hook done "$report"
release
wait "$late_tool"
check "a no-op read before the lock does not count" "running unseen=true bg=false working=false" "$(fields_or_none)"

# The same the other way round: a change decided before the lock is void under it.
set_up_report
start_hook paused_locker seen "$look" &
late_seen=$!
await reached
hook running "$prompt"
hook seen "$look"
jq '.since = 1000' "$state_file" >"$state_file.t" && mv "$state_file.t" "$state_file"
release
wait "$late_seen"
check "a write decided before the lock does not count" "running 1000 false" "$(summary)"

# A write that first looked like a no-op gathers its context late: between two locks, not under one.
set_up_report
start_hook paused_second_gather done "$look" &
late_done=$!
await reached
hook running "$prompt"
release
await second_reached
check "the lock is free during a late gather" free "$(lock_state)"
exec 8<>"$lock_file"
"$real_flock" -w 1 8
release second_
await tried
rm -f "${state_file:?}"
exec 8>&-
wait "$late_done"
check "a late gather decides again under a second lock" none "$(fields_or_none)"

# Corrupt state files: cut off, with a tail, two values, not an object, empty.
for corrupt in '{"id":"s1","sta' '{"id":"s1","state":"done"}ne"}' '{"state":"done"}{"state":"idle"}' '[1]' ''; do
  reset
  printf '%s' "$corrupt" >"$state_file"
  hook running "$tool" >"$GATE/output" 2>&1
  check "a write repairs the corrupt file '$corrupt'" "running unseen=false bg=false working=false" "$(fields_or_none)"
  check "a write repairs the corrupt file '$corrupt': no output" "" "$(<"$GATE/output")"
done

# Locking trouble never stops a write.
reset
exec 8<>"$lock_file"
"$real_flock" 8
started_us="${EPOCHREALTIME/./}"
hook running "$prompt" >"$GATE/output" 2>&1 8>&-
status=$?
waited_ms=$(((${EPOCHREALTIME/./} - started_us) / 1000))
check "a held lock: exit status, output, record" "0  running unseen=false bg=false working=false" "$status $(<"$GATE/output") $(fields_or_none)"
check "a held lock: waits one second" yes "$( ((waited_ms >= 900 && waited_ms < 5000)) && echo yes || echo "$waited_ms ms")"
hook end "$end" >"$GATE/output" 2>&1 8>&-
check "a held lock: SessionEnd still deletes" "0  none" "$? $(<"$GATE/output") $(fields_or_none)"
exec 8>&-

no_flock="$XDG_RUNTIME_DIR/no_flock"
mkdir "$no_flock"
for program in bash env cat jq readlink mkdir mv rm tr sed awk tac grep; do
  ln -s "$(type -P "$program")" "$no_flock/$program"
done
cp "$XDG_RUNTIME_DIR/bin/hyprctl" "$no_flock/"
reset
PATH="$no_flock" hook running "$prompt" >"$GATE/output" 2>&1
check "flock missing" "0  running unseen=false bg=false working=false" "$? $(<"$GATE/output") $(fields_or_none)"

mv "$status_dir" "$status_dir.away"
reset
hook running "$prompt" >"$GATE/output" 2>&1
check "lock directory missing" "0  running unseen=false bg=false working=false free" "$? $(<"$GATE/output") $(fields_or_none) $(lock_state)"
chmod 500 "$status_dir"
hook running '{"session_id":"s2","hook_event_name":"UserPromptSubmit"}' >"$GATE/output" 2>&1
check "lock directory not writable" "0  running" "$? $(<"$GATE/output") $(jq -r .state "$XDG_RUNTIME_DIR/keeptabs/s2.json")"
rm -f "${XDG_RUNTIME_DIR:?}/keeptabs/s2.json"
chmod 700 "$status_dir"
mv "$status_dir" "$status_dir.old"
: >"$status_dir"
reset
hook running "$prompt" >"$GATE/output" 2>&1
check "a file in place of the lock directory" "0  running unseen=false bg=false working=false" "$? $(<"$GATE/output") $(fields_or_none)"
mv "$status_dir" "$status_dir.file"
mv "$status_dir.away" "$status_dir"

# Failed writes keep the old record and leave no temp file.
for failure in failing_rename failing_writer; do
  set_up_report
  shim_hook "$failure" running "$prompt"
  check "$failure" "0  done unseen=true bg=false working=false none" "$? $(<"$GATE/output") $(fields_or_none) $(temp_files)"
done
chmod 500 "$XDG_RUNTIME_DIR/keeptabs"
hook running "$prompt" >"$GATE/output" 2>&1
check "state directory not writable" "0  done unseen=true bg=false working=false none" "$? $(<"$GATE/output") $(fields_or_none) $(temp_files)"
chmod 700 "$XDG_RUNTIME_DIR/keeptabs"

# A holder that dies frees the lock at once, while its jq still runs.
set_up_report
start_hook paused_writer running "$prompt" &
holder=$!
await reached
check "a paused writer holds the lock" held "$(lock_state)"
kill -KILL "$holder"
wait "$holder" 2>/dev/null
check "a killed writer frees the lock" free "$(lock_state)"
release
check "a killed writer leaves the old record" "done unseen=true bg=false working=false" "$(fields_or_none)"

set_up_report
start_hook paused_rename running "$prompt" &
holder=$!
await reached
check "a paused rename has its own temp file" "$state_file.tmp.$holder" "$(temp_files)"
kill -TERM "$holder"
wait "$holder" 2>/dev/null
check "a terminated writer removes its temp file" none "$(temp_files)"
check "a rename that outlives its hook holds the lock" held "$(lock_state)"
release
"$real_flock" -w 10 "$lock_file" true
check "a terminated writer leaves the old record" "done unseen=true bg=false working=false" "$(fields_or_none)"

# A temp file left by a killed hook: a reused pid overwrites it, SessionEnd removes it.
reset
printf 'left over' >"$state_file.tmp.1"
printf '{}' >"$state_file.tmp.x.json"
hook running "$prompt"
hook end "$end"
check "SessionEnd removes leftover temp files and nothing else" "$state_file.tmp.x.json" "$(temp_files)"
reset
(
  printf '%1000s' x >"$state_file.tmp.$BASHPID"
  start_hook none running "$prompt"
)
check "a reused pid overwrites the leftover temp file" "running unseen=false bg=false working=false none" "$(fields_or_none) $(temp_files)"

# The lock is free while the push to tmux still runs.
reset
socket="$XDG_RUNTIME_DIR/fake-tmux-socket"
python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$socket"
TMUX="$socket,0,0" TMUX_PANE=%1 sleep 600 &
pane_pid=$!
for change in running end; do
  reset_gate
  PATH="$shims/paused_tmux:$PATH" AGENT_PID=$pane_pid "$root/bin/keeptabs-hook" "$change" <<<"$prompt" &
  pusher=$!
  await reached
  check "the lock is free while a $change write pushes to tmux" free "$(lock_state)"
  release
  wait "$pusher"
done
kill "$pane_pid"

reset
start_hook paused_focus_check done "$report" &
looker=$!
await reached
check "the lock is free during the focus check" free "$(lock_state)"
release
wait "$looker"

# A hung focus helper does not delay a Working. Stop.
reset
hook running "$prompt"
{
  shim_hook paused_focus_check done "$working"
  : >"$GATE/finished"
} &
working_stop=$!
await reached finished
check "a Working. Stop is recorded with a hung focus helper" "running unseen=false bg=true working=true" "$(fields_or_none)"
release
wait "$working_stop"

# The watcher's done (no event) applies only to a running record without background. Anything
# newer than its snapshot stays.
guard_case() { # <label> <want> <set up commands run as a function body>
  reset
  hook running "$prompt"
  "$3"
  hook done "$look"
  check "watcher done: $1" "$2" "$(fields_or_none)"
}
to_waiting() { hook waiting '{"session_id":"s1","hook_event_name":"Notification"}'; }
to_working_stop() { hook done "$working"; }
to_idle_stop() { hook done "{$stop,\"last_assistant_message\":\"Idle.\",\"background_tasks\":[]}"; }
to_report() { hook done "$report"; }
to_agent_working() { hook done "$agent_working"; }
to_nothing() { :; }
guard_case "over waiting" "waiting unseen=false bg=false working=false" to_waiting
guard_case "over a Working. Stop with shells" "running unseen=false bg=true working=true" to_working_stop
guard_case "over an Idle. Stop" "idle unseen=false bg=false working=false" to_idle_stop
guard_case "over an unseen report" "done unseen=true bg=false working=false" to_report
guard_case "an interrupted turn still ends done" "done unseen=false bg=false working=false" to_nothing
guard_case "an interrupted agent turn still ends done" "done unseen=false bg=false working=false" to_agent_working

# The record changes after the watcher decided and before it holds the lock.
reset
hook running "$prompt"
start_hook paused_locker done "$look" &
late_watcher=$!
await reached
to_waiting
release
wait "$late_watcher"
check "watcher done decided on running is void once the record is waiting" "waiting unseen=false bg=false working=false" "$(fields_or_none)"

# A refused watcher done does not ask the focus helper.
reset
hook running "$prompt"
to_waiting
shim_hook paused_focus_check done "$look"
check "a refused watcher done skips the focus check" none "$([[ -e "$GATE/reached" ]] && echo reached || echo none)"
check "a refused watcher done leaves the record" "waiting unseen=false bg=false working=false" "$(fields_or_none)"

# drop: keeptabs-pick asks the hook to delete a record it read as dead.
env -u TMUX sleep 600 &
dead_pid=$!
kill "$dead_pid"
wait "$dead_pid" 2>/dev/null
dead_record() { jq -nc --argjson pid "$dead_pid" '{id: "s1", state: "running", pid: $pid, comm: "sleep"}' >"$state_file"; }
live_record() { jq -nc --argjson pid "$agent_pid" '{id: "s1", state: "running", pid: $pid, comm: "sleep"}' >"$state_file"; }
drop_hook() { AGENT_PID=$agent_pid "$root/bin/keeptabs-hook" drop <<<"$look"; }
dropped() { [[ -e "$state_file" ]] && echo kept || echo gone; }

reset
dead_record
drop_hook
check "drop deletes a dead session" gone "$(dropped)"
# The record names a real socket, so a push or a wake left in drop would call tmux and write
# the wake fifo.
reset
: >"$XDG_RUNTIME_DIR/tmux_calls"
drop_socket="$XDG_RUNTIME_DIR/drop-tmux-socket"
python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$drop_socket"
mkfifo "$status_dir/wake-drop"
exec 7<>"$status_dir/wake-drop"
jq -nc --argjson pid "$dead_pid" --arg socket "$drop_socket" '{id: "s1", state: "running", pid: $pid, comm: "sleep", tmux_socket: $socket, tmux_pane: "%1"}' >"$state_file"
: >"$state_file.tmp.123"
drop_hook
woken=none
read -r -t 0.2 -u 7 && woken=woken
exec 7>&-
rm -f "$status_dir/wake-drop"
check "drop removes the state file only, calls no tmux, wakes no bar and keeps another writer's temp file" "gone 0 none $state_file.tmp.123" "$(dropped) $(wc -l <"$XDG_RUNTIME_DIR/tmux_calls") $woken $(temp_files)"
reset
live_record
drop_hook
check "drop keeps a live session" kept "$(dropped)"
reset
jq -nc --argjson pid "$agent_pid" '{id: "s1", state: "running", pid: $pid, comm: "claude"}' >"$state_file"
drop_hook
check "drop deletes a record whose pid now has another comm" gone "$(dropped)"
reset
jq -nc --argjson pid "$agent_pid" '{id: "s1", state: "running", pid: $pid}' >"$state_file"
drop_hook
check "drop uses claude when the record has no comm, as the picker does" gone "$(dropped)"
reset
printf '{"id":"s1","sta' >"$state_file"
drop_hook
check "drop keeps a record it cannot read, as the picker does" kept "$(dropped)"
reset
drop_hook
check "drop with no record writes nothing" none "$(fields_or_none)"
reset
dead_record
exec 8<>"$lock_file"
"$real_flock" -w 1 8
drop_hook
exec 8>&-
check "drop does nothing when the lock was not acquired" kept "$(dropped)"
reset
dead_record
drop_hook
hook running "$prompt"
check "a session id still works after a drop" "running unseen=false bg=false working=false" "$(fields_or_none)"

# The picker: a record read as dead and resumed before the hook locks survives.
make_shim paused_picker_read jq <<<"if [ \"\$1\" = -r ] && mkdir \"\$GATE/once\" 2>/dev/null; then out=\$($real_jq \"\$@\"); pause; printf '%s\n' \"\$out\"; exit; fi; exec $real_jq \"\$@\""
reset
rmdir "$GATE/once" 2>/dev/null
dead_record
PATH="$shims/paused_picker_read:$PATH" "$root/bin/keeptabs-pick" --json >"$GATE/picked" 2>&1 &
picker=$!
await reached
live_record
release
wait "$picker"
rmdir "$GATE/once" 2>/dev/null
check "the picker keeps a record that came back to life after its read" kept "$(dropped)"
check "the picker skips it in this run, as before" 0 "$(jq length "$GATE/picked")"
reset
dead_record
"$root/bin/keeptabs-pick" --json >"$GATE/picked" 2>&1
check "the picker drops a dead session and lists none" "gone []" "$(dropped) $(jq -c . "$GATE/picked")"

# A session id reaches no file outside the two directories and truncates nothing.
reset
printf 'keep' >"$lock_file"
hook running "$prompt"
check "locking does not truncate" keep "$(<"$lock_file")"
hook running '{"session_id":"a/b","hook_event_name":"UserPromptSubmit"}' >"$GATE/output" 2>&1
check "a session id with a slash" "0 " "$? $(<"$GATE/output")"
check "the state directory holds only the state file" "s1.json" "$(ls -A "$XDG_RUNTIME_DIR/keeptabs")"

exit $((fails > 0))
