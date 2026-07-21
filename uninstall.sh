#!/usr/bin/env bash
#
# Removes firestorm-kde-im-alert: stops any running monitor/wrapper
# processes started by this project, restores any launcher this project
# modified, and removes only the files this project created.
#
# Usage:
#   ./uninstall.sh [--force]
#
# --force restores/removes a launcher even if it was hand-edited after
# installation (see check_desktop_file_unmodified below). Without --force,
# a hand-edited launcher is left untouched and reported.
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
# shellcheck source=lib/desktop-entry.sh
source "$SCRIPT_DIR/lib/desktop-entry.sh"

BIN_DIR="$HOME/.local/bin"
CONFIG_DIR="$HOME/.config/firestorm-kde-im-alert"
APPS_DIR="$HOME/.local/share/applications"
WRAPPER_PATH="$BIN_DIR/firestorm-with-im-alert"
MONITOR_PATH="$BIN_DIR/firestorm-im-alert"
LIB_PATH="$BIN_DIR/firestorm-kde-im-alert-lib.sh"

force=0
REMOVED=()
RESTORED=()
SKIPPED=()

trap 'printf "uninstall.sh failed (line %s). Re-run it; uninstall is safe to repeat.\n" "$LINENO" >&2' ERR

usage() {
    cat <<'EOF'
Usage: uninstall.sh [--force]

  --force   Restore/remove a launcher even if it was edited by hand after
            installation. Without --force, such a launcher is left as-is
            and reported.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --force)
            force=1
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

# Stops only processes running the exact installed script paths for this
# project, never a generic "firestorm" pattern and never the real
# Firestorm viewer process.
stop_project_processes() {
    local path pids pid
    for path in "$WRAPPER_PATH" "$MONITOR_PATH"; do
        # Match the exact installed path anywhere in the command line. The
        # kernel invokes scripts as "bash /path/to/script" via the
        # #!/usr/bin/env bash shebang, so the path never appears as argv[0]
        # and cannot be anchored with "^". This only ever matches processes
        # running this project's own scripts, never the real Firestorm
        # binary or an unrelated program.
        pids="$(pgrep -f -- "$path" 2>/dev/null || true)"
        [[ -n "$pids" ]] || continue
        for pid in $pids; do
            kill "$pid" 2>/dev/null || true
        done
        for pid in $pids; do
            wait "$pid" 2>/dev/null || true
        done
        printf 'Stopped running process: %s\n' "$path"
    done
}

remove_file_if_present() {
    local path="$1" label="${2:-$1}"
    if [[ -e "$path" ]]; then
        rm -f -- "$path"
        REMOVED+=("$label")
    fi
}

# Reconstructs what the currently-installed launcher should look like
# (backup content, with only Exec= repointed at the wrapper) and compares
# it against the real file. If they differ, the user edited the launcher
# by hand after installation.
launcher_is_unmodified_since_install() {
    local target="$1" backup="$2"
    local expected exec_value

    expected="$(mktemp)"
    cp -p -- "$backup" "$expected"

    exec_value="$(desktop_entry_get_value "$backup" Exec)"
    desktop_entry_split_exec "$exec_value"
    desktop_entry_set_exec "$expected" "$WRAPPER_PATH" "$EXEC_TAIL"

    if diff -q "$expected" "$target" >/dev/null 2>&1; then
        rm -f "$expected"
        return 0
    else
        rm -f "$expected"
        return 1
    fi
}

restore_desktop_file() {
    local target="$1"
    local backup="$target.before-im-alert"
    local current_head
    current_head="$(desktop_entry_exec_head "$target")"

    if [[ "$current_head" != "$WRAPPER_PATH" ]]; then
        # Not currently pointed at our wrapper: nothing for us to undo.
        return 0
    fi

    if [[ -e "$backup" ]]; then
        if ! (( force )) && ! launcher_is_unmodified_since_install "$target" "$backup"; then
            printf 'Launcher was edited by hand after installation, leaving it as-is: %s\nRe-run with --force to restore it from backup anyway (this discards the hand edits).\n' \
                "$target" >&2
            SKIPPED+=("$target (edited after install)")
            return 0
        fi
        mv -f -- "$backup" "$target"
        RESTORED+=("$target (restored from backup)")
    else
        # We created this launcher from scratch (no prior user file
        # existed); removing it reveals the original system launcher again.
        rm -f -- "$target"
        REMOVED+=("$target (had no prior user launcher to restore)")
    fi
}

restore_desktop_files() {
    local f
    [[ -d "$APPS_DIR" ]] || return 0
    while IFS= read -r -d '' f; do
        restore_desktop_file "$f"
    done < <(find "$APPS_DIR" -maxdepth 1 -type f -name '*.desktop' -print0 2>/dev/null)
}

refresh_desktop_database() {
    if command -v kbuildsycoca6 >/dev/null 2>&1; then
        kbuildsycoca6 --noincremental >/dev/null 2>&1 || true
    fi
}

main() {
    stop_project_processes
    restore_desktop_files

    remove_file_if_present "$MONITOR_PATH"
    remove_file_if_present "$WRAPPER_PATH"
    remove_file_if_present "$LIB_PATH"

    if [[ -d "$CONFIG_DIR" ]]; then
        rm -rf -- "$CONFIG_DIR"
        REMOVED+=("$CONFIG_DIR")
    fi

    refresh_desktop_database

    printf '\nUninstall complete.\n'
    if [[ "${#RESTORED[@]}" -gt 0 ]]; then
        printf 'Restored:\n'
        printf '  %s\n' "${RESTORED[@]}"
    fi
    if [[ "${#REMOVED[@]}" -gt 0 ]]; then
        printf 'Removed:\n'
        printf '  %s\n' "${REMOVED[@]}"
    fi
    if [[ "${#SKIPPED[@]}" -gt 0 ]]; then
        printf 'Left untouched:\n'
        printf '  %s\n' "${SKIPPED[@]}"
    fi
    if [[ "${#RESTORED[@]}" -eq 0 && "${#REMOVED[@]}" -eq 0 && "${#SKIPPED[@]}" -eq 0 ]]; then
        printf 'Nothing to do (already uninstalled).\n'
    fi

    printf '\nFirestorm itself, its logs, and wmctrl/xprop/inotify-tools were not touched.\n'
}

main
