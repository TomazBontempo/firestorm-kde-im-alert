#!/usr/bin/env bash
#
# Installs firestorm-kde-im-alert: a small monitor + launcher wrapper that
# makes KDE Plasma highlight the Firestorm Viewer taskbar icon when a new
# individual IM arrives while Firestorm is in the background.
#
# Usage:
#   ./install.sh --firestorm-bin "/path/to/firestorm" --log-dir "/path/to/logs/avatar"
#   ./install.sh --firestorm-bin "/path/to/firestorm" --log-dir "/path/to/logs/avatar" \
#       --desktop-file "/path/to/firestorm-viewer.desktop"
#
# See README.md for full documentation.
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
# shellcheck source=lib/desktop-entry.sh
source "$SCRIPT_DIR/lib/desktop-entry.sh"

BIN_DIR="$HOME/.local/bin"
CONFIG_DIR="$HOME/.config/firestorm-kde-im-alert"
CONFIG_FILE="$CONFIG_DIR/config"
APPS_DIR="$HOME/.local/share/applications"
WRAPPER_PATH="$BIN_DIR/firestorm-with-im-alert"

CREATED_FILES=()

trap 'printf "install.sh failed (line %s). Nothing after that point was applied.\n" "$LINENO" >&2' ERR

usage() {
    cat <<'EOF'
Usage: install.sh --firestorm-bin PATH --log-dir PATH [--desktop-file PATH]

  --firestorm-bin PATH   Path to the real Firestorm launcher executable.
  --log-dir PATH         Path to this avatar's Firestorm log directory
                          (the one containing per-conversation .txt files).
  --desktop-file PATH    Optional: path to the Firestorm .desktop launcher
                          to wrap. If omitted, install.sh searches
                          ~/.local/share/applications first, then the
                          system application directories, and asks you to
                          pass --desktop-file if the result is ambiguous.
EOF
}

firestorm_bin=""
log_dir=""
desktop_file=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --firestorm-bin)
            [[ $# -ge 2 ]] || { printf -- '--firestorm-bin requires a value\n' >&2; exit 1; }
            firestorm_bin="$2"
            shift 2
            ;;
        --firestorm-bin=*)
            firestorm_bin="${1#*=}"
            shift
            ;;
        --log-dir)
            [[ $# -ge 2 ]] || { printf -- '--log-dir requires a value\n' >&2; exit 1; }
            log_dir="$2"
            shift 2
            ;;
        --log-dir=*)
            log_dir="${1#*=}"
            shift
            ;;
        --desktop-file)
            [[ $# -ge 2 ]] || { printf -- '--desktop-file requires a value\n' >&2; exit 1; }
            desktop_file="$2"
            shift 2
            ;;
        --desktop-file=*)
            desktop_file="${1#*=}"
            shift
            ;;
        -h | --help)
            usage
            exit 0
            ;;
        *)
            printf 'Unknown argument: %s\n' "$1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [[ -z "$firestorm_bin" ]]; then
    printf 'error: --firestorm-bin is required\n' >&2
    usage >&2
    exit 1
fi

check_dependencies() {
    local cmd
    for cmd in wmctrl xprop inotifywait; do
        command -v "$cmd" >/dev/null 2>&1 || {
            printf 'Missing required command: %s\nInstall it with your distribution package manager (package name varies by distro) and re-run install.sh.\n' \
                "$cmd" >&2
            exit 1
        }
    done
}

validate_firestorm_bin() {
    local path="$1"
    if [[ ! -e "$path" ]]; then
        printf 'Firestorm executable not found: %s\nCheck the path passed to --firestorm-bin.\n' "$path" >&2
        exit 1
    fi
    if [[ ! -f "$path" || ! -x "$path" ]]; then
        printf 'Firestorm executable is not a regular executable file: %s\nCheck the path passed to --firestorm-bin.\n' "$path" >&2
        exit 1
    fi
}

# Soft heuristic: a Firestorm avatar log directory holds per-conversation
# .txt files and/or conversation.log. Do not require any specific avatar
# name -- a brand new install may legitimately have an empty directory.
looks_like_firestorm_log_dir() {
    local dir="$1"
    [[ -e "$dir/conversation.log" ]] && return 0
    find "$dir" -maxdepth 1 -name '*.txt' -print -quit 2>/dev/null | grep -q .
}

