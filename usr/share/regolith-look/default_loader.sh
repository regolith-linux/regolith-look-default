#! /bin/bash

# This script updates the desktop UI configuration based on Xresources
set -eE -u -o pipefail

RESOURCE_GETTER="xrescat"
if [[ $XDG_SESSION_TYPE == "wayland" ]]; then
    RESOURCE_GETTER="trawlcat"
fi

# path_to_uri <path>: print the file:// URI for an absolute path. Every byte
# outside the URI unreserved set is percent-encoded, so '%', '#', '?', spaces
# and non-ASCII names reach GNOME as the same file.
path_to_uri() {
    local LC_ALL=C path=$1 uri='file://' c i
    for (( i = 0; i < ${#path}; i++ )); do
        c=${path:i:1}
        case $c in
            [A-Za-z0-9/._~-]) uri+=$c ;;
            *) printf -v c '%%%02X' "'$c"; uri+=$c ;;
        esac
    done
    printf '%s\n' "$uri"
}

# The accents org.gnome.desktop.interface accent-color takes, each with the
# colour libadwaita draws for it. brown is an Ubuntu addition: the installed
# schema decides which of them can be written.
ACCENT_COLORS=(
    blue:3584E4 teal:2190A4 green:3A944A yellow:C88800 orange:ED5B00
    red:E62D42 pink:D56199 purple:9141AC slate:6F8396 brown:B39169
)

# Resources whose colour stands for the look's accent when the look does not
# name one, in order of preference
ACCENT_FALLBACK_RESOURCES=(
    wm.client.focused.color.border
    wm.client.focused.color.indicator
    wm.bar.separator.color
)

# trim_blanks <string>: print the string without leading and trailing blanks
trim_blanks() {
    local s=$1
    s=${s#"${s%%[![:space:]]*}"}
    printf '%s\n' "${s%"${s##*[![:space:]]}"}"
}

# is_grey_color <RRGGBB>: true if the colour is too grey or too dark to stand
# for an accent: HSV saturation below 0.25 or HSV value below 0.30
is_grey_color() {
    local r=$((16#${1:0:2})) g=$((16#${1:2:2})) b=$((16#${1:4:2})) max min
    max=$(( r > g ? (r > b ? r : b) : (g > b ? g : b) ))
    min=$(( r < g ? (r < b ? r : b) : (g < b ? g : b) ))
    (( max * 100 < 30 * 255 || 4 * (max - min) < max ))
}

# nearest_accent <RRGGBB> <name:RRGGBB>...: print the name of the accent whose
# colour is nearest to RRGGBB, by CIE76 distance in CIELAB (sRGB, D65 white)
nearest_accent() {
    local color=$1 entry hex
    shift
    for entry in "$@"; do
        hex=${entry#*:}
        printf '%s %d %d %d\n' "${entry%%:*}" \
            "$((16#${hex:0:2}))" "$((16#${hex:2:2}))" "$((16#${hex:4:2}))"
    done | awk -v r=$((16#${color:0:2})) -v g=$((16#${color:2:2})) -v b=$((16#${color:4:2})) '
        function linear(c) { c /= 255; return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ^ 2.4 }
        function f(t) { return t > 216 / 24389 ? t ^ (1 / 3) : t * 841 / 108 + 4 / 29 }
        function lab(r, g, b,    x, y, z) {
            r = linear(r); g = linear(g); b = linear(b)
            x = f((0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047)
            y = f(0.2126729 * r + 0.7151522 * g + 0.0721750 * b)
            z = f((0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883)
            L = 116 * y - 16; A = 500 * (x - y); B = 200 * (y - z)
        }
        BEGIN { lab(r, g, b); l0 = L; a0 = A; b0 = B }
        {
            lab($2, $3, $4)
            d = (L - l0) ^ 2 + (A - a0) ^ 2 + (B - b0) ^ 2
            if (best == "" || d < min) { best = $1; min = d }
        }
        END { if (best != "") print best }'
}

# accent_user_value: print the accent-color value the user's settings hold;
# print nothing if the key has its default (never set, or reset). GSettings
# itself tells these apart, whichever backend the session uses.
accent_user_value() {
    python3 -I -c '
from gi.repository import Gio
value = Gio.Settings.new("org.gnome.desktop.interface").get_user_value("accent-color")
if value is not None:
    print(value.get_string())
'
}

# load_accent_color: set org.gnome.desktop.interface accent-color, which
# GTK4/libadwaita apps take their accent colour from, from gtk.accent_color
# (an accent name or a #RRGGBB colour) or else from the look's own colours.
# Without either, reset it so no earlier look's accent is left behind. An
# accent the user picked (any value set other than the one written here last)
# is kept.
load_accent_color() {
    local state_file="${XDG_STATE_HOME:-${HOME}/.local/state}/regolith/accent-color"
    local keys accepted user_value written entry value color resource accent=''
    local candidates=()

    # The key exists from GNOME 47 on
    keys=$(gsettings list-keys org.gnome.desktop.interface)
    if [[ ! "${keys}" =~ (^|$'\n')accent-color($'\n'|$) ]]; then
        return 0
    fi

    # If the user's choice cannot be told, change nothing
    user_value=$(accent_user_value 2>/dev/null) || return 0
    written=$(cat -- "${state_file}" 2>/dev/null || :)
    if [[ -n ${user_value} && ${user_value} != "${written}" ]]; then
        return 0
    fi

    # The accents this schema accepts ('blue', ... one per line), and those
    # of them a colour can map to
    accepted=$'\n'$(gsettings range org.gnome.desktop.interface accent-color)$'\n'
    for entry in "${ACCENT_COLORS[@]}"; do
        if [[ ${accepted} == *$'\n'"'${entry%%:*}'"$'\n'* ]]; then
            candidates+=("${entry}")
        fi
    done

    # Most looks leave these resources unset: that is no error
    value=$(trim_blanks "$($RESOURCE_GETTER gtk.accent_color 2>/dev/null || :)")
    if [[ ${value} =~ ^#([0-9A-Fa-f]{6})$ ]]; then
        accent=$(nearest_accent "${BASH_REMATCH[1]}" "${candidates[@]}")
    elif [[ ${accepted} == *$'\n'"'${value,,}'"$'\n'* ]]; then
        accent=${value,,}
    elif [[ -n ${value} ]]; then
        printf "Accent colour '%s' (gtk.accent_color) is invalid, using the look's colours instead\n" "${value}" >&2
    fi

    if [[ -z ${accent} ]]; then
        for resource in "${ACCENT_FALLBACK_RESOURCES[@]}"; do
            color=$(trim_blanks "$($RESOURCE_GETTER "${resource}" 2>/dev/null || :)")
            if [[ ${color} =~ ^#([0-9A-Fa-f]{6})$ ]] && ! is_grey_color "${BASH_REMATCH[1]}"; then
                accent=$(nearest_accent "${BASH_REMATCH[1]}" "${candidates[@]}")
                break
            fi
        done
    fi

    if [[ -n ${accent} ]]; then
        gsettings set org.gnome.desktop.interface accent-color "${accent}"
    else
        gsettings reset org.gnome.desktop.interface accent-color
    fi
    # Remember what was written, to tell it from an accent the user picks later
    { mkdir -p -- "${state_file%/*}" && printf '%s\n' "${accent}" > "${state_file}"; } 2>/dev/null || :
}

load_look() {
    # Set GNOME interface options from Xresources values if specifed by Xresources
    GTK_THEME=$($RESOURCE_GETTER gtk.theme_name || :)
    if [[ -n ${GTK_THEME:-} ]]; then
        gsettings set org.gnome.desktop.interface gtk-theme "${GTK_THEME}"
    fi

    ICON_THEME=$($RESOURCE_GETTER gtk.icon_theme_name || :)
    if [[ -n ${ICON_THEME:-} ]]; then
        gsettings set org.gnome.desktop.interface icon-theme "${ICON_THEME}"
    fi

    WM_FONT=$($RESOURCE_GETTER gtk.font_name || :)
    if [[ -n ${WM_FONT:-} ]]; then
        gsettings set org.gnome.desktop.interface font-name "${WM_FONT}"
    fi

    DOC_FONT=$($RESOURCE_GETTER gtk.document_font_name || :)
    if [[ -n ${DOC_FONT:-} ]]; then
        gsettings set org.gnome.desktop.interface document-font-name "${DOC_FONT}"
    fi

    MONO_FONT=$($RESOURCE_GETTER gtk.monospace_font_name || :)
    if [[ -n ${MONO_FONT:-} ]]; then
        gsettings set org.gnome.desktop.interface monospace-font-name "${MONO_FONT}"
    fi

    COLOR_SCHEME=$($RESOURCE_GETTER gtk.color_scheme || :)
    if [[ -n ${COLOR_SCHEME:-} ]]; then
      # Ensure the color-scheme key is supported before setting its value
      INTERFACE_KEYS=$(gsettings list-keys org.gnome.desktop.interface)
      if [[ "${INTERFACE_KEYS}" =~ (^|$'\n')color-scheme($'\n'|$) ]]; then
        gsettings set org.gnome.desktop.interface color-scheme "${COLOR_SCHEME}"
      fi
    fi

    # GTK4/libadwaita apps take their accent colour from accent-color
    load_accent_color
    
    # Set the wallpaper
    WALLPAPER_FILE=$($RESOURCE_GETTER regolith.wallpaper.file || :)
    WALLPAPER_FILE_RESOLVED=$(realpath -e "${WALLPAPER_FILE/#~/${HOME}}" 2>/dev/null || :)
    WALLPAPER_FILE_OPTIONS=$($RESOURCE_GETTER regolith.wallpaper.options || :)
    WALLPAPER_PRIMARY_COLOR=$($RESOURCE_GETTER regolith.wallpaper.color.primary || :)

    if [[ -f ${WALLPAPER_FILE_RESOLVED:-} ]]; then
        WALLPAPER_URI=$(path_to_uri "${WALLPAPER_FILE_RESOLVED}")
        gsettings set org.gnome.desktop.background picture-uri "${WALLPAPER_URI}"
        # With the dark style (color-scheme prefer-dark) GNOME draws picture-uri-dark
        # instead, so set it too where the key exists (GNOME 42 and later)
        BACKGROUND_KEYS=$(gsettings list-keys org.gnome.desktop.background)
        if [[ "${BACKGROUND_KEYS}" =~ (^|$'\n')picture-uri-dark($'\n'|$) ]]; then
            gsettings set org.gnome.desktop.background picture-uri-dark "${WALLPAPER_URI}"
        fi
        gsettings set org.gnome.desktop.background picture-options "${WALLPAPER_FILE_OPTIONS:-wallpaper}"
    elif [[ -n ${WALLPAPER_FILE:-} ]]; then
        printf 'Path to wallpaper file (%s) is invalid\n' "${WALLPAPER_FILE}" >&2
    elif [[ -n ${WALLPAPER_PRIMARY_COLOR:-} ]]; then
        gsettings set org.gnome.desktop.background picture-options none
        gsettings set org.gnome.desktop.background picture-uri none        
        gsettings set org.gnome.desktop.background primary-color "${WALLPAPER_PRIMARY_COLOR}"

        WALLPAPER_SECONDARY_COLOR=$($RESOURCE_GETTER regolith.wallpaper.color.secondary || :)
        WALLPAPER_COLOR_SHADE_TYPE=$($RESOURCE_GETTER regolith.wallpaper.color.shading.type || :)

        if [[ -n ${WALLPAPER_SECONDARY_COLOR:-} ]] && [[ -n ${WALLPAPER_COLOR_SHADE_TYPE} ]]; then
            gsettings set org.gnome.desktop.background secondary-color "${WALLPAPER_SECONDARY_COLOR}"
            gsettings set org.gnome.desktop.background color-shading-type "${WALLPAPER_COLOR_SHADE_TYPE}"
        else
            gsettings set org.gnome.desktop.background color-shading-type 'solid'
        fi
    fi

    # Set the lockscreen (screensaver) wallpaper
    LOCKSCREEN_WALLPAPER_FILE=$($RESOURCE_GETTER regolith.lockscreen.wallpaper.file || :)
    LOCKSCREEN_WALLPAPER_FILE_RESOLVED=$(realpath -e "${LOCKSCREEN_WALLPAPER_FILE/#~/${HOME}}" 2>/dev/null || :)
    LOCKSCREEN_WALLPAPER_FILE_OPTIONS=$($RESOURCE_GETTER regolith.lockscreen.wallpaper.options || :)
    LOCKSCREEN_WALLPAPER_PRIMARY_COLOR=$($RESOURCE_GETTER regolith.lockscreen.wallpaper.color.primary || :)

    if [[ -f ${LOCKSCREEN_WALLPAPER_FILE_RESOLVED:-} ]]; then
        LOCKSCREEN_WALLPAPER_URI=$(path_to_uri "${LOCKSCREEN_WALLPAPER_FILE_RESOLVED}")
        gsettings set org.gnome.desktop.screensaver picture-uri "${LOCKSCREEN_WALLPAPER_URI}"
        gsettings set org.gnome.desktop.screensaver picture-options "${LOCKSCREEN_WALLPAPER_FILE_OPTIONS:-wallpaper}"
    elif [[ -n ${LOCKSCREEN_WALLPAPER_FILE:-} ]]; then
        printf 'Path to lockscreen wallpaper file (%s) is invalid\n' "${LOCKSCREEN_WALLPAPER_FILE}" >&2
    elif [[ -n ${LOCKSCREEN_WALLPAPER_PRIMARY_COLOR:-} ]]; then
        gsettings set org.gnome.desktop.screensaver picture-options none
        gsettings set org.gnome.desktop.screensaver picture-uri none        
        gsettings set org.gnome.desktop.screensaver primary-color "${LOCKSCREEN_WALLPAPER_PRIMARY_COLOR}"

        LOCKSCREEN_WALLPAPER_SECONDARY_COLOR=$($RESOURCE_GETTER regolith.lockscreen.wallpaper.color.secondary || :)
        LOCKSCREEN_WALLPAPER_COLOR_SHADE_TYPE=$($RESOURCE_GETTER regolith.lockscreen.wallpaper.color.shading.type || :)

        if [[ -n ${LOCKSCREEN_WALLPAPER_SECONDARY_COLOR:-} ]] && [[ -n ${LOCKSCREEN_WALLPAPER_COLOR_SHADE_TYPE} ]]; then
            gsettings set org.gnome.desktop.screensaver secondary-color "${LOCKSCREEN_WALLPAPER_SECONDARY_COLOR}"
            gsettings set org.gnome.desktop.screensaver color-shading-type "${LOCKSCREEN_WALLPAPER_COLOR_SHADE_TYPE}"
        else
            gsettings set org.gnome.desktop.screensaver color-shading-type 'solid'
        fi
    fi

    # Configure the gnome-terminal profile
    if command -v gnome-terminal &>/dev/null; then # check if gnome-terminal is in ${PATH}
        UPDATE_TERM_FLAG=$($RESOURCE_GETTER gnome.terminal.update true || :) # if unspecified, default to true
        if [[ "${UPDATE_TERM_FLAG:-}" == 'true' ]] && \
           [[ -f '/usr/share/regolith-ftue/regolith-init-term-profile' ]] ; then
            /usr/share/regolith-ftue/regolith-init-term-profile
        fi
    fi
}
