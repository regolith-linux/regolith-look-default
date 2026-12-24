#!/bin/bash
# Run load_accent_color() from default_loader.sh against stand-ins for xrescat,
# gsettings and the user-value lookup, and check how it sets
# org.gnome.desktop.interface accent-color.
# Run from the top of the source tree (debian/rules runs it at build time).
set -eu

LOADER=$PWD/usr/share/regolith-look/default_loader.sh
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
status=0

mkdir -p "$WORK/bin"

# xrescat <key> [default]: print the value from $STUB_RESOURCES
cat > "$WORK/bin/xrescat" <<'EOF'
#!/bin/sh
value=$(sed -n "s/^$1:[[:space:]]*//p" "$STUB_RESOURCES" | tail -n 1)
if [ -n "$value" ]; then printf '%s\n' "$value"; elif [ -n "${2-}" ]; then printf '%s\n' "$2"; fi
EOF

# gsettings list-keys <schema> | range <schema> <key> | set <schema> <key> <value>
#           | reset <schema> <key>
cat > "$WORK/bin/gsettings" <<'EOF'
#!/bin/sh
case "$1" in
    list-keys) printf '%s\n' color-scheme gtk-theme ${STUB_ACCENTS:+accent-color} ;;
    range) echo enum; for a in $STUB_ACCENTS; do echo "'$a'"; done ;;
    set) printf '%s %s %s\n' "$2" "$3" "$4" >> "$STUB_LOG" ;;
    reset) printf '%s %s (reset)\n' "$2" "$3" >> "$STUB_LOG" ;;
    *) exit 1 ;;
esac
EOF

# python3: stands in for the GSettings user-value lookup. Prints the accent
# the user set ($STUB_USER_ACCENT), nothing if unset, fails for "fail".
cat > "$WORK/bin/python3" <<'EOF'
#!/bin/sh
[ "${STUB_USER_ACCENT-}" != fail ] || exit 1
[ -z "${STUB_USER_ACCENT-}" ] || printf '%s\n' "$STUB_USER_ACCENT"
EOF
chmod +x "$WORK/bin/xrescat" "$WORK/bin/gsettings" "$WORK/bin/python3"

ALL_ACCENTS="blue teal green yellow orange red pink purple slate brown"
UPSTREAM_ACCENTS="blue teal green yellow orange red pink purple slate"
export STUB_RESOURCES=$WORK/resources STUB_LOG=$WORK/log XDG_STATE_HOME=$WORK/state
STATE_FILE=$XDG_STATE_HOME/regolith/accent-color

# run_loader <accents the schema accepts> <resources...>: run load_accent_color
# in a fresh shell, with $STUB_USER_ACCENT as the user's own value
run_loader() {
    accents=$1; shift
    printf '%s\n' "$@" > "$STUB_RESOURCES"
    : > "$STUB_LOG"
    STUB_ACCENTS=$accents XDG_SESSION_TYPE=x11 PATH="$WORK/bin:$PATH" \
        bash -c 'source "$1"; load_accent_color' loader "$LOADER"
}

# expect <description> <line>: the log is exactly this line ("" for nothing)
expect() {
    if [ "$(cat "$STUB_LOG")" = "$2" ]; then
        echo "ok   $1"
    else
        echo "FAIL $1: expected '$2', got:" >&2
        sed 's/^/       /' "$STUB_LOG" >&2
        status=1
    fi
}

# expect_stderr <description> <line>: the loader's stderr is exactly this line
expect_stderr() {
    if [ "$(cat "$WORK/stderr")" = "$2" ]; then
        echo "ok   $1"
    else
        echo "FAIL $1: expected '$2' on stderr, got:" >&2
        sed 's/^/       /' "$WORK/stderr" >&2
        status=1
    fi
}

set_accent() { printf 'org.gnome.desktop.interface accent-color %s' "$1"; }
RESET='org.gnome.desktop.interface accent-color (reset)'

unset STUB_USER_ACCENT