resolve_log_dir() {
    if [[ -n "$log_dir" ]]; then
        if [[ ! -d "$log_dir" ]]; then
            printf 'Log directory not found: %s\nCheck the path passed to --log-dir.\n' "$log_dir" >&2
            exit 1
        fi
        if ! looks_like_firestorm_log_dir "$log_dir"; then
            printf 'Warning: %s does not look like a Firestorm log directory yet (no .txt or conversation.log found). Continuing anyway.\n' \
                "$log_dir" >&2
        fi
        LOG_DIR_RESOLVED="$log_dir"
        return 0
    fi

    local base_dir="$1" candidates=() cand
    if [[ -d "$base_dir/logs" ]]; then
        while IFS= read -r -d '' cand; do
            looks_like_firestorm_log_dir "$cand" && candidates+=("$cand")
        done < <(find "$base_dir/logs" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null)
    fi

    case "${#candidates[@]}" in
        1)
            LOG_DIR_RESOLVED="${candidates[0]}"
            printf 'Auto-detected log directory: %s\n' "$LOG_DIR_RESOLVED"
            ;;
        0)
            printf 'Could not auto-detect the Firestorm log directory under %s/logs.\nPass it explicitly: --log-dir "/path/to/logs/<avatar>"\n' \
                "$base_dir" >&2
            exit 1
            ;;
        *)
            printf 'Multiple candidate log directories found; re-run with --log-dir to choose one:\n' >&2
            printf '  %s\n' "${candidates[@]}" >&2
            exit 1
            ;;
    esac
}

find_desktop_candidates() {
    local dir="$1" fbin="$2" f
    [[ -d "$dir" ]] || return 0
    while IFS= read -r -d '' f; do
        desktop_entry_is_backup_name "$f" && continue
        desktop_entry_looks_like_firestorm "$f" "$fbin" && printf '%s\0' "$f"
    done < <(find "$dir" -maxdepth 1 -type f -name '*.desktop' -print0 2>/dev/null)
}

resolve_desktop_file() {
    if [[ -n "$desktop_file" ]]; then
        if [[ ! -f "$desktop_file" ]]; then
            printf 'Desktop file not found: %s\nCheck the path passed to --desktop-file.\n' "$desktop_file" >&2
            exit 1
        fi
        if ! grep -q '^\[Desktop Entry\]' "$desktop_file"; then
            printf 'Not a valid .desktop file (missing [Desktop Entry]): %s\n' "$desktop_file" >&2
            exit 1
        fi
        if [[ -z "$(desktop_entry_get_value "$desktop_file" Exec)" ]]; then
            printf 'Desktop file has no Exec= line: %s\n' "$desktop_file" >&2
            exit 1
        fi
        DESKTOP_SOURCE="$desktop_file"
        return 0
    fi

    local user_candidates=()
    mapfile -d '' user_candidates < <(find_desktop_candidates "$APPS_DIR" "$firestorm_bin")

    case "${#user_candidates[@]}" in
        1)
            DESKTOP_SOURCE="${user_candidates[0]}"
            return 0
            ;;
        0) ;;
        *)
            printf 'Multiple candidate launchers found in %s; re-run with --desktop-file to choose one:\n' "$APPS_DIR" >&2
            printf '  %s\n' "${user_candidates[@]}" >&2
            exit 1
            ;;
    esac

    local xdg_base_dirs=() d sys_all=()
    IFS=':' read -r -a xdg_base_dirs <<<"${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
    for d in "${xdg_base_dirs[@]}"; do
        local batch=()
        mapfile -d '' batch < <(find_desktop_candidates "$d/applications" "$firestorm_bin")
        sys_all+=("${batch[@]}")
    done

    case "${#sys_all[@]}" in
        1)
            DESKTOP_SOURCE="${sys_all[0]}"
            return 0
            ;;
        0)
            printf 'Could not find a Firestorm .desktop launcher automatically.\nPass one explicitly: --desktop-file "/path/to/firestorm-viewer.desktop"\n' >&2
            exit 1
            ;;
        *)
            printf 'Multiple candidate launchers found; re-run with --desktop-file to choose one:\n' >&2
            printf '  %s\n' "${sys_all[@]}" >&2
            exit 1
            ;;
    esac
}

