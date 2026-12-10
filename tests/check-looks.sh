#!/bin/sh
# Static checks over every look shipped by this source package.
# Run from the top of the source tree (debian/rules runs it at build time).
set -eu

LOOK_ROOT=usr/share/regolith-look
status=0
count=0

# A look's GTK theme must load wherever its binary package is installed:
# GTK 3 silently falls back to its light built-in theme for one it cannot
# load. So it must be built into GTK 3, or be shipped (as
# <theme>/gtk-3.<minor>/gtk.css under usr/share/themes) by the look's
# package or a package it depends on: one of this source's packages, a
# package installed here, or a distribution package listed below.
GTK3_BUILTIN_THEMES='Adwaita HighContrast HighContrastInverse win32'
GTK3_MINORS='24 22 20 18 16 14 0'
# "<theme> <package>" for distribution packages that ship a GTK 3 theme, so
# the check holds on build machines where they are not installed
KNOWN_THEME_PACKAGES='Adwaita-dark gnome-themes-extra
Adwaita-dark gnome-themes-extra-data'
# How deep to follow dependencies of dependencies
DEPENDS_DEPTH=4

# look_resource <root> <resource>: print the value the look's root file
# (with its #include files from this tree and its #define macros) gives the
# resource; the last definition wins, as in the X resource database
look_resource() {
    awk -v key="$2" '
        function load(file, depth,   line, inc, base, name, value) {
            if (depth > 8)
                return
            base = file
            sub(/[^\/]*$/, "", base)
            while ((getline line < file) > 0) {
                if (line ~ /^[ \t]*#[ \t]*include[ \t]*"/) {
                    inc = line
                    sub(/^[ \t]*#[ \t]*include[ \t]*"/, "", inc)
                    sub(/".*/, "", inc)
                    if (inc ~ /^\//)
                        load(substr(inc, 2), depth + 1)
                    else
                        load(base inc, depth + 1)
                } else if (line ~ /^[ \t]*#[ \t]*define[ \t]/) {
                    sub(/^[ \t]*#[ \t]*define[ \t]+/, "", line)
                    name = line
                    sub(/[ \t].*/, "", name)
                    value = line
                    sub(/^[^ \t]*[ \t]*/, "", value)
                    sub(/[ \t]+$/, "", value)
                    macro[name] = value
                } else if (line ~ "^[ \t]*" key "[ \t]*:") {
                    sub(/^[^:]*:[ \t]*/, "", line)
                    sub(/[ \t]+$/, "", line)
                    result = line
                }
            }
            close(file)
        }
        BEGIN {
            gsub(/\./, "\\.", key)
            load(ARGV[1], 0)
            for (i = 0; i < 8 && (result in macro); i++)
                result = macro[result]
            print result
            exit
        }' "$1"
}

# source_packages: print this source's binary packages, the first one (which
# debian/install belongs to) first
source_packages() {
    sed -n 's/^Package:[[:space:]]*//p' debian/control | sed 's/[[:space:]]*$//'
}

first_package() {
    source_packages | head -n 1
}

# install_file <package>: print the debhelper install file of one of this
# source's binary packages
install_file() {
    if [ -f "debian/$1.install" ]; then
        echo "debian/$1.install"
    elif [ -f debian/install ] && [ "$1" = "$(first_package)" ]; then
        echo debian/install
    else
        return 1
    fi
}

# installs <install file> <path>: succeed when an entry of the install file
# copies <path> from this tree (the entry itself or a directory above it)
installs() {
    while read -r src _ || [ -n "$src" ]; do
        src=${src#./}
        src=${src%/}
        case $src in
            ''|'#'*) continue ;;
        esac
        # shellcheck disable=SC2254 # entries are glob patterns
        case $2 in
            $src|$src/*) return 0 ;;
        esac
    done < "$1"
    return 1
}

# look_package <look directory>: print the binary package that installs it
look_package() {
    source_packages > "$WORK/packages"
    while IFS= read -r pkg; do
        if file=$(install_file "$pkg") && installs "$file" "$1"; then
            echo "$pkg"
            return 0
        fi
    done < "$WORK/packages"
    return 1
}

# package_depends <package>: print the Depends and Pre-Depends of one of
# this source's binary packages, one comma-separated group per line, or of
# an installed package
package_depends() {
    if source_packages | grep -qxF -- "$1"; then
        awk -v pkg="$1" '
            BEGIN { RS = ""; FS = "\n" }
            {
                name = ""; field = ""; deps = ""
                for (i = 1; i <= NF; i++) {
                    if ($i ~ /^#/)
                        continue
                    if ($i ~ /^[ \t]/) {
                        if (field == "Depends" || field == "Pre-Depends")
                            deps = deps " " $i
                        continue
                    }
                    field = $i
                    sub(/:.*/, "", field)
                    value = $i
                    sub(/^[^:]*:[ \t]*/, "", value)
                    if (field == "Package")
                        name = value
                    else if (field == "Depends" || field == "Pre-Depends")
                        deps = deps "," value
                }
                if (name == pkg)
                    print deps
            }' debian/control
    elif command -v dpkg-query > /dev/null 2>&1; then
        dpkg-query -W -f '${Depends},${Pre-Depends}\n' "$1" 2>/dev/null
    fi | tr ',' '\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//; /^$/d'
}

# ships_theme <package> <theme> <depth>: succeed when the package or one of
# its dependencies installs the GTK 3 theme
ships_theme() (
    pkg=$1 theme=$2 depth=$3
    if printf '%s\n' "$KNOWN_THEME_PACKAGES" | grep -qxF "$theme $pkg"; then
        exit 0
    fi
    if file=$(install_file "$pkg"); then
        for minor in $GTK3_MINORS; do
            css=usr/share/themes/$theme/gtk-3.$minor/gtk.css
            if [ -f "$css" ] && installs "$file" "$css"; then
                exit 0
            fi
        done
    elif command -v dpkg-query > /dev/null 2>&1; then
        files=$(dpkg-query -L "$pkg" 2>/dev/null || :)
        for minor in $GTK3_MINORS; do
            if printf '%s\n' "$files" | grep -qxF "/usr/share/themes/$theme/gtk-3.$minor/gtk.css"; then
                exit 0
            fi
        done
    fi
    if [ "$depth" -ge "$DEPENDS_DEPTH" ]; then
        exit 1
    fi
    package_depends "$pkg" > "$WORK/depends.$depth"
    while IFS= read -r group; do
        if group_ships_theme "$group" "$theme" $((depth + 1)); then
            exit 0
        fi
    done < "$WORK/depends.$depth"
    exit 1
)

# group_ships_theme <dependency group> <theme> <depth>: succeed when every
# alternative of a dependency like "a (>= 1) | b:any" ships the theme
group_ships_theme() (
    alternatives=$(printf '%s\n' "$1" | tr '|' '\n' |
        sed 's/([^)]*)//g; s/\[[^]]*\]//g; s/<[^>]*>//g; s/:[^[:space:]]*//; s/[[:space:]]//g; /^$/d')
    case $alternatives in
        ''|*\$*) exit 1 ;; # nothing, or an unexpanded substitution variable
    esac
    for alternative in $alternatives; do
        if ! ships_theme "$alternative" "$2" "$3"; then
            exit 1
        fi
    done
    exit 0
)

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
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

    theme=$(look_resource "$root" gtk.theme_name)
    builtin=false
    for name in $GTK3_BUILTIN_THEMES; do
        if [ "$theme" = "$name" ]; then
            builtin=true
        fi
    done
    if [ -n "$theme" ]; then
        if [ "$builtin" = true ]; then
            echo "ok   $look: GTK theme $theme is built into GTK 3"
        elif ! package=$(look_package "${dir%/}"); then
            echo "FAIL $look: GTK theme '$theme' is not built into GTK 3 and no binary package installs the look" >&2
            status=1
        elif ships_theme "$package" "$theme" 0; then
            echo "ok   $look: GTK theme $theme comes with $package"
        else
            echo "FAIL $look: GTK theme '$theme' is neither built into GTK 3 nor provided by a package $package depends on" >&2
            status=1
        fi
    fi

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
