#!/usr/bin/env bash
# Run keeptabs-pick --focus against stubbed tmux, hyprctl, kitten and kitty, and check which client
# it switches and which window it focuses. Terminals and clients are real process trees, since the
# picker finds a client's window through /proc.
# shellcheck disable=SC2016 # tmux session ids such as $1 are meant literally
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export XDG_RUNTIME_DIR HOME STUB
XDG_RUNTIME_DIR="$(mktemp -d)"
HOME="$XDG_RUNTIME_DIR/home"
STUB="$XDG_RUNTIME_DIR/stub"
mkdir -p "$HOME" "$STUB" "$XDG_RUNTIME_DIR/keeptabs" "$XDG_RUNTIME_DIR/bin"
pids=()
trap 'kill "${pids[@]}" 2>/dev/null; rm -rf "$XDG_RUNTIME_DIR"' EXIT
fails=0

cat >"$XDG_RUNTIME_DIR/bin/tmux" <<'STUBEOF'
#!/usr/bin/env bash
[[ "$1 $2" == "-S /stub/tmux.sock" ]] || { echo "wrong socket: $*" >>"$STUB/log"; exit 1; }
shift 2
case "$1" in
display) echo '$1 ana' ;;
list-clients) cat "$STUB/clients" ;;
switch-client)
  grep -qxF "$3" "$STUB/detached" 2>/dev/null && exit 1
  echo "switch $3 $5" >>"$STUB/log"
  ;;
esac
STUBEOF
cat >"$XDG_RUNTIME_DIR/bin/hyprctl" <<'STUBEOF'
#!/usr/bin/env bash
[[ ! -f "$STUB/no_hyprland" ]] || exit 1
case "$1" in
clients)
  if [[ -f "$STUB/retitled" ]] && grep -q '^switch ' "$STUB/log"; then
    echo >>"$STUB/reads"
    (($(wc -l <"$STUB/reads") < 3)) || mv "$STUB/retitled" "$STUB/windows"
  fi
  cat "$STUB/windows"
  ;;
activeworkspace) echo '{"id":1}' ;;
dispatch)
  address="$*"
  address="${address##*address:}"
  address="${address%%\'*}"
  if grep -qxF "$address" "$STUB/closed" 2>/dev/null; then echo "warning: window not found"; else
    echo "focus $address" >>"$STUB/log"
    echo ok
  fi
  ;;
