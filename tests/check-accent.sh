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

run_loader "$ALL_ACCENTS" 'gtk.accent_color:   Purple  '
expect 'name, any case and blanks' "$(set_accent purple)"

# Each accent's own colour maps back to it
for entry in blue:3584E4 teal:2190A4 green:3A944A yellow:C88800 orange:ED5B00 \
             red:E62D42 pink:D56199 purple:9141AC slate:6F8396 brown:B39169; do
    run_loader "$ALL_ACCENTS" "gtk.accent_color: #${entry#*:}"
    expect "colour #${entry#*:}" "$(set_accent "${entry%%:*}")"
done
run_loader "$ALL_ACCENTS" 'gtk.accent_color: #bd93f9'
expect 'colour #bd93f9 (lowercase)' "$(set_accent purple)"

# Without brown in the schema, brown is invalid and its colour maps elsewhere
run_loader "$UPSTREAM_ACCENTS" 'gtk.accent_color: #B39169'
expect 'colour #B39169, schema without brown' "$(set_accent slate)"
run_loader "$UPSTREAM_ACCENTS" 'gtk.accent_color: brown' \
    'wm.client.focused.color.border: #3A944A' 2> "$WORK/stderr"
expect 'brown, schema without brown: look colours' "$(set_accent green)"
expect_stderr 'brown, schema without brown: warning' \
    "Accent colour 'brown' (gtk.accent_color) is invalid, using the look's colours instead"

run_loader "$ALL_ACCENTS" 'gtk.accent_color: #12345' \
    'wm.client.focused.color.border: #E62D42' 2> "$WORK/stderr"
expect 'malformed colour: look colours' "$(set_accent red)"
expect_stderr 'malformed colour: warning' \
    "Accent colour '#12345' (gtk.accent_color) is invalid, using the look's colours instead"

# Without gtk.accent_color: the first colour that is not grey
run_loader "$ALL_ACCENTS" 'wm.client.focused.color.border: #ff79c6'
expect 'focused border colour' "$(set_accent pink)"
run_loader "$ALL_ACCENTS" 'wm.client.focused.color.border: #808080' \
    'wm.client.focused.color.indicator: #1a1a2e' 'wm.bar.separator.color: #2190A4'
expect 'grey and dark colours skipped' "$(set_accent teal)"
run_loader "$ALL_ACCENTS" 'wm.client.focused.color.border: #404040'
expect 'no accent in the look: reset' "$RESET"
if [ -f "$STATE_FILE" ] && [ -z "$(cat "$STATE_FILE")" ]; then
    echo "ok   reset remembered"
else
    echo "FAIL reset remembered: state file '$(cat "$STATE_FILE" 2>/dev/null)'" >&2
    status=1
fi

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