install_scripts() {
    mkdir -p "$BIN_DIR"
    install -m 755 "$SCRIPT_DIR/scripts/firestorm-im-alert" "$BIN_DIR/firestorm-im-alert"
    install -m 755 "$SCRIPT_DIR/scripts/firestorm-with-im-alert" "$BIN_DIR/firestorm-with-im-alert"
    install -m 644 "$SCRIPT_DIR/scripts/firestorm-kde-im-alert-lib.sh" "$BIN_DIR/firestorm-kde-im-alert-lib.sh"
    CREATED_FILES+=(
        "$BIN_DIR/firestorm-im-alert"
        "$BIN_DIR/firestorm-with-im-alert"
        "$BIN_DIR/firestorm-kde-im-alert-lib.sh"
    )
}

write_config() {
    mkdir -p "$CONFIG_DIR"
    {
        printf 'FIRESTORM_BIN=%s\n' "$firestorm_bin"
        printf 'LOG_DIR=%s\n' "$LOG_DIR_RESOLVED"
    } >"$CONFIG_FILE"
    CREATED_FILES+=("$CONFIG_FILE")
}

# Copies (or reuses) the resolved .desktop source into ~/.local/share/applications
# and points its Exec= at the wrapper, backing up any pre-existing user
# launcher exactly once. Never modifies files outside $APPS_DIR.
install_desktop_file() {
    local source_path="$1"
    local target_name target backup
    target_name="$(basename -- "$source_path")"
    target="$APPS_DIR/$target_name"
    backup="$target.before-im-alert"

    mkdir -p "$APPS_DIR"

    if [[ -f "$target" ]]; then
        local current_head
        current_head="$(desktop_entry_exec_head "$target")"

        if [[ "$current_head" == "$WRAPPER_PATH" ]]; then
            printf 'Launcher already installed: %s\n' "$target"
            DESKTOP_TARGET="$target"
            return 0
        fi

        if [[ -e "$backup" ]]; then
            printf 'Backup already exists, keeping it as-is: %s\n' "$backup" >&2
        else
            cp -p -- "$target" "$backup"
            CREATED_FILES+=("$backup (backup of the previous launcher)")
        fi

        if [[ "$source_path" != "$target" ]]; then
            cp -p -- "$source_path" "$target"
        fi
    else
        cp -p -- "$source_path" "$target"
    fi

    local exec_value
    exec_value="$(desktop_entry_get_value "$target" Exec)"
    desktop_entry_split_exec "$exec_value"

    desktop_entry_set_exec "$target" "$WRAPPER_PATH" "$EXEC_TAIL"
    CREATED_FILES+=("$target (Exec= now points at the wrapper)")
    DESKTOP_TARGET="$target"
}

refresh_desktop_database() {
    if command -v kbuildsycoca6 >/dev/null 2>&1; then
        kbuildsycoca6 --noincremental >/dev/null 2>&1 || true
    fi
}

main() {
    check_dependencies
    validate_firestorm_bin "$firestorm_bin"
    resolve_log_dir "$(dirname -- "$firestorm_bin")"
    resolve_desktop_file

    install_scripts
    write_config
    install_desktop_file "$DESKTOP_SOURCE"
    refresh_desktop_database

    printf '\nInstall complete. Files created or updated:\n'
    printf '  %s\n' "${CREATED_FILES[@]}"

    cat <<EOF

Test it:
  1. Launch Firestorm from the application launcher (or run: $WRAPPER_PATH)
  2. Move focus to another window.
  3. Send yourself an individual IM from another account/alt.
  4. The Firestorm taskbar icon should be highlighted by Plasma.

Diagnose:
  wmctrl -lx | grep -i firestorm
  xprop -root _NET_ACTIVE_WINDOW

Remove:
  $SCRIPT_DIR/uninstall.sh
EOF
}

main
