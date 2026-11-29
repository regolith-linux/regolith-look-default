#!/bin/sh
# Static checks over every look shipped by this source package.
# Run from the top of the source tree (debian/rules runs it at build time).
set -eu

LOOK_ROOT=usr/share/regolith-look
status=0
count=0
# Nerd Fonts 3 dropped the legacy Material Design range (nf-mdi-*,
# U+F500-U+FD46): its code points render as tofu or as another icon.
# This matches their UTF-8 encoding, EF 94 80 to EF B5 86.
LEGACY_MDI=$(printf '\357[\224-\264][\200-\277]|\357\265[\200-\206]')

for dir in "$LOOK_ROOT"/*/; do
    look=$(basename "$dir")
    root="$dir/root"
    count=$((count + 1))

    if [ ! -f "$root" ]; then
        echo "FAIL $look: missing root" >&2
        status=1
        continue
    fi

    # GTK4/libadwaita apps only follow org.gnome.desktop.interface color-scheme,
    # which the look loader sets from gtk.color_scheme.
    scheme=$(sed -n 's/^gtk\.color_scheme:[[:space:]]*\([^[:space:]]*\)[[:space:]]*$/\1/p' "$root")
    case "$scheme" in
        default|prefer-dark|prefer-light) echo "ok   $look: gtk.color_scheme $scheme" ;;
        "") echo "FAIL $look: gtk.color_scheme is not set" >&2; status=1 ;;
        *) echo "FAIL $look: invalid gtk.color_scheme '$scheme'" >&2; status=1 ;;
    esac

    # ...and their accent colour from accent-color, which the loader sets from
    # gtk.accent_color if present: an accent name or a #RRGGBB colour. Check
    # the value the loader sees, after the preprocessor has expanded macros
    # and includes as xrdb and trawldb do. Looks include their files by
    # installed path: take those from this tree.
    if ! resources=$(sed "s|^\([[:space:]]*#[[:space:]]*include[[:space:]]*\"\)/$LOOK_ROOT/|\1$LOOK_ROOT/|" "$root" \
            | cpp -P -fno-extended-identifiers -I.); then
        echo "FAIL $look: root cannot be preprocessed" >&2
        status=1
    elif printf '%s\n' "$resources" | grep -q '^[[:space:]]*gtk\.accent_color[[:space:]]*:'; then
        accent=$(printf '%s\n' "$resources" \
            | sed -n 's/^[[:space:]]*gtk\.accent_color[[:space:]]*:[[:space:]]*//p' \
            | tail -n 1 | sed 's/[[:space:]]*$//')
        case $(printf '%s' "$accent" | tr '[:upper:]' '[:lower:]') in
            blue|teal|green|yellow|orange|red|pink|purple|slate|brown|\
            \#[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f])
                echo "ok   $look: gtk.accent_color $accent" ;;
            *) echo "FAIL $look: invalid gtk.accent_color '$accent'" >&2; status=1 ;;
        esac
    fi

    # Glyphs must use the Nerd Fonts 3 code points (nf-md-* is U+F0001 and up).
    legacy=$(LC_ALL=C grep -rnI -E "$LEGACY_MDI" "$dir" || true)
    if [ -n "$legacy" ]; then
        echo "FAIL $look: legacy Nerd Fonts Material Design code points (U+F500-U+FD46):" >&2
        printf '%s\n' "$legacy" >&2
        status=1
    else
        echo "ok   $look: no legacy Nerd Fonts Material Design code points"
    fi
done

if [ "$count" -eq 0 ]; then
    echo "FAIL no looks found under $LOOK_ROOT" >&2
    exit 1
fi

exit "$status"
