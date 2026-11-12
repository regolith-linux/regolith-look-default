#!/bin/bash
# Run load_look() from default_loader.sh against stand-ins for xrescat,
# trawlcat and gsettings, and check the org.gnome.desktop.background keys it
# writes.
# Run from the top of the source tree (debian/rules runs it at build time).
set -eu

LOADER=$PWD/usr/share/regolith-look/default_loader.sh
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
status=0

mkdir -p "$WORK/bin"
touch "$WORK/wall.png"
# Names that are not valid in a URI as they stand
touch "$WORK/wall%20paper.png" "$WORK/wall#paper.png" "$WORK/wall?paper.png" \
      "$WORK/wall paper.png" "$WORK/wallé.png"

# xrescat <key> [default]: print the value from $WORK/resources
cat > "$WORK/bin/xrescat" <<'EOF'
#!/bin/sh
value=$(sed -n "s/^$1:[[:space:]]*//p" "$STUB_RESOURCES" | tail -n 1)
if [ -n "$value" ]; then printf '%s\n' "$value"; elif [ -n "${2-}" ]; then printf '%s\n' "$2"; fi
EOF

# trawlcat <key> [default]: as xrescat, but like trawlcat an empty or missing
# resource without a default is an error
cat > "$WORK/bin/trawlcat" <<'EOF'
#!/bin/sh
value=$(sed -n "s/^$1:[[:space:]]*//p" "$STUB_RESOURCES" | tail -n 1)
if [ -n "$value" ]; then printf '%s' "$value"
elif [ $# -ge 2 ]; then printf '%s' "$2"
else echo 'Error: No default value provided' >&2; exit 1; fi
EOF

# gsettings list-keys <schema> | set <schema> <key> <value> | get <schema> gtk-theme
# (the current theme is $STUB_GTK_THEME, Adwaita by default)
cat > "$WORK/bin/gsettings" <<'EOF'
#!/bin/sh
case "$1" in
    list-keys)
        if [ "$2" = org.gnome.desktop.background ]; then
            printf '%s\n' $STUB_BACKGROUND_KEYS
        else
            printf '%s\n' color-scheme gtk-theme icon-theme
        fi ;;
    set) printf '%s %s %s\n' "$2" "$3" "$4" >> "$STUB_LOG" ;;
    get)
        if [ "$2 $3" = 'org.gnome.desktop.interface gtk-theme' ]; then
            printf "'%s'\n" "${STUB_GTK_THEME:-Adwaita}"
        else
            exit 1
        fi ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$WORK/bin/xrescat" "$WORK/bin/trawlcat" "$WORK/bin/gsettings"

export STUB_RESOURCES=$WORK/resources STUB_LOG=$WORK/log
ALL_KEYS="picture-uri picture-uri-dark picture-options primary-color secondary-color color-shading-type"

# run_loader <background keys> <resources...>: run load_look in a fresh shell,
# with the terminals left alone
run_loader() {
    keys=$1; shift
    printf '%s\n' "$@" 'gnome.terminal.update: false' 'ptyxis.terminal.update: false' \
        'foot.terminal.update: false' > "$STUB_RESOURCES"
    : > "$STUB_LOG"
    # GTK themes and settings files come from $WORK only
    STUB_BACKGROUND_KEYS=$keys XDG_SESSION_TYPE=${SESSION_TYPE:-x11} PATH="$WORK/bin:$PATH" \
        HOME="$WORK/home" XDG_CONFIG_HOME="$WORK/config" XDG_DATA_HOME="$WORK/data" \
        XDG_DATA_DIRS="$WORK/share" GTK_DATA_PREFIX="$WORK/prefix" \
        bash -c 'source "$1"; load_look' loader "$LOADER"
}

# expect <description> <line>: the log has this line
expect() {
    if grep -qxF "$2" "$STUB_LOG"; then
        echo "ok   $1"
    else
        echo "FAIL $1: no '$2' in:" >&2
        sed 's/^/       /' "$STUB_LOG" >&2
        status=1
    fi
}

# expect_none <description> <key>: the key is never written
expect_none() {
    if grep -q "^org.gnome.desktop.background $2 " "$STUB_LOG"; then
        echo "FAIL $1: $2 written" >&2
        status=1
    else
        echo "ok   $1"
    fi
}

