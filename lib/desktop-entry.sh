#!/usr/bin/env bash
# Minimal, safe .desktop file helpers.
#
# These functions only ever read or rewrite specific known lines. They
# never source, eval, or execute the file's Exec= value -- it is treated as
# text to parse and rewrite, never as a shell command line.

# Prints the raw value of "key=" from the [Desktop Entry] group only, so
# that [Desktop Action ...] sub-groups are never touched.
desktop_entry_get_value() {
    local file="$1" key="$2"
    awk -v key="$key" '
        /^\[/ {
            in_de = ($0 == "[Desktop Entry]")
            next
        }
        in_de && index($0, key "=") == 1 {
            print substr($0, length(key) + 2)
            exit
        }
    ' "$file"
}

# Splits a Desktop Entry Exec value into a head (the command) and a tail
# (everything after it: arguments and field codes such as %f or %U),
# honoring double-quoted commands per the Desktop Entry Specification.
# Sets the globals EXEC_HEAD and EXEC_TAIL.
desktop_entry_split_exec() {
    local value="$1"
    local i=0 len=${#value} char head=""

    EXEC_HEAD=""
    EXEC_TAIL=""

    if [[ "$value" == \"* ]]; then
        i=1
        while (( i < len )); do
            char="${value:i:1}"
            if [[ "$char" == '\' && $((i + 1)) -lt $len ]]; then
                head+="${value:i+1:1}"
                (( i += 2 ))
                continue
            fi
            if [[ "$char" == '"' ]]; then
                (( i++ ))
                break
            fi
            head+="$char"
            (( i++ ))
        done
        EXEC_HEAD="$head"
        EXEC_TAIL="${value:i}"
        EXEC_TAIL="${EXEC_TAIL# }"
    else
        EXEC_HEAD="${value%% *}"
        if [[ "$value" == *" "* ]]; then
            EXEC_TAIL="${value#* }"
        else
            EXEC_TAIL=""
        fi
    fi
}

desktop_entry_exec_head() {
    local file="$1" value
    value="$(desktop_entry_get_value "$file" Exec)"
    desktop_entry_split_exec "$value"
    printf '%s' "$EXEC_HEAD"
}

# Quotes a single Exec token per the Desktop Entry Specification, only when
# needed (i.e. the token contains whitespace or a character reserved by the
# quoting syntax). This keeps output identical to the original file for the
# common case of a plain path with no spaces.
desktop_entry_quote_exec_token() {
    local token="$1"
    if [[ "$token" == *[$' \t"\\`$']* ]]; then
        token="${token//\\/\\\\}"
        token="${token//\`/\\\`}"
        token="${token//\$/\\\$}"
        token="${token//\"/\\\"}"
        printf '"%s"' "$token"
    else
        printf '%s' "$token"
    fi
}

# Rewrites only the Exec= line inside [Desktop Entry], preserving every
# other line (Name, Icon, Categories, StartupWMClass, Terminal, other
# groups, ...) byte-for-byte, and preserving the tail (arguments / field
# codes) that followed the previous command.
desktop_entry_set_exec() {
    local file="$1" new_head="$2" new_tail="$3"
    local quoted new_value tmp line in_de=0 replaced=0

    quoted="$(desktop_entry_quote_exec_token "$new_head")"
    if [[ -n "$new_tail" ]]; then
        new_value="$quoted $new_tail"
    else
        new_value="$quoted"
    fi

    tmp="$(mktemp "${file}.XXXXXX")"

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == \[*\] ]]; then
            in_de=0
            [[ "$line" == "[Desktop Entry]" ]] && in_de=1
        fi

        if (( in_de )) && [[ "$line" == Exec=* ]]; then
            printf 'Exec=%s\n' "$new_value" >>"$tmp"
            replaced=1
        else
            printf '%s\n' "$line" >>"$tmp"
        fi
    done <"$file"

    if (( ! replaced )); then
        rm -f "$tmp"
        printf 'No Exec= line found in the [Desktop Entry] group: %s\n' "$file" >&2
        return 1
    fi

    chmod --reference="$file" "$tmp" 2>/dev/null || chmod 644 "$tmp"
    mv "$tmp" "$file"
}

# Heuristic match used only for autodetecting candidate launchers. Never
# executes the file; only compares text fields against known Firestorm
# markers.
desktop_entry_looks_like_firestorm() {
    local file="$1" firestorm_bin="$2"
    local base name exec_head

    base="$(basename -- "$file")"
    if [[ "${base,,}" == *firestorm* ]]; then
        return 0
    fi

    name="$(desktop_entry_get_value "$file" Name)"
    if [[ "${name,,}" == *firestorm* ]]; then
        return 0
    fi

    exec_head="$(desktop_entry_exec_head "$file")"
    if [[ -n "$firestorm_bin" && "$exec_head" == "$firestorm_bin" ]]; then
        return 0
    fi
    if [[ "${exec_head,,}" == *firestorm* ]]; then
        return 0
    fi

    return 1
}

# Backup/system-generated files that must never be treated as an active
# launcher during autodetection.
desktop_entry_is_backup_name() {
    local base
    base="$(basename -- "$1")"
    case "$base" in
        *.bak | *.backup | *.before-im-alert)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}
