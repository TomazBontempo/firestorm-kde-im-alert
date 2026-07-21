#!/usr/bin/env bash
# Shared helpers for the firestorm-kde-im-alert runtime scripts.
#
# This file is installed by install.sh alongside the scripts that source it.
# It is project code, not user-editable configuration, so sourcing it here
# does not conflict with the rule that the *config file* itself must never
# be sourced.

FIRESTORM_IM_ALERT_CONFIG="${FIRESTORM_IM_ALERT_CONFIG:-$HOME/.config/firestorm-kde-im-alert/config}"

# Populates FIRESTORM_BIN and LOG_DIR from the config file.
#
# The config format is a restricted "KEY=value" list. Only the two known
# keys are recognized; unrecognized keys are reported and ignored. Values
# are always treated as plain text data -- this function never sources,
# evals, or otherwise executes the config file's contents.
load_firestorm_config() {
    local line key value

    FIRESTORM_BIN=""
    LOG_DIR=""

    if [[ ! -f "$FIRESTORM_IM_ALERT_CONFIG" ]]; then
        printf 'Config file not found: %s\nRun install.sh to create it.\n' \
            "$FIRESTORM_IM_ALERT_CONFIG" >&2
        return 1
    fi

    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" == \#* ]] && continue

        key="${line%%=*}"
        value="${line#*=}"

        case "$key" in
            FIRESTORM_BIN)
                FIRESTORM_BIN="$value"
                ;;
            LOG_DIR)
                LOG_DIR="$value"
                ;;
            *)
                printf 'Ignoring unknown config key %s in %s\n' \
                    "$key" "$FIRESTORM_IM_ALERT_CONFIG" >&2
                ;;
        esac
    done <"$FIRESTORM_IM_ALERT_CONFIG"

    if [[ -z "$FIRESTORM_BIN" ]]; then
        printf 'Config is missing FIRESTORM_BIN: %s\nRun install.sh again to regenerate it.\n' \
            "$FIRESTORM_IM_ALERT_CONFIG" >&2
        return 1
    fi

    if [[ -z "$LOG_DIR" ]]; then
        printf 'Config is missing LOG_DIR: %s\nRun install.sh again to regenerate it.\n' \
            "$FIRESTORM_IM_ALERT_CONFIG" >&2
        return 1
    fi

    return 0
}

require_command() {
    command -v "$1" >/dev/null 2>&1 || {
        printf 'Missing required command: %s\nInstall it with your distribution package manager and try again.\n' \
            "$1" >&2
        exit 1
    }
}
