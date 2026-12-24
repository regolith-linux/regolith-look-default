#! /bin/bash

# This script updates the desktop UI configuration based on Xresources
set -eE -u -o pipefail

# Every lookup below passes an empty default, so a resource the look leaves
# out or empty gives an empty value, as it does without one. Without a
# default trawlcat prints "Error: No default value provided" for each of them.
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

# Themes compiled into GTK 3 itself, loadable whatever is installed
GTK3_BUILTIN_THEMES=(Adwaita HighContrast HighContrastInverse win32)

# gtk_theme_available <name>: succeed when GTK 3 would load the theme <name>
# for this user. Besides its built-in themes, GTK 3 looks for
# <name>/gtk-3.<minor>/gtk.css (minor 24 down to 14 in even steps, then 0)
# under the user's data directory, ~/.themes, every system data directory and
# its own prefix, in that order, and loads the first file it finds.
gtk_theme_available() {
    local name=$1 theme dir minor css
    local -a dirs data_dirs

    for theme in "${GTK3_BUILTIN_THEMES[@]}"; do
        if [[ $name == "$theme" ]]; then
            return 0
        fi
    done

    dirs=("${XDG_DATA_HOME:-${HOME}/.local/share}/themes" "${HOME}/.themes")
    IFS=: read -r -a data_dirs <<< "${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
    for dir in "${data_dirs[@]}"; do
        if [[ -n $dir ]]; then
            dirs+=("${dir}/themes")
        fi
    done
    dirs+=("${GTK_DATA_PREFIX:-/usr}/share/themes")

    for dir in "${dirs[@]}"; do
        for minor in 24 22 20 18 16 14 0; do
            css="${dir}/${name}/gtk-3.${minor}/gtk.css"
            if [[ -e $css ]]; then
                # GTK stops at the first file found, even one it cannot read
                [[ -f $css && -r $css ]]
                return
            fi
        done
    done
    return 1
}