# expect_state <description> <value>: the state file holds exactly this value
expect_state() {
    if [ -f "$STATE_FILE" ] && [ "$(cat "$STATE_FILE")" = "$2" ]; then
        echo "ok   $1"
    else
        echo "FAIL $1: state file '$(cat "$STATE_FILE" 2>/dev/null)', expected '$2'" >&2
        status=1
    fi
}

# Every accent name the schema lists is written as is
for accent in $ALL_ACCENTS; do
    run_loader "$ALL_ACCENTS" "gtk.accent_color: $accent"
    expect "accent $accent" "$(set_accent "$accent")"
done
expect_state 'accent remembered' brown

run_loader "$ALL_ACCENTS" 'gtk.accent_color:   Purple  '
expect 'name, any case and blanks' "$(set_accent purple)"

# A look without gtk.accent_color resets the key, whatever its other colours,
# and the reset is remembered
run_loader "$ALL_ACCENTS" 'wm.client.focused.color.border: #ff79c6' \
    'wm.bar.separator.color: #2190A4' 2> "$WORK/stderr"
expect 'no accent in the look: reset' "$RESET"
expect_stderr 'no accent in the look: no warning' ''
expect_state 'reset remembered' ''

run_loader "$ALL_ACCENTS" 'gtk.accent_color:' 2> "$WORK/stderr"
expect 'empty accent: reset' "$RESET"
expect_stderr 'empty accent: no warning' ''

# Switching from a look with an accent to one without: the accent written for
# the first look is not left behind
run_loader "$ALL_ACCENTS" 'gtk.accent_color: green'
STUB_USER_ACCENT=green run_loader "$ALL_ACCENTS" 'wm.client.focused.color.border: #E62D42'
expect 'look without accent after one with: reset' "$RESET"

# Anything but an accent name the schema lists is reported and resets the key:
# colours are not mapped to an accent
run_loader "$ALL_ACCENTS" 'gtk.accent_color: #3584E4' 2> "$WORK/stderr"
expect 'colour instead of a name: reset' "$RESET"
expect_stderr 'colour instead of a name: warning' \
    "Accent colour '#3584E4' (gtk.accent_color) is not an accent this GNOME offers, using its default accent"
run_loader "$ALL_ACCENTS" 'gtk.accent_color: magenta' 2> "$WORK/stderr"
expect 'unknown name: reset' "$RESET"
expect_stderr 'unknown name: warning' \
    "Accent colour 'magenta' (gtk.accent_color) is not an accent this GNOME offers, using its default accent"

# brown is an Ubuntu addition: without it in the schema it is not written
run_loader "$UPSTREAM_ACCENTS" 'gtk.accent_color: brown' 2> "$WORK/stderr"
expect 'brown, schema without brown: reset' "$RESET"
expect_stderr 'brown, schema without brown: warning' \
    "Accent colour 'brown' (gtk.accent_color) is not an accent this GNOME offers, using its default accent"

run_loader '' 'gtk.accent_color: red'
expect 'schema without accent-color: nothing written' ''

# The user's own accent is kept, unless it is the one written last
rm -f "$STATE_FILE"
STUB_USER_ACCENT=orange run_loader "$ALL_ACCENTS" 'gtk.accent_color: blue'
expect 'user accent, nothing written before: kept' ''
run_loader "$ALL_ACCENTS" 'gtk.accent_color: green'
expect 'no user accent: applied' "$(set_accent green)"
STUB_USER_ACCENT=green run_loader "$ALL_ACCENTS" 'gtk.accent_color: red'
expect 'user value is the accent written last: applied' "$(set_accent red)"
STUB_USER_ACCENT=green run_loader "$ALL_ACCENTS" 'gtk.accent_color: blue'
expect 'user accent other than the one written last: kept' ''
STUB_USER_ACCENT=fail run_loader "$ALL_ACCENTS" 'gtk.accent_color: blue'
expect 'user accent cannot be told: nothing written' ''

exit "$status"
