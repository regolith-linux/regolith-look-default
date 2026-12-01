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

load_look() {
    # Set GNOME interface options from Xresources values if specifed by Xresources
    GTK_THEME=$($RESOURCE_GETTER gtk.theme_name '' || :)
    if [[ -n ${GTK_THEME:-} ]]; then
        gsettings set org.gnome.desktop.interface gtk-theme "${GTK_THEME}"
    fi

    ICON_THEME=$($RESOURCE_GETTER gtk.icon_theme_name '' || :)
    if [[ -n ${ICON_THEME:-} ]]; then
        gsettings set org.gnome.desktop.interface icon-theme "${ICON_THEME}"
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

    COLOR_SCHEME=$($RESOURCE_GETTER gtk.color_scheme '' || :)
    if [[ -n ${COLOR_SCHEME:-} ]]; then
      # Ensure the color-scheme key is supported before setting its value
      INTERFACE_KEYS=$(gsettings list-keys org.gnome.desktop.interface)
      if [[ "${INTERFACE_KEYS}" =~ (^|$'\n')color-scheme($'\n'|$) ]]; then
        gsettings set org.gnome.desktop.interface color-scheme "${COLOR_SCHEME}"
      fi
    fi
    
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

    # Configure the gnome-terminal profile
    if command -v gnome-terminal &>/dev/null; then # check if gnome-terminal is in ${PATH}
        UPDATE_TERM_FLAG=$($RESOURCE_GETTER gnome.terminal.update true || :) # if unspecified, default to true
        if [[ "${UPDATE_TERM_FLAG:-}" == 'true' ]] && \
           [[ -f '/usr/share/regolith-ftue/regolith-init-term-profile' ]] ; then
            /usr/share/regolith-ftue/regolith-init-term-profile
        fi
    fi
}
