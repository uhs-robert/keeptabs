#!/usr/bin/env bash
# Feed sample hook payloads to keeptabs-hook against a temp state dir.
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export XDG_RUNTIME_DIR
XDG_RUNTIME_DIR="$(mktemp -d)"
trap 'rm -rf "$XDG_RUNTIME_DIR"' EXIT
state_file="$XDG_RUNTIME_DIR/keeptabs/s1.json"
fails=0

# expect <label> <expected state or "none"> <hook arg> <payload>
expect() {
  rm -f "$state_file"
  "$root/bin/keeptabs-hook" "$3" <<<"$4"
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

# A later Stop with a real report moves running to done, and Working. leaves the clock alone.
# The final state may be idle when the test shell is the focused window.
rm -f "$state_file"
"$root/bin/keeptabs-hook" running <<<'{"session_id":"s1","hook_event_name":"UserPromptSubmit"}'
jq '.since = 1000' "$state_file" >"$state_file.t" && mv "$state_file.t" "$state_file"
"$root/bin/keeptabs-hook" done <<<"{$stop,\"last_assistant_message\":\"Working.\",\"background_tasks\":[$task]}"
if [[ "$(jq -r '"\(.state) \(.since)"' "$state_file")" == "running 1000" ]]; then echo "ok   Working. Stop keeps the since clock"; else
  echo "FAIL Working. Stop keeps the since clock: $(jq -c . "$state_file")"
  fails=$((fails + 1))
fi
"$root/bin/keeptabs-hook" done <<<"{$stop,\"last_assistant_message\":\"Report.\",\"background_tasks\":[]}"
got="$(jq -r .state "$state_file")"
if [[ "$got" == done || "$got" == idle ]]; then echo "ok   later Stop with a report leaves running"; else
  echo "FAIL later Stop with a report leaves running: got $got"
  fails=$((fails + 1))
fi

exit $((fails > 0))
