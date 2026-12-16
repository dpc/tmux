#!/bin/sh

set -eu
TERM=screen
LC_ALL=C.UTF-8
export TERM LC_ALL

[ -n "${TEST_TMUX:-}" ] || TEST_TMUX=$(readlink -f ../tmux)
inner_socket=test-agent-$$
outer_socket=test-agent-outer-$$

tmux_test()
{
	"$TEST_TMUX" -L "$inner_socket" -f /dev/null "$@"
}

tmux_outer()
{
	"$TEST_TMUX" -L "$outer_socket" -f /dev/null "$@"
}

trap 'tmux_outer kill-server 2>/dev/null || :; tmux_test kill-server 2>/dev/null || :' EXIT
trap 'exit 1' HUP INT TERM

fail()
{
	echo "$*" >&2
	exit 1
}

emit()
{
	printf '%b' "$2" | tmux_test display-message -I -t "$1"
}

check()
{
	actual=$(tmux_test display-message -pt "$1" '#{pane_agent_state}|#{pane_agent_icon}')
	[ "$actual" = "$2" ] || fail "Pane $1: expected '$2', got '$actual'"
}

wait_status()
{
	i=0
	while [ "$i" -lt 50 ]; do
		line=$(tmux_outer capture-pane -p | grep -F '[front' || :)
		case "$line" in
		*"$1"*) return 0 ;;
		esac
		i=$((i + 1))
		sleep 0.1
	done
	fail "Status line: expected '$1', got '$line'"
}

tmux_test new-session -d -x 80 -y 12 -s test -n front sleep 60
front=$(tmux_test new-window -PE -F '#{pane_id}' -t test:1 -n front)
a=$(tmux_test new-window -dPE -F '#{pane_id}' -t test:2 -n agents)
b=$(tmux_test split-window -dPE -F '#{pane_id}' -t "$a" '')
tmux_test kill-window -t test:0
tmux_test set-option -g status-interval 0
tmux_test set-option -g status-left ''
tmux_test set-option -g status-right ''
fmt='[#W#{P:#{?pane_agent_icon, #{?#{!=:#{window_panes},1},#P,}#{pane_agent_icon},}}]'
tmux_test set-option -g window-status-format "$fmt"
tmux_test set-option -g window-status-current-format "$fmt"
tmux_outer new-session -d -x 80 -y 12 \
    "$TEST_TMUX" -L "$inner_socket" attach-session -t test

wait_status '[agents]'
check "$a" '|'
check "$b" '|'

# A single pane shows an icon with no pane index.
emit "$front" '\033]7501;state=done:app=tau\007'
wait_status '[front ✅]'
emit "$front" '\033]7501;state=idle:app=tau\007'
wait_status '[front]'

# Split ST across separate deliveries; the ESC alone must not update state.
emit "$a" '\033]7501;state=working:app=tau\033'
check "$a" '|'
emit "$a" '\0134'
check "$a" 'working|🚀'
check "$b" '|'
wait_status '[agents 0🚀]'

# A report written on the alternate screen persists when leaving it.
emit "$b" '\033[?1049h\033]7501;state=blocked:app=tau\007\033[?1049l'
check "$b" 'blocked|⛔️'
wait_status '[agents 0🚀 1⛔️]'

# Ignore unknown states, unsupported records, and invalid OSC framing.
emit "$a" '\033]7501;state=busy:app=tau\007'
emit "$a" '\033]7501;state=done:app=tau:id=child\007'
emit "$a" '\033]7501;state=do\000ne:app=tau\007'
emit "$a" '\033]7501;state=done:app=tau\030'
emit "$a" '\033]7501;state=done:app=tau\033[0m'
check "$a" 'working|🚀'

emit "$a" '\033]7501;state=done:app=tau\033\0134'
emit "$b" '\033]7501;state=error:app=tau\033\0134'
check "$a" 'done|✅'
check "$b" 'error|❌'
wait_status '[agents 0✅ 1❌]'

emit "$a" '\033]7501;state=idle:app=tau\033\0134'
check "$a" 'idle|'
wait_status '[agents 1❌]'

emit "$b" '\033c'
check "$b" '|'
wait_status '[agents]'

# Respawn must forget the state even though it preserves the pane ID.
emit "$a" '\033]7501;state=working:app=tau\033\0134'
wait_status '[agents 0🚀]'
tmux_test respawn-pane -kE -t "$a" ''
check "$a" '|'
wait_status '[agents]'