run_loader "$ALL_KEYS" "regolith.wallpaper.file: $WORK/wall.png" 'regolith.wallpaper.options: zoom'
expect 'wallpaper: picture-uri' "org.gnome.desktop.background picture-uri file://$WORK/wall.png"
expect 'wallpaper: picture-uri-dark (dark style)' "org.gnome.desktop.background picture-uri-dark file://$WORK/wall.png"
expect 'wallpaper: picture-options' 'org.gnome.desktop.background picture-options zoom'

run_loader "${ALL_KEYS/picture-uri-dark /}" "regolith.wallpaper.file: $WORK/wall.png"
expect 'wallpaper, no picture-uri-dark key: picture-uri' "org.gnome.desktop.background picture-uri file://$WORK/wall.png"
expect_none 'wallpaper, no picture-uri-dark key: not written' picture-uri-dark

run_loader "$ALL_KEYS" 'regolith.wallpaper.color.primary: #102030'
expect 'color: picture-uri' 'org.gnome.desktop.background picture-uri none'
expect 'color: picture-options (no picture in either style)' 'org.gnome.desktop.background picture-options none'
expect 'color: primary-color' 'org.gnome.desktop.background primary-color #102030'

run_loader "$ALL_KEYS" 'regolith.wallpaper.file: /nonexistent/wall.png' 2> /dev/null
expect_none 'missing wallpaper file: picture-uri not written' picture-uri
expect_none 'missing wallpaper file: picture-uri-dark not written' picture-uri-dark

# Each invalid path is reported with its own name, one message per line
run_loader "$ALL_KEYS" 'regolith.wallpaper.file: /missing/desktop.png' \
    'regolith.lockscreen.wallpaper.file: /missing/lock.png' 2> "$WORK/stderr"
for line in 'Path to wallpaper file (/missing/desktop.png) is invalid' \
            'Path to lockscreen wallpaper file (/missing/lock.png) is invalid'; do
    if grep -qxF "$line" "$WORK/stderr"; then
        echo "ok   invalid path diagnostic: $line"
    else
        echo "FAIL invalid path diagnostic: no '$line' in:" >&2
        sed 's/^/       /' "$WORK/stderr" >&2
        status=1
    fi
done

# Resources a look leaves empty, as the default look does: in the Wayland
# session (SESSION_TYPE=wayland, trawlcat) the loader prints nothing and
# writes what it writes in the X11 session (xrescat)
empty_look=('regolith.wallpaper.file:' 'regolith.wallpaper.options:'
            'regolith.wallpaper.color.primary: #9A9996'
            'regolith.lockscreen.wallpaper.file:' 'regolith.lockscreen.wallpaper.options:'
            'regolith.lockscreen.wallpaper.color.primary: #323A4C'
            'regolith.lockscreen.wallpaper.color.secondary:'
            'regolith.lockscreen.wallpaper.color.shading.type:')
run_loader "$ALL_KEYS" "${empty_look[@]}"
cp "$STUB_LOG" "$WORK/log-x11"
SESSION_TYPE=wayland run_loader "$ALL_KEYS" "${empty_look[@]}" 2> "$WORK/stderr"
if [ -s "$WORK/stderr" ]; then
    echo "FAIL empty resources, wayland: diagnostics printed:" >&2
    sed 's/^/       /' "$WORK/stderr" >&2
    status=1
else
    echo "ok   empty resources, wayland: no diagnostics"
fi
if cmp -s "$WORK/log-x11" "$STUB_LOG"; then
    echo "ok   empty resources, wayland: same settings as x11"
else
    echo "FAIL empty resources, wayland: settings differ from x11:" >&2
    diff "$WORK/log-x11" "$STUB_LOG" | sed 's/^/       /' >&2
    status=1
fi
expect 'empty resources: lockscreen color-shading-type' 'org.gnome.desktop.screensaver color-shading-type solid'