# icon_theme_index <index.theme>: succeed when the file is a key file GTK can
# parse with a Directories entry in its [Icon Theme] group. Fails with 1 when
# GTK cannot parse it (GTK then reads the next one) and 2 when it parses but
# names no directories (GTK then gives up on the theme).
icon_theme_index() {
    local LC_ALL=C line group='' key directories=false

    if [[ ! -f $1 || ! -r $1 ]]; then
        return 1
    fi
    while IFS= read -r line || [[ -n $line ]]; do
        line=${line%$'\r'}
        line=${line#"${line%%[![:space:]]*}"}
        if [[ -z $line || $line == '#'* ]]; then
            continue
        elif [[ $line == '['* ]]; then
            if [[ ! $line =~ ^\[([^][]+)\][[:blank:]]*$ ]]; then
                return 1
            fi
            group=${BASH_REMATCH[1]}
        elif [[ $line == ?*=* && $line != '='* && -n $group ]]; then
            key=${line%%=*}
            key=${key%"${key##*[![:space:]]}"}
            if [[ $key == *[][]* && ! $key =~ ^[^][]+\[[^][]+\]$ ]]; then
                return 1
            fi
            if [[ $group == 'Icon Theme' && $key == Directories ]]; then
                directories=true
            fi
        else
            return 1
        fi
    done < "$1"
    if [[ $directories == true ]]; then
        return 0
    fi
    return 2
}

# icon_theme_available <name>: succeed when GTK finds the icon theme <name>.
# GTK 3 and 4 search icons/ under the user's data directory, ~/.icons, then
# icons/ and pixmaps/ under every system data directory, and use the first
# <name>/index.theme they can parse.
icon_theme_available() {
    local name=$1 dir sub state
    local -a dirs data_dirs

    dirs=("${XDG_DATA_HOME:-${HOME}/.local/share}/icons" "${HOME}/.icons")
    IFS=: read -r -a data_dirs <<< "${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
    for sub in icons pixmaps; do
        for dir in "${data_dirs[@]}"; do
            if [[ -n $dir ]]; then
                dirs+=("${dir}/${sub}")
            fi
        done
    done

    for dir in "${dirs[@]}"; do
        state=0
        icon_theme_index "${dir}/${name}/index.theme" || state=$?
        if [[ $state != 1 ]]; then
            return "$state"
        fi
    done
    return 1
}

# gvariant_string <text>: print the string held by the GVariant text form
# 'text' (or "text") that gsettings get prints; nothing for anything else
gvariant_string() {
    local text=$1 quote out='' c

    quote=${text:0:1}
    if [[ ${#text} -lt 2 || ( $quote != "'" && $quote != '"' ) || ${text: -1} != "$quote" ]]; then
        return 0
    fi
    text=${text:1:${#text}-2}
    while [[ $text == *\\* ]]; do
        out+=${text%%\\*}
        text=${text#*\\}
        case ${text:0:1} in
            [abfnrtv]) printf -v c '%b' "\\${text:0:1}"; text=${text:1} ;;
            u) printf -v c '%b' "\\u${text:1:4}"; text=${text:5} ;;
            U) printf -v c '%b' "\\U${text:1:8}"; text=${text:9} ;;
            *) c=${text:0:1}; text=${text:1} ;;
        esac
        out+=$c
    done
    printf '%s\n' "${out}${text}"
}

# set_gtk_prefer_dark <settings.ini> <true|false>: record whether GTK should
# use the dark variant of its theme in a GTK 3/4 settings file. Only the
# gtk-application-prefer-dark-theme entry of the [Settings] group changes
# (the group is added when absent); every other byte is kept, the file is
# written through a symbolic link and left alone when already up to date.
# Fails when the file cannot be read or written.
set_gtk_prefer_dark() {
    local LC_ALL=C file=$1 value=$2
    local key=gtk-application-prefer-dark-theme
    local line nl body cr trimmed current old='' new='' eol=$'\n'
    local first=true in_settings=false found=false insert_at=-1 insert_eol=$'\n'

    if [[ -e $file ]]; then
        if [[ ! -f $file || ! -r $file ]]; then
            return 1
        fi
        while :; do
            if IFS= read -r line; then
                nl=$'\n'
            elif [[ -n $line ]]; then
                nl=''
            else
                break
            fi
            old+=$line$nl
            body=${line%$'\r'}
            cr=${line:${#body}}
            if [[ $first == true ]]; then
                eol=$cr$'\n'
                first=false
            fi
            trimmed=${body#"${body%%[![:space:]]*}"}
            trimmed=${trimmed%"${trimmed##*[![:space:]]}"}

            if [[ $trimmed == \[*\] ]]; then
                in_settings=false
                if [[ $trimmed == '[Settings]' ]]; then
                    in_settings=true
                    if [[ $insert_at -lt 0 ]]; then
                        # an unterminated last line gets its line break here
                        new+=$line${nl:-$cr$'\n'}
                        insert_at=${#new}
                        insert_eol=$cr$'\n'
                        continue
                    fi
                fi
            elif [[ $in_settings == true && $trimmed =~ ^${key}[[:space:]]*= ]]; then
                if [[ $found == true ]]; then
                    continue # a duplicate entry would be ignored by GTK
                fi
                found=true
                current=${trimmed#*=}
                current=${current#"${current%%[![:space:]]*}"}
                case $value:$current in
                    true:true|true:1|false:false|false:0) ;;
                    *) line=$key=$value$cr ;;
                esac
            fi
            new+=$line$nl
        done < "$file"
    fi

    if [[ $found == false ]]; then
        if [[ $insert_at -ge 0 ]]; then
            new=${new:0:insert_at}$key=$value$insert_eol${new:insert_at}
        else
            if [[ -n $new && $new != *$'\n' ]]; then
                new+=$eol
            fi
            new+="[Settings]${eol}${key}=${value}${eol}"
        fi
    fi

    if [[ -e $file && $new == "$old" ]]; then
        return 0
    fi
    if [[ -e $file && ! -w $file ]]; then
        return 1
    fi
    mkdir -p -- "${file%/*}" 2>/dev/null || return 1
    { printf '%s' "$new" > "$file"; } 2>/dev/null || return 1
}

# trim_blanks <string>: print the string without leading and trailing blanks
trim_blanks() {
    local s=$1
    s=${s#"${s%%[![:space:]]*}"}
    printf '%s\n' "${s%"${s##*[![:space:]]}"}"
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
# GTK4/libadwaita apps take their accent colour from, to the accent the look
# names in gtk.accent_color: one of the accent names the installed schema
# lists (blue, teal, green, yellow, orange, red, pink, purple, slate, plus
# brown on Ubuntu). A look without it, or with any other value, gets the key
# reset, so no earlier look's accent is left behind. An accent the user picked
# (any value set other than the one written here last) is kept.
load_accent_color() {
    local state_file="${XDG_STATE_HOME:-${HOME}/.local/state}/regolith/accent-color"
    local keys accepted user_value written value accent=''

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

    # The accents this schema accepts ('blue', ... one per line)
    accepted=$'\n'$(gsettings range org.gnome.desktop.interface accent-color)$'\n'

    value=$(trim_blanks "$($RESOURCE_GETTER gtk.accent_color '' || :)")
    if [[ -n ${value} && ${accepted} == *$'\n'"'${value,,}'"$'\n'* ]]; then
        accent=${value,,}
    elif [[ -n ${value} ]]; then
        printf "Accent colour '%s' (gtk.accent_color) is not an accent this GNOME offers, using its default accent\n" "${value}" >&2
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
    GTK_THEME=$($RESOURCE_GETTER gtk.theme_name '' || :)
    COLOR_SCHEME=$($RESOURCE_GETTER gtk.color_scheme '' || :)
    GTK_THEME_DARK_BASE=false
    # The theme in effect once the look is applied: the look's own, else the
    # current one when the look sets a colour scheme (it governs that theme)
    GTK_THEME_EFFECTIVE=${GTK_THEME:-}
    if [[ -z ${GTK_THEME_EFFECTIVE} && -n ${COLOR_SCHEME:-} ]]; then
        GTK_THEME_EFFECTIVE=$(gvariant_string "$(gsettings get org.gnome.desktop.interface gtk-theme 2>/dev/null || :)")
    fi
    if [[ -n ${GTK_THEME_EFFECTIVE} ]]; then
        GTK_THEME_SET=${GTK_THEME_EFFECTIVE}
        # Never hand GTK a theme it cannot load: it would silently fall back
        # to its light built-in theme. Prefer the base of a missing *-dark
        # theme, with the dark preference, over Adwaita.
        if ! gtk_theme_available "${GTK_THEME_EFFECTIVE}"; then
            GTK_THEME_SET=Adwaita
            if [[ ${GTK_THEME_EFFECTIVE,,} == ?*-dark ]] && gtk_theme_available "${GTK_THEME_EFFECTIVE%?????}"; then
                GTK_THEME_SET=${GTK_THEME_EFFECTIVE%?????}
                GTK_THEME_DARK_BASE=true
            fi
            printf 'GTK theme %s cannot be loaded, using %s instead\n' "${GTK_THEME_EFFECTIVE}" "${GTK_THEME_SET}" >&2
        fi
        # An available theme already in effect is left as it is
        if [[ -n ${GTK_THEME:-} || ${GTK_THEME_SET} != "${GTK_THEME_EFFECTIVE}" ]]; then
            gsettings set org.gnome.desktop.interface gtk-theme "${GTK_THEME_SET}"
        fi
    fi

    ICON_THEME=$($RESOURCE_GETTER gtk.icon_theme_name '' || :)
    if [[ -n ${ICON_THEME:-} ]]; then
        ICON_THEME_SET=${ICON_THEME}
        # GTK falls back silently to its own icons for a theme it cannot find
        if ! icon_theme_available "${ICON_THEME}"; then
            ICON_THEME_SET=Adwaita
            printf 'Icon theme %s cannot be found, using %s instead\n' "${ICON_THEME}" "${ICON_THEME_SET}" >&2
        fi
        gsettings set org.gnome.desktop.interface icon-theme "${ICON_THEME_SET}"
    fi

    WM_FONT=$($RESOURCE_GETTER gtk.font_name '' || :)
    if [[ -n ${WM_FONT:-} ]]; then
        gsettings set org.gnome.desktop.interface font-name "${WM_FONT}"
    fi

    DOC_FONT=$($RESOURCE_GETTER gtk.document_font_name '' || :)
    if [[ -n ${DOC_FONT:-} ]]; then
        gsettings set org.gnome.desktop.interface document-font-name "${DOC_FONT}"
    fi

    MONO_FONT=$($RESOURCE_GETTER gtk.monospace_font_name '' || :)
    if [[ -n ${MONO_FONT:-} ]]; then
        gsettings set org.gnome.desktop.interface monospace-font-name "${MONO_FONT}"
    fi

    GTK_PREFER_DARK=false
    if [[ ${COLOR_SCHEME:-} == prefer-dark || ${GTK_THEME_DARK_BASE} == true ]]; then
        GTK_PREFER_DARK=true
    fi
    # A look that swapped a missing *-dark theme for its base is dark: tell
    # GTK 4 and libadwaita too, unless the look names its own colour scheme
    if [[ -z ${COLOR_SCHEME:-} && ${GTK_THEME_DARK_BASE} == true ]]; then
        COLOR_SCHEME=prefer-dark
    fi
    if [[ -n ${COLOR_SCHEME:-} ]]; then
      # Ensure the color-scheme key is supported before setting its value
      INTERFACE_KEYS=$(gsettings list-keys org.gnome.desktop.interface)
      if [[ "${INTERFACE_KEYS}" =~ (^|$'\n')color-scheme($'\n'|$) ]]; then
        gsettings set org.gnome.desktop.interface color-scheme "${COLOR_SCHEME}"
      fi
    fi

    # GTK 3 never reads color-scheme, and GTK 4 only picks the dark variant of
    # its theme from gtk-application-prefer-dark-theme: record it in the
    # user's own GTK settings for both
    if [[ -n ${GTK_THEME:-} || -n ${COLOR_SCHEME:-} ]]; then
        for GTK_SETTINGS_FILE in "${XDG_CONFIG_HOME:-${HOME}/.config}"/gtk-{3,4}.0/settings.ini; do
            if ! set_gtk_prefer_dark "${GTK_SETTINGS_FILE}" "${GTK_PREFER_DARK}"; then
                printf 'Could not set the GTK dark preference in %s\n' "${GTK_SETTINGS_FILE}" >&2
            fi
        done
    fi

    # GTK4/libadwaita apps take their accent colour from accent-color
    load_accent_color

    # Set the wallpaper
    WALLPAPER_FILE=$($RESOURCE_GETTER regolith.wallpaper.file '' || :)
    WALLPAPER_FILE_RESOLVED=$(realpath -e "${WALLPAPER_FILE/#~/${HOME}}" 2>/dev/null || :)
    WALLPAPER_FILE_OPTIONS=$($RESOURCE_GETTER regolith.wallpaper.options '' || :)
    WALLPAPER_PRIMARY_COLOR=$($RESOURCE_GETTER regolith.wallpaper.color.primary '' || :)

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

        WALLPAPER_SECONDARY_COLOR=$($RESOURCE_GETTER regolith.wallpaper.color.secondary '' || :)
        WALLPAPER_COLOR_SHADE_TYPE=$($RESOURCE_GETTER regolith.wallpaper.color.shading.type '' || :)

        if [[ -n ${WALLPAPER_SECONDARY_COLOR:-} ]] && [[ -n ${WALLPAPER_COLOR_SHADE_TYPE} ]]; then
            gsettings set org.gnome.desktop.background secondary-color "${WALLPAPER_SECONDARY_COLOR}"
            gsettings set org.gnome.desktop.background color-shading-type "${WALLPAPER_COLOR_SHADE_TYPE}"
        else
            gsettings set org.gnome.desktop.background color-shading-type 'solid'
        fi
    fi

    # Set the lockscreen (screensaver) wallpaper
    LOCKSCREEN_WALLPAPER_FILE=$($RESOURCE_GETTER regolith.lockscreen.wallpaper.file '' || :)
    LOCKSCREEN_WALLPAPER_FILE_RESOLVED=$(realpath -e "${LOCKSCREEN_WALLPAPER_FILE/#~/${HOME}}" 2>/dev/null || :)
    LOCKSCREEN_WALLPAPER_FILE_OPTIONS=$($RESOURCE_GETTER regolith.lockscreen.wallpaper.options '' || :)
    LOCKSCREEN_WALLPAPER_PRIMARY_COLOR=$($RESOURCE_GETTER regolith.lockscreen.wallpaper.color.primary '' || :)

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

        LOCKSCREEN_WALLPAPER_SECONDARY_COLOR=$($RESOURCE_GETTER regolith.lockscreen.wallpaper.color.secondary '' || :)
        LOCKSCREEN_WALLPAPER_COLOR_SHADE_TYPE=$($RESOURCE_GETTER regolith.lockscreen.wallpaper.color.shading.type '' || :)

        if [[ -n ${LOCKSCREEN_WALLPAPER_SECONDARY_COLOR:-} ]] && [[ -n ${LOCKSCREEN_WALLPAPER_COLOR_SHADE_TYPE} ]]; then
            gsettings set org.gnome.desktop.screensaver secondary-color "${LOCKSCREEN_WALLPAPER_SECONDARY_COLOR}"
            gsettings set org.gnome.desktop.screensaver color-shading-type "${LOCKSCREEN_WALLPAPER_COLOR_SHADE_TYPE}"
        else
            gsettings set org.gnome.desktop.screensaver color-shading-type 'solid'
        fi
    fi

    # Theme the terminals. Ptyxis and foot first: their problems are
    # reported, and never fail the look. Then the GNOME Terminal profile,
    # whose script stops the look when it fails.
    LOADER_DIR=$(dirname -- "${BASH_SOURCE[0]}")
    "${LOADER_DIR}/terminal_loader.sh" || :

    if command -v gnome-terminal &>/dev/null; then # check if gnome-terminal is in ${PATH}
        UPDATE_TERM_FLAG=$($RESOURCE_GETTER gnome.terminal.update true || :) # if unspecified, default to true
        if [[ "${UPDATE_TERM_FLAG:-}" == 'true' ]]; then
            "${LOADER_DIR}/gnome_terminal_loader.sh"
        fi
    fi
}