esac
STUBEOF
cat >"$XDG_RUNTIME_DIR/bin/kitten" <<'STUBEOF'
#!/usr/bin/env bash
case "$4" in
ls) if [[ -f "$STUB/kitty_after" && ! -f "$STUB/retitled" ]]; then cat "$STUB/kitty_after"; else cat "$STUB/kitty"; fi ;;
focus-window) echo "kitten $6" >>"$STUB/log" ;;
esac
STUBEOF
cat >"$XDG_RUNTIME_DIR/bin/kitty" <<'STUBEOF'
#!/usr/bin/env bash
echo "kitty $*" >>"$STUB/log"
STUBEOF
chmod +x "$XDG_RUNTIME_DIR"/bin/*

# spawn <name> <count>: a process standing for a terminal, with <count> children standing for
# what runs in it. Sets term[name] and child[name<i>].
declare -A term child
spawn() {
  local i kids
  bash -c 'for ((i = 0; i < $1; i++)); do sleep 600 & done; wait' _ "$2" &
  term[$1]=$!
  pids+=($!)
  for _ in {1..100}; do
    read -ra kids < <(pgrep -P "${term[$1]}" -x sleep | paste -sd' ')
    ((${#kids[@]} == $2)) && break
    sleep 0.02
  done
  for ((i = 0; i < $2; i++)); do child[$1$i]="${kids[i]}"; done
  pids+=("${kids[@]}")
}
spawn a 1
spawn b 1
spawn c 1
spawn multi 2
sleep 600 &
agent=$!
pids+=("$agent")
printf '{"id":"x","state":"waiting","since":1,"pid":%s,"comm":"sleep","tmux_socket":"/stub/tmux.sock","tmux_pane":"%%1"}\n' \
  "$agent" >"$XDG_RUNTIME_DIR/keeptabs/x.json"

reset() {
  rm -f "${STUB:?}"/*
  : >"$STUB/log"
  : >"$STUB/clients"
  echo '[]' >"$STUB/windows"
}
# client <activity> <pid> <session id> <tty> [control mode]
client() { echo "$1 $2 ${5:-0} $3 $4" >>"$STUB/clients"; }
# window <pid> <address> [workspace id] [workspace name] [title]
window() {
  jq -c --argjson pid "$1" --arg address "$2" --argjson id "${3:-2}" --arg name "${4:-${3:-2}}" --arg title "${5:-t}" \
    '. + [{pid: $pid, address: $address, title: $title, workspace: {id: $id, name: $name}}]' \
    "$STUB/windows" >"$STUB/windows.new"
  mv "$STUB/windows.new" "$STUB/windows"
}
run() { PATH="$XDG_RUNTIME_DIR/bin:$PATH" "$root/bin/keeptabs-pick" --focus "${1:-x}"; }
# The log once the backgrounded kitty stub has had time to write.
log() {
  local _
  for _ in {1..50}; do
    grep -qE '^(focus|kitty) ' "$STUB/log" && break
    sleep 0.02
  done
  paste -sd';' "$STUB/log"
}

# check <label> <want> <got>
check() {
  if [[ "$3" == "$2" ]]; then echo "ok   $1"; else
    echo "FAIL $1: want '$2', got '$3'"
    fails=$((fails + 1))
  fi
}
launched='kitty -e tmux -S /stub/tmux.sock attach -t $1'

reset
window "${term[a]}" 0xa 2
window "${term[b]}" 0xb 1
client 10 "${child[a0]}" '$1' /dev/a
client 99 "${child[b0]}" '$2' /dev/b
run
check "a terminal already on the session wins" 'switch /dev/a $1;focus 0xa' "$(log)"

reset
window "${term[a]}" 0xa 1
window "${term[b]}" 0xb 2
client 10 "${child[a0]}" '$2' /dev/a
client 99 "${child[b0]}" '$12' /dev/b
run
check "a terminal on the current workspace beats the last used" 'switch /dev/a $1;focus 0xa' "$(log)"

reset
window "${term[a]}" 0xa 2
window "${term[b]}" 0xb 3
window "${term[c]}" 0xc -98 special:magic
client 10 "${child[a0]}" '$2' /dev/a
client 20 "${child[b0]}" '$3' /dev/b
client 99 "${child[c0]}" '$4' /dev/c
run
check "otherwise the last used, passing over a special workspace" 'switch /dev/b $1;focus 0xb' "$(log)"

reset
window "${term[c]}" 0xc -98 special:magic
client 99 "${child[c0]}" '$4' /dev/c
run
check "a special workspace terminal is used when it is the only one" 'switch /dev/c $1;focus 0xc' "$(log)"

reset
run
check "no client opens a terminal on the session" "$launched" "$(log)"

reset
window "${term[a]}" 0xa 1
client 99 "$agent" '$1' /dev/ssh
client 98 "${child[a0]}" '$2' /dev/control 1
run
check "a client with no window or in control mode is left alone" "$launched" "$(log)"

reset
window "${term[a]}" 0xa 1
window "${term[b]}" 0xb 2
client 10 "${child[a0]}" '$2' /dev/a
client 99 "${child[b0]}" '$2' /dev/b
echo /dev/a >"$STUB/detached"
run
check "a detached client falls through to the next" 'switch /dev/b $1;focus 0xb' "$(log)"

echo /dev/b >>"$STUB/detached"
: >"$STUB/log"
run
check "every client detached opens a terminal" "$launched" "$(log)"

reset
window "${term[a]}" 0xa 2
window "${term[b]}" 0xb 2
client 10 "${child[a0]}" '$2' /dev/a
client 99 "${child[b0]}" '$2' /dev/b
echo 0xb >"$STUB/closed"
run
check "a closed window opens a terminal instead of moving a second client" \
  'switch /dev/b $1;'"$launched" "$(log)"

reset
printf '{"id":"y","state":"waiting","since":1,"pid":%s,"comm":"sleep"}\n' "${child[b0]}" \
  >"$XDG_RUNTIME_DIR/keeptabs/y.json"
window "${term[a]}" 0xa
window "${term[b]}" 0xb
run y
check "an agent outside tmux has its terminal focused" 'focus 0xb' "$(log)"
rm "$XDG_RUNTIME_DIR/keeptabs/y.json"

reset
touch "$STUB/no_hyprland"
client 10 "$agent" '$1' /dev/a
client 99 "${child[b0]}" '$2' /dev/b
run
check "without Hyprland only a client on the session is switched" 'switch /dev/a $1' "$(log)"

reset
touch "$STUB/no_hyprland"
client 99 "${child[b0]}" '$2' /dev/b
run
check "without Hyprland and no client on the session opens a terminal" "$launched" "$(log)"

# One kitty process with two OS windows.
if command -v python3 >/dev/null; then
  kitty_sock="$XDG_RUNTIME_DIR/kitty-${term[multi]}"
  python3 -I -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$kitty_sock"
  # os_windows <title of window 1> <title of window 2>
  os_windows() {
    jq -nc --argjson a "${child[multi0]}" --argjson b "${child[multi1]}" --arg ta "$1" --arg tb "$2" '
      [[1, $a, $ta], [2, $b, $tb]] | map({tabs: [{is_active: true, windows:
        [{id: .[0], pid: .[1], title: .[2], is_active: true, foreground_processes: []}]}]})'
  }

  reset
  os_windows one two >"$STUB/kitty"
  window "${term[multi]}" 0x1 2 2 one
  window "${term[multi]}" 0x2 1 1 two
  client 99 "${child[multi0]}" '$2' /dev/one
  client 10 "${child[multi1]}" '$3' /dev/two
  run
  check "the OS window on the current workspace is told apart by title" \
    'switch /dev/two $1;kitten id:2;focus 0x2' "$(log)"

  reset
  os_windows same same >"$STUB/kitty"
  os_windows same new >"$STUB/kitty_after"
  window "${term[multi]}" 0x1 2 2 same
  window "${term[multi]}" 0x2 2 2 same
  jq -c '.[1].title = "new"' "$STUB/windows" >"$STUB/retitled"
  client 10 "${child[multi0]}" '$2' /dev/one
  client 99 "${child[multi1]}" '$2' /dev/two
  run
  check "twin titles are told apart once the switch retitles one" \
    'switch /dev/two $1;kitten id:2;focus 0x2' "$(log)"

  reset
  os_windows same same >"$STUB/kitty"
  os_windows same new >"$STUB/kitty_after"
  window "${term[multi]}" 0x1 2 2 same
  window "${term[multi]}" 0x2 2 2 same
  jq -c '.[1].title = "new"' "$STUB/windows" >"$STUB/retitled"
  client 10 "${child[multi0]}" '$1' /dev/one
  client 99 "${child[multi1]}" '$1' /dev/two
  run
  check "a twin already on the session is waited for too" \
    'switch /dev/two $1;kitten id:2;focus 0x2' "$(log)"

  reset
  os_windows mine other | jq -c --argjson pid "$agent" '.[0].tabs |= [
    (.[0] | .is_active = false),
    {is_active: true, windows: [{id: 3, pid: $pid, title: "front", is_active: true, foreground_processes: []}]}]' \
    >"$STUB/kitty"
  window "${term[multi]}" 0x1 2 2 other
  window "${term[multi]}" 0x2 2 2 front
  client 99 "${child[multi0]}" '$2' /dev/one
  run
  check "a client behind another tab is found by the OS window's title" \
    'switch /dev/one $1;kitten id:1;focus 0x2' "$(log)"
else
  echo "skip two OS window tests: python3 not installed"
fi

exit $((fails > 0))