# A file name must reach GNOME percent-encoded, otherwise the URI names
# another file ('%20' decodes to a space) or is cut at '#' or '?'
for name in 'wall%20paper.png:wall%2520paper.png' 'wall#paper.png:wall%23paper.png' \
            'wall?paper.png:wall%3Fpaper.png' 'wall paper.png:wall%20paper.png' \
            'wallé.png:wall%C3%A9.png'; do
    file=${name%%:*} encoded=${name#*:}
    run_loader "$ALL_KEYS" "regolith.wallpaper.file: $WORK/$file" \
        "regolith.lockscreen.wallpaper.file: $WORK/$file"
    expect "wallpaper '$file': picture-uri" "org.gnome.desktop.background picture-uri file://$WORK/$encoded"
    expect "wallpaper '$file': picture-uri-dark" "org.gnome.desktop.background picture-uri-dark file://$WORK/$encoded"
    expect "lockscreen wallpaper '$file': picture-uri" "org.gnome.desktop.screensaver picture-uri file://$WORK/$encoded"
done

# GTK themes: a theme GTK 3 cannot load is never written to gtk-theme
GTK3=$WORK/config/gtk-3.0/settings.ini
GTK4=$WORK/config/gtk-4.0/settings.ini
mkdir -p "$WORK/data/themes/Installed/gtk-3.0" "$WORK/share/themes/Versioned/gtk-3.20" \
         "$WORK/data/themes/Gtk2Only/gtk-2.0" "$WORK/data/themes/Future/gtk-3.99"
touch "$WORK/data/themes/Installed/gtk-3.0/gtk.css" "$WORK/share/themes/Versioned/gtk-3.20/gtk.css" \
      "$WORK/data/themes/Future/gtk-3.99/gtk.css"

# expect_pref <description> <true|false>: both GTK settings files say so, once
expect_pref() {
    for file in "$GTK3" "$GTK4"; do
        if [ "$(grep -c '^gtk-application-prefer-dark-theme=' "$file" 2>/dev/null)" = 1 ] &&
           grep -qx "gtk-application-prefer-dark-theme=$2" "$file"; then
            echo "ok   $1: ${file#"$WORK"/}"
        else
            echo "FAIL $1: ${file#"$WORK"/} does not record $2 once" >&2
            status=1
        fi
    done
}

# expect_unset <description> <schema> <key>: the key is never written
expect_unset() {
    if grep -q "^$2 $3 " "$STUB_LOG"; then
        echo "FAIL $1: $3 written" >&2
        status=1
    else
        echo "ok   $1"
    fi
}

# expect_diagnostics <description> <count> <name>: $WORK/stderr has <count>
# lines, each naming <name>
expect_diagnostics() {
    if [ "$(grep -c '' "$WORK/stderr")" = "$2" ] && [ "$(grep -cF -- "$3" "$WORK/stderr")" = "$2" ]; then
        echo "ok   $1: $2 diagnostic(s)"
    else
        echo "FAIL $1: expected $2 diagnostic(s) naming $3 in:" >&2
        sed 's/^/       /' "$WORK/stderr" >&2
        status=1
    fi
}

for theme in Installed Versioned Adwaita HighContrast; do
    run_loader "$ALL_KEYS" "gtk.theme_name: $theme" 2> "$WORK/stderr"
    expect "available theme $theme: kept" "org.gnome.desktop.interface gtk-theme $theme"
    if [ -s "$WORK/stderr" ]; then
        echo "FAIL available theme $theme: diagnostic" >&2
        status=1
    fi
    expect_pref "available theme $theme: normal variant" false
done

run_loader "$ALL_KEYS" 'gtk.theme_name: Installed-Dark' 2> "$WORK/stderr"
expect 'missing -dark theme: base theme' 'org.gnome.desktop.interface gtk-theme Installed'
expect 'missing -dark theme: dark colour scheme' 'org.gnome.desktop.interface color-scheme prefer-dark'
expect_pref 'missing -dark theme: dark variant' true
if [ "$(grep -c 'Installed-Dark' "$WORK/stderr")" = 1 ]; then
    echo "ok   missing -dark theme: one diagnostic"
else
    echo "FAIL missing -dark theme: expected one diagnostic naming it" >&2
    status=1
fi

run_loader "$ALL_KEYS" 'gtk.theme_name: Adwaita-dark' 'gtk.color_scheme: default' 2> /dev/null
expect 'missing -dark theme, explicit scheme: base theme' 'org.gnome.desktop.interface gtk-theme Adwaita'
expect 'missing -dark theme, explicit scheme: kept' 'org.gnome.desktop.interface color-scheme default'
expect_pref 'missing -dark theme, explicit scheme: dark variant' true

for theme in Missing Missing-dark Gtk2Only Future; do
    run_loader "$ALL_KEYS" "gtk.theme_name: $theme" 2> /dev/null
    expect "unavailable theme $theme: Adwaita" 'org.gnome.desktop.interface gtk-theme Adwaita'
    expect_pref "unavailable theme $theme: normal variant" false
done

run_loader "$ALL_KEYS" 'gtk.color_scheme: prefer-dark'
expect_pref 'colour scheme only: dark variant' true

# Settings files: only the preference entry changes, nothing on a second load
mkdir -p "${GTK3%/*}" "${GTK4%/*}"
printf '# mine\r\n[Settings]\r\ngtk-font-name=Sans 10\r\ngtk-application-prefer-dark-theme = 0\r\n[Other]\r\nx=1' > "$GTK3"
printf '[Other]\nx=1\n' > "$GTK4"
printf '# mine\r\n[Settings]\r\ngtk-font-name=Sans 10\r\ngtk-application-prefer-dark-theme=true\r\n[Other]\r\nx=1' > "$WORK/gtk3.expected"
printf '[Other]\nx=1\n[Settings]\ngtk-application-prefer-dark-theme=true\n' > "$WORK/gtk4.expected"

# expect_file <description> <file> <expected file>: same bytes
expect_file() {
    if cmp -s "$2" "$3"; then
        echo "ok   settings file: $1"
    else
        echo "FAIL settings file: $1:" >&2
        od -c "$2" | sed 's/^/       /' >&2
        status=1
    fi
}

run_loader "$ALL_KEYS" 'gtk.theme_name: Adwaita' 'gtk.color_scheme: prefer-dark'
expect_file 'gtk-3.0 only the preference changed' "$GTK3" "$WORK/gtk3.expected"
expect_file 'gtk-4.0 settings group added' "$GTK4" "$WORK/gtk4.expected"
run_loader "$ALL_KEYS" 'gtk.theme_name: Adwaita' 'gtk.color_scheme: prefer-dark'
expect_file 'gtk-3.0 second load' "$GTK3" "$WORK/gtk3.expected"
expect_file 'gtk-4.0 second load' "$GTK4" "$WORK/gtk4.expected"

# A look with neither a theme nor a colour scheme leaves the theme, even an
# unavailable one, and the files alone
rm -r "$WORK/config"
STUB_GTK_THEME=Missing run_loader "$ALL_KEYS" 'gtk.font_name: Sans 12' 2> "$WORK/stderr"
expect_unset 'neither theme nor scheme: theme' org.gnome.desktop.interface gtk-theme
expect_diagnostics 'neither theme nor scheme' 0 Missing
if [ -e "$GTK3" ] || [ -e "$GTK4" ]; then
    echo "FAIL neither theme nor scheme: settings files written" >&2
    status=1
else
    echo "ok   neither theme nor scheme: settings files untouched"
fi

# A look with a colour scheme but no theme governs the theme already in
# effect: an unavailable one is replaced as if the look named it
STUB_GTK_THEME=Versioned run_loader "$ALL_KEYS" 'gtk.color_scheme: prefer-dark' 2> "$WORK/stderr"
expect_unset 'scheme only, available current theme: kept' org.gnome.desktop.interface gtk-theme
expect_diagnostics 'scheme only, available current theme' 0 Versioned
expect_pref 'scheme only, available current theme: dark variant' true

STUB_GTK_THEME=Missing run_loader "$ALL_KEYS" 'gtk.color_scheme: prefer-dark' 2> "$WORK/stderr"
expect 'scheme only, unavailable current theme: Adwaita' 'org.gnome.desktop.interface gtk-theme Adwaita'
expect_diagnostics 'scheme only, unavailable current theme' 1 Missing
expect_pref 'scheme only, unavailable current theme: dark variant' true

STUB_GTK_THEME=Missing run_loader "$ALL_KEYS" 'gtk.color_scheme: default' 2> /dev/null
expect 'scheme only, light: Adwaita' 'org.gnome.desktop.interface gtk-theme Adwaita'
expect_pref 'scheme only, light: normal variant' false

STUB_GTK_THEME=Installed-DARK run_loader "$ALL_KEYS" 'gtk.color_scheme: default' 2> "$WORK/stderr"
expect 'scheme only, missing -dark current theme: base theme' 'org.gnome.desktop.interface gtk-theme Installed'
expect 'scheme only, missing -dark current theme: scheme as given' 'org.gnome.desktop.interface color-scheme default'
expect_diagnostics 'scheme only, missing -dark current theme' 1 Installed-DARK
expect_pref 'scheme only, missing -dark current theme: dark variant' true

STUB_GTK_THEME="it's-dark" run_loader "$ALL_KEYS" 'gtk.color_scheme: prefer-light' 2> "$WORK/stderr"
expect "scheme only, quoted current theme: Adwaita" 'org.gnome.desktop.interface gtk-theme Adwaita'
expect_diagnostics 'scheme only, quoted current theme' 1 "it's-dark"

# Icon themes: one GTK cannot find is never written to icon-theme
icon_theme() { # icon_theme <dir> <index.theme contents>
    mkdir -p "$1"
    printf '%b' "$2" > "$1/index.theme"
}
INDEX='# icons\n[Icon Theme]\nName=x\nDirectories=apps/48\n\n[apps/48]\nSize=48\n'
icon_theme "$WORK/data/icons/UserIcons" "$INDEX"
icon_theme "$WORK/home/.icons/DotIcons" "$INDEX"
icon_theme "$WORK/share/pixmaps/PixmapIcons" "$INDEX"
icon_theme "$WORK/share/icons/Shadowed" "$INDEX"
icon_theme "$WORK/data/icons/Shadowed" 'not a key file\n'
icon_theme "$WORK/share/icons/NoDirectories" '[Icon Theme]\nName=x\n'
icon_theme "$WORK/share/icons/Hidden" "$INDEX"
icon_theme "$WORK/data/icons/Hidden" '[Icon Theme]\nName=x\n'
icon_theme "$WORK/prefix/share/icons/PrefixOnly" "$INDEX"
mkdir -p "$WORK/share/icons/NoIndex/apps/48"

for icons in UserIcons DotIcons PixmapIcons Shadowed; do
    run_loader "$ALL_KEYS" "gtk.icon_theme_name: $icons" 2> "$WORK/stderr"
    expect "available icon theme $icons: kept" "org.gnome.desktop.interface icon-theme $icons"
    expect_diagnostics "available icon theme $icons" 0 "$icons"
done

for icons in Missing NoIndex NoDirectories Hidden PrefixOnly; do
    run_loader "$ALL_KEYS" "gtk.icon_theme_name: $icons" "regolith.wallpaper.file: $WORK/wall.png" 2> "$WORK/stderr"
    expect "unavailable icon theme $icons: Adwaita" 'org.gnome.desktop.interface icon-theme Adwaita'
    expect_diagnostics "unavailable icon theme $icons" 1 "$icons"
    expect "unavailable icon theme $icons: rest of the look" "org.gnome.desktop.background picture-uri file://$WORK/wall.png"
done

# The terminal loader with Ptyxis left alone: foot's look file, and the
# include line in foot.ini. gnome.terminal.font stays unset.
TERMINAL_LOADER=$PWD/usr/share/regolith-look/terminal_loader.sh
FOOT_DIR=$WORK/config/foot
FOOT_LOOK=$FOOT_DIR/regolith-look.ini
PALETTE=('gnome.terminal.color0: #abc' 'gnome.terminal.color1: #123456789'
         'gnome.terminal.color2: #FFFF0000FFFF' 'gnome.terminal.color3: #c0ffee ')
for i in 4 5 6 7 8 9 10 11 12 13 14 15; do
    PALETTE+=("gnome.terminal.color$i: #0000$((i + 10))")
done

# foot --version: reports foot $STUB_FOOT_VERSION, or fails when it is unset,
# like a missing foot
cat > "$WORK/bin/foot" <<'EOF'
#!/bin/sh
[ "$1" = --version ] && [ -n "${STUB_FOOT_VERSION-}" ] || exit 127
echo "foot version: $STUB_FOOT_VERSION +pgo +ime +graphemes -assertions"
EOF
chmod +x "$WORK/bin/foot"

# run_terminals <resources...>: run the terminal loader in a fresh shell
run_terminals() {
    printf '%s\n' "$@" 'ptyxis.terminal.update: false' > "$STUB_RESOURCES"
    XDG_SESSION_TYPE=x11 XDG_CONFIG_HOME=$WORK/config PATH="$WORK/bin:$PATH" \
        bash "$TERMINAL_LOADER"
}

# expect_in <description> <file> <line>: the file has this line
expect_in() {
    if grep -qxF -- "$3" "$2" 2>/dev/null; then
        echo "ok   $1"
    else
        echo "FAIL $1: no '$3' in $2" >&2
        status=1
    fi
}

run_terminals "${PALETTE[@]}" 'gnome.terminal.background-color: banana' \
    'gnome.terminal.use-transparent-background: true' \
    'gnome.terminal.background-transparency-percent: 20'
expect_in 'foot: #RGB colour' "$FOOT_LOOK" 'regular0=AABBCC'
expect_in 'foot: #RRRGGGBBB colour' "$FOOT_LOOK" 'regular1=124578'
expect_in 'foot: #RRRRGGGGBBBB colour' "$FOOT_LOOK" 'regular2=FF00FF'
expect_in 'foot: blanks around a colour' "$FOOT_LOOK" 'regular3=C0FFEE'
expect_in 'foot: bright colours' "$FOOT_LOOK" 'bright7=000025'
expect_in 'foot: unusable background-color falls back to color0' "$FOOT_LOOK" 'background=AABBCC'
expect_in 'foot: foreground defaults to color7' "$FOOT_LOOK" 'foreground=000017'
expect_in 'foot: cursor' "$FOOT_LOOK" 'cursor=124578 000018'
expect_in 'foot: transparency' "$FOOT_LOOK" 'alpha=0.8'
expect_in 'foot: new foot.ini includes the look' "$FOOT_DIR/foot.ini" "include=$FOOT_LOOK"

run_terminals "${PALETTE[@]}" 'gnome.terminal.use-transparent-background: true' \
    'gnome.terminal.background-transparency-percent: '
expect_in 'foot: blank transparency percent means 4' "$FOOT_LOOK" 'alpha=0.96'

# The colours go to [colors-dark] from foot 1.26 on, which deprecates
# [colors], and to [colors] for older versions, which reject [colors-dark],
# and when foot reports no version
for foot_case in ':colors' '1.25.0:colors' '1.26.0:colors-dark' '1.27.0:colors-dark' '2.0.0:colors-dark'; do
    version=${foot_case%%:*} section=${foot_case#*:}
    STUB_FOOT_VERSION=$version run_terminals "${PALETTE[@]}"
    if [ "$(grep -c '^\[' "$FOOT_LOOK")" = 1 ] && grep -qxF "[$section]" "$FOOT_LOOK" &&
       [ "$(sed -n '/^\[/,$p' "$FOOT_LOOK" | grep -c '^regular[0-7]=')" = 8 ]; then
        echo "ok   foot ${version:-without a version}: colours in [$section]"
    else
        echo "FAIL foot ${version:-without a version}: colours not in [$section]:" >&2
        sed 's/^/       /' "$FOOT_LOOK" >&2
        status=1
    fi
done

# The user's foot.ini follows the include line byte for byte, keeps its
# mode, and gets the line once
printf 'font=Hack 12\n[colors]\nregular1=112233' > "$FOOT_DIR/foot.ini"
chmod 600 "$FOOT_DIR/foot.ini"
run_terminals "${PALETTE[@]}"
run_terminals "${PALETTE[@]}"
expected=$(printf 'include=%s\nfont=Hack 12\n[colors]\nregular1=112233' "$FOOT_LOOK"; echo .)
actual=$(cat "$FOOT_DIR/foot.ini"; echo .)
if [ "$actual" = "$expected" ] && [ "$(stat -c %a "$FOOT_DIR/foot.ini")" = 600 ]; then
    echo "ok   foot: user foot.ini includes the look first"
else
    echo "FAIL foot: user foot.ini changed otherwise:" >&2
    sed 's/^/       /' "$FOOT_DIR/foot.ini" >&2
    status=1
fi

# A palette entry that is missing changes nothing, and is named
rm -rf "$WORK/config"
if run_terminals "${PALETTE[@]:1}" 2> "$WORK/stderr" || ! grep -q 'gnome\.terminal\.color0\b' "$WORK/stderr" ||
   [ -e "$FOOT_DIR" ]; then
    echo "FAIL foot: missing color0 not reported, or files written:" >&2
    sed 's/^/       /' "$WORK/stderr" >&2
    status=1
else
    echo "ok   foot: missing color0 changes nothing"
fi

exit "$status"
