#!/usr/bin/env bash
#
# Test suite for firestorm-kde-im-alert. Never touches the real HOME, the
# real Firestorm install, or a real X server -- every test runs against a
# throwaway HOME with stub wmctrl/xprop/inotifywait/kbuildsycoca6/Firestorm
# binaries.
set -uo pipefail

PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
FIXTURES_DIR="$PROJECT_ROOT/tests/fixtures"
SUITE_TMP="$(mktemp -d)"
SAFE_PATH_DIR="$SUITE_TMP/safebin"

PASS_COUNT=0
FAIL_COUNT=0
FAILURE_LOG=()

cleanup_suite() {
    rm -rf "$SUITE_TMP"
}
trap cleanup_suite EXIT

# ---------------------------------------------------------------------------
# PATH sandboxing: a PATH containing every real coreutils-style tool except
# wmctrl/xprop/inotifywait, so "missing dependency" tests can exclude one of
# those three while everything else (bash, awk, find, pgrep, ...) keeps
# working normally. Built once and reused by every test.
# ---------------------------------------------------------------------------
build_safe_path_dir() {
    mkdir -p "$SAFE_PATH_DIR"
    local src f base
    for src in /usr/bin /bin /usr/local/bin; do
        [[ -d "$src" ]] || continue
        for f in "$src"/*; do
            [[ -f "$f" || -L "$f" ]] || continue
            base="$(basename -- "$f")"
            case "$base" in
                wmctrl | xprop | inotifywait) continue ;;
            esac
            [[ -e "$SAFE_PATH_DIR/$base" ]] && continue
            ln -s -- "$f" "$SAFE_PATH_DIR/$base" 2>/dev/null || true
        done
    done
}

# ---------------------------------------------------------------------------
# Per-test environment
# ---------------------------------------------------------------------------
TEST_ROOT=""
STUB_BIN=""

setup_test_env() {
    TEST_ROOT="$(mktemp -d "$SUITE_TMP/test.XXXXXX")"
    STUB_BIN="$TEST_ROOT/stubbin"
    mkdir -p "$STUB_BIN"

    HOME="$TEST_ROOT/home"
    mkdir -p "$HOME"

    XDG_DATA_DIRS="$TEST_ROOT/usr-share"
    mkdir -p "$XDG_DATA_DIRS/applications"

    PATH="$STUB_BIN:$SAFE_PATH_DIR"

    export HOME XDG_DATA_DIRS PATH
    unset FIRESTORM_IM_ALERT_CONFIG

    FIRESTORM_TEST_WMCTRL_CALLS="$TEST_ROOT/wmctrl.calls"
    FIRESTORM_TEST_XPROP_CALLS="$TEST_ROOT/xprop.calls"
    FIRESTORM_TEST_INOTIFY_CALLS="$TEST_ROOT/inotify.calls"
    FIRESTORM_TEST_KBUILDSYCOCA_CALLS="$TEST_ROOT/kbuildsycoca.calls"
    FIRESTORM_TEST_INOTIFY_EVENTS="$TEST_ROOT/inotify.events"
    FIRESTORM_TEST_FAKE_CALLS="$TEST_ROOT/firestorm.calls"
    : >"$FIRESTORM_TEST_WMCTRL_CALLS"
    : >"$FIRESTORM_TEST_XPROP_CALLS"
    : >"$FIRESTORM_TEST_INOTIFY_CALLS"
    : >"$FIRESTORM_TEST_KBUILDSYCOCA_CALLS"
    : >"$FIRESTORM_TEST_INOTIFY_EVENTS"
    : >"$FIRESTORM_TEST_FAKE_CALLS"

    FIRESTORM_TEST_WMCTRL_LIST="0x01200008  0 xterm.XTerm        host Some Terminal\n0x02a00003  0 do-not-directly-run-firestorm-bin.do-not-directly-run-firestorm-bin host Firestorm-Releasex64 7.2.4.80712\n"
    FIRESTORM_TEST_XPROP_ACTIVE="0x02a00003"
    FIRESTORM_TEST_XPROP_DEMANDS="0"

    export FIRESTORM_TEST_WMCTRL_CALLS FIRESTORM_TEST_XPROP_CALLS
    export FIRESTORM_TEST_INOTIFY_CALLS FIRESTORM_TEST_KBUILDSYCOCA_CALLS
    export FIRESTORM_TEST_INOTIFY_EVENTS FIRESTORM_TEST_FAKE_CALLS
    export FIRESTORM_TEST_WMCTRL_LIST FIRESTORM_TEST_XPROP_ACTIVE FIRESTORM_TEST_XPROP_DEMANDS
}

# Installs the requested stub commands (a subset of: wmctrl xprop
# inotifywait kbuildsycoca6) into this test's PATH.
use_stubs() {
    local name
    for name in "$@"; do
        cp -- "$FIXTURES_DIR/bin/$name" "$STUB_BIN/$name"
        chmod +x "$STUB_BIN/$name"
    done
}

all_stubs() {
    use_stubs wmctrl xprop inotifywait kbuildsycoca6
}

# Creates a fake Firestorm executable at $1 (directories created as
# needed), copied from the shared test fixture.
make_fake_firestorm_bin() {
    local path="$1"
    mkdir -p -- "$(dirname -- "$path")"
    cp -- "$FIXTURES_DIR/firestorm-fake" "$path"
    chmod +x -- "$path"
}

make_log_dir() {
    local dir="$1"
    mkdir -p -- "$dir"
    printf 'fake internal metadata\n' >"$dir/conversation.log"
}

make_desktop_file() {
    local path="$1" exec_value="$2"
    mkdir -p -- "$(dirname -- "$path")"
    cat >"$path" <<EOF
[Desktop Entry]
Name=Firestorm Viewer
Comment=Client for accessing 3D virtual worlds
Exec=$exec_value
Icon=firestorm_icon.png
Terminal=false
Type=Application
Categories=Application;Internet;Network;
StartupNotify=true
StartupWMClass=do-not-directly-run-firestorm-bin
EOF
}

# ---------------------------------------------------------------------------
# Command / assertion helpers
# ---------------------------------------------------------------------------
LAST_STDOUT=""
LAST_STDERR=""
LAST_STATUS=0

run_cmd() {
    local out err
    out="$(mktemp)"
    err="$(mktemp)"
    if "$@" >"$out" 2>"$err"; then
        LAST_STATUS=0
    else
        LAST_STATUS=$?
    fi
    LAST_STDOUT="$(cat -- "$out")"
    LAST_STDERR="$(cat -- "$err")"
    rm -f -- "$out" "$err"
}

install_project() {
    run_cmd "$PROJECT_ROOT/install.sh" "$@"
}

uninstall_project() {
    run_cmd "$PROJECT_ROOT/uninstall.sh" "$@"
}

assert_eq() {
    local actual="$1" expected="$2" msg="${3:-}"
    if [[ "$actual" != "$expected" ]]; then
        printf 'assert_eq failed%s: expected [%s], got [%s]\n' \
            "${msg:+ ($msg)}" "$expected" "$actual" >&2
        return 1
    fi
}

assert_contains() {
    local haystack="$1" needle="$2" msg="${3:-}"
    if [[ "$haystack" != *"$needle"* ]]; then
        printf 'assert_contains failed%s: expected to find [%s]\n--- haystack ---\n%s\n----------------\n' \
            "${msg:+ ($msg)}" "$needle" "$haystack" >&2
        return 1
    fi
}

assert_not_contains() {
    local haystack="$1" needle="$2" msg="${3:-}"
    if [[ "$haystack" == *"$needle"* ]]; then
        printf 'assert_not_contains failed%s: did not expect to find [%s]\n' \
            "${msg:+ ($msg)}" "$needle" >&2
        return 1
    fi
}

assert_file_exists() {
    local path="$1" msg="${2:-}"
    if [[ ! -e "$path" ]]; then
        printf 'assert_file_exists failed%s: %s does not exist\n' "${msg:+ ($msg)}" "$path" >&2
        return 1
    fi
}

assert_file_missing() {
    local path="$1" msg="${2:-}"
    if [[ -e "$path" ]]; then
        printf 'assert_file_missing failed%s: %s still exists\n' "${msg:+ ($msg)}" "$path" >&2
        return 1
    fi
}

wait_for() {
    local timeout="$1" description="$2"
    shift 2
    local waited=0
    while (( waited < timeout * 10 )); do
        "$@" && return 0
        sleep 0.1
        (( waited++ ))
    done
    printf 'wait_for timed out after %ss: %s\n' "$timeout" "$description" >&2
    return 1
}

file_contains() {
    grep -q -- "$2" "$1" 2>/dev/null
}

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

test_01_bash_syntax() {
    local f
    for f in "$PROJECT_ROOT"/install.sh "$PROJECT_ROOT"/uninstall.sh \
        "$PROJECT_ROOT"/scripts/firestorm-im-alert "$PROJECT_ROOT"/scripts/firestorm-with-im-alert \
        "$PROJECT_ROOT"/scripts/firestorm-kde-im-alert-lib.sh "$PROJECT_ROOT"/lib/desktop-entry.sh \
        "$PROJECT_ROOT"/tests/fixtures/bin/wmctrl "$PROJECT_ROOT"/tests/fixtures/bin/xprop \
        "$PROJECT_ROOT"/tests/fixtures/bin/inotifywait "$PROJECT_ROOT"/tests/fixtures/bin/kbuildsycoca6 \
        "$PROJECT_ROOT"/tests/fixtures/firestorm-fake; do
        bash -n "$f" || { printf 'bash -n failed for %s\n' "$f" >&2; return 1; }
    done
}

test_02_fresh_install() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" \
        "$TEST_ROOT/opt/firestorm/firestorm"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "install should succeed: $LAST_STDERR" || return 1

    assert_file_exists "$HOME/.local/bin/firestorm-im-alert" || return 1
    assert_file_exists "$HOME/.local/bin/firestorm-with-im-alert" || return 1
    assert_file_exists "$HOME/.local/bin/firestorm-kde-im-alert-lib.sh" || return 1
    assert_file_exists "$HOME/.config/firestorm-kde-im-alert/config" || return 1
    assert_file_exists "$HOME/.local/share/applications/firestorm-viewer.desktop" || return 1

    file_contains "$HOME/.config/firestorm-kde-im-alert/config" "FIRESTORM_BIN=$TEST_ROOT/opt/firestorm/firestorm" \
        || { printf 'config missing FIRESTORM_BIN\n' >&2; return 1; }
    file_contains "$HOME/.local/share/applications/firestorm-viewer.desktop" \
        "Exec=$HOME/.local/bin/firestorm-with-im-alert" \
        || { printf 'desktop Exec not rewritten\n' >&2; return 1; }
}

test_03_idempotent_reinstall() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" \
        "$TEST_ROOT/opt/firestorm/firestorm"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "first install" || return 1

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "second install: $LAST_STDERR" || return 1

    assert_contains "$LAST_STDOUT" "already installed" "second install should be a no-op for the launcher" || return 1
    assert_file_missing "$HOME/.local/share/applications/firestorm-viewer.desktop.before-im-alert" \
        "reinstalling a system-sourced launcher should not create a backup" || return 1
}

test_04_backup_created_on_existing_launcher() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$HOME/.local/share/applications/firestorm-viewer.desktop" \
        "$TEST_ROOT/opt/firestorm/firestorm"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "install: $LAST_STDERR" || return 1

    assert_file_exists "$HOME/.local/share/applications/firestorm-viewer.desktop.before-im-alert" || return 1
    file_contains "$HOME/.local/share/applications/firestorm-viewer.desktop.before-im-alert" \
        "Exec=$TEST_ROOT/opt/firestorm/firestorm" \
        || { printf 'backup does not contain the original Exec=\n' >&2; return 1; }
}

test_05_uninstall_restores_backup() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$HOME/.local/share/applications/firestorm-viewer.desktop" \
        "$TEST_ROOT/opt/firestorm/firestorm"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "install" || return 1

    uninstall_project
    assert_eq "$LAST_STATUS" 0 "uninstall: $LAST_STDERR" || return 1

    file_contains "$HOME/.local/share/applications/firestorm-viewer.desktop" \
        "Exec=$TEST_ROOT/opt/firestorm/firestorm" \
        || { printf 'launcher was not restored to the original Exec=\n' >&2; return 1; }
    assert_file_missing "$HOME/.local/share/applications/firestorm-viewer.desktop.before-im-alert" \
        "backup should be consumed by restore" || return 1
    assert_file_missing "$HOME/.local/bin/firestorm-im-alert" || return 1
    assert_file_missing "$HOME/.local/bin/firestorm-with-im-alert" || return 1
    assert_file_missing "$HOME/.config/firestorm-kde-im-alert" || return 1
}

test_06_paths_with_spaces() {
    all_stubs
    local base="$TEST_ROOT/Fire Storm App"
    make_fake_firestorm_bin "$base/firestorm"
    make_log_dir "$base/logs/My Avatar Name"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" "$base/firestorm"

    install_project --firestorm-bin "$base/firestorm" --log-dir "$base/logs/My Avatar Name"
    assert_eq "$LAST_STATUS" 0 "install: $LAST_STDERR" || return 1

    file_contains "$HOME/.config/firestorm-kde-im-alert/config" "FIRESTORM_BIN=$base/firestorm" \
        || { printf 'config missing spaced FIRESTORM_BIN\n' >&2; return 1; }
    file_contains "$HOME/.config/firestorm-kde-im-alert/config" "LOG_DIR=$base/logs/My Avatar Name" \
        || { printf 'config missing spaced LOG_DIR\n' >&2; return 1; }

    FIRESTORM_TEST_FAKE_EXIT_CODE=7 "$HOME/.local/bin/firestorm-with-im-alert" "hello world" "--flag"
    local status=$?
    assert_eq "$status" 7 "wrapper should preserve the fake binary's exit code" || return 1

    grep -q '^ARGC=2$' "$FIRESTORM_TEST_FAKE_CALLS" || { printf 'expected 2 forwarded args\n' >&2; return 1; }
    grep -q '^ARG=hello world$' "$FIRESTORM_TEST_FAKE_CALLS" || { printf 'space-containing arg not preserved\n' >&2; return 1; }
    grep -q '^ARG=--flag$' "$FIRESTORM_TEST_FAKE_CALLS" || { printf 'flag arg not preserved\n' >&2; return 1; }
}

test_07_missing_wmctrl() {
    use_stubs xprop inotifywait kbuildsycoca6
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    [[ "$LAST_STATUS" -ne 0 ]] || { printf 'install should fail without wmctrl\n' >&2; return 1; }
    assert_contains "$LAST_STDERR" "wmctrl" || return 1
}

test_08_missing_xprop() {
    use_stubs wmctrl inotifywait kbuildsycoca6
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    [[ "$LAST_STATUS" -ne 0 ]] || { printf 'install should fail without xprop\n' >&2; return 1; }
    assert_contains "$LAST_STDERR" "xprop" || return 1
}

test_09_missing_inotifywait() {
    use_stubs wmctrl xprop kbuildsycoca6
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    [[ "$LAST_STATUS" -ne 0 ]] || { printf 'install should fail without inotifywait\n' >&2; return 1; }
    assert_contains "$LAST_STDERR" "inotifywait" || return 1
}

test_10_missing_firestorm_bin() {
    all_stubs
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/does-not-exist" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    [[ "$LAST_STATUS" -ne 0 ]] || { printf 'install should fail for missing firestorm bin\n' >&2; return 1; }
    assert_contains "$LAST_STDERR" "not found" || return 1
}

test_11_missing_log_dir() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/does-not-exist"
    [[ "$LAST_STATUS" -ne 0 ]] || { printf 'install should fail for missing log dir\n' >&2; return 1; }
    assert_contains "$LAST_STDERR" "Log directory not found" || return 1
}

test_12_missing_desktop_file() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one" \
        --desktop-file "$TEST_ROOT/does-not-exist.desktop"
    [[ "$LAST_STATUS" -ne 0 ]] || { printf 'install should fail for missing desktop file\n' >&2; return 1; }
    assert_contains "$LAST_STDERR" "Desktop file not found" || return 1
}

test_13_multiple_launchers_ambiguous() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" "$TEST_ROOT/opt/firestorm/firestorm"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer-alt.desktop" "$TEST_ROOT/opt/firestorm/firestorm"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    [[ "$LAST_STATUS" -ne 0 ]] || { printf 'install should refuse to pick between multiple launchers\n' >&2; return 1; }
    assert_contains "$LAST_STDERR" "Multiple candidate launchers" || return 1
}

test_14_multiple_log_dirs_ambiguous() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_two"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" "$TEST_ROOT/opt/firestorm/firestorm"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm"
    [[ "$LAST_STATUS" -ne 0 ]] || { printf 'install should refuse to pick between multiple avatar log dirs\n' >&2; return 1; }
    assert_contains "$LAST_STDERR" "Multiple candidate log directories" || return 1
}

test_15_wrapper_preserves_arguments() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" "$TEST_ROOT/opt/firestorm/firestorm"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "install" || return 1

    "$HOME/.local/bin/firestorm-with-im-alert" --url "secondlife://Region/1/2/3" -set foo bar
    grep -q '^ARGC=5$' "$FIRESTORM_TEST_FAKE_CALLS" || { printf 'expected 5 forwarded args\n' >&2; return 1; }
    grep -q '^ARG=--url$' "$FIRESTORM_TEST_FAKE_CALLS" || return 1
    grep -q '^ARG=secondlife://Region/1/2/3$' "$FIRESTORM_TEST_FAKE_CALLS" || return 1
}

test_16_desktop_field_codes_preserved() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" "$TEST_ROOT/opt/firestorm/firestorm %f"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "install: $LAST_STDERR" || return 1

    file_contains "$HOME/.local/share/applications/firestorm-viewer.desktop" \
        "Exec=$HOME/.local/bin/firestorm-with-im-alert %f" \
        || { printf 'field code %%f was not preserved after the rewritten Exec=\n' >&2; return 1; }

    file_contains "$HOME/.local/share/applications/firestorm-viewer.desktop" '^Name=Firestorm Viewer$' || return 1
    file_contains "$HOME/.local/share/applications/firestorm-viewer.desktop" '^Icon=firestorm_icon.png$' || return 1
    file_contains "$HOME/.local/share/applications/firestorm-viewer.desktop" '^Categories=Application;Internet;Network;$' || return 1
    file_contains "$HOME/.local/share/applications/firestorm-viewer.desktop" '^StartupWMClass=do-not-directly-run-firestorm-bin$' || return 1
    file_contains "$HOME/.local/share/applications/firestorm-viewer.desktop" '^Terminal=false$' || return 1
}

test_17_system_launcher_copied_to_user() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" "$TEST_ROOT/opt/firestorm/firestorm"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "install: $LAST_STDERR" || return 1

    assert_file_exists "$HOME/.local/share/applications/firestorm-viewer.desktop" \
        "system launcher should be copied into the user directory" || return 1
    file_contains "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" "Exec=$TEST_ROOT/opt/firestorm/firestorm" \
        || { printf 'the system launcher itself must never be modified\n' >&2; return 1; }
}

test_18_existing_user_launcher_reused() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$HOME/.local/share/applications/firestorm-viewer.desktop" "$TEST_ROOT/opt/firestorm/firestorm"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "install: $LAST_STDERR" || return 1

    file_contains "$HOME/.local/share/applications/firestorm-viewer.desktop" \
        "Exec=$HOME/.local/bin/firestorm-with-im-alert" || return 1
}

start_monitor() {
    "$HOME/.local/bin/firestorm-im-alert" &
    MONITOR_PID=$!
}

stop_monitor() {
    kill "$MONITOR_PID" 2>/dev/null || true
    wait "$MONITOR_PID" 2>/dev/null || true
}

emit_close_write() {
    printf '%s\n' "$1" >>"$FIRESTORM_TEST_INOTIFY_EVENTS"
}

# Waits for the inotifywait stub to be running and gives its background
# "tail -F" a brief moment to attach, avoiding a startup race with the
# first emit_close_write.
wait_for_inotify_ready() {
    wait_for 2 "inotifywait stub started" file_contains "$FIRESTORM_TEST_INOTIFY_CALLS" "close_write" || return 1
    sleep 0.3
}

test_19_monitor_filters_files() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" "$TEST_ROOT/opt/firestorm/firestorm"
    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "install" || return 1

    FIRESTORM_TEST_XPROP_ACTIVE="0x01200008" # some other window is focused
    export FIRESTORM_TEST_XPROP_ACTIVE

    start_monitor
    wait_for_inotify_ready || { stop_monitor; return 1; }

    emit_close_write "chat.txt"
    emit_close_write "conversation.log"
    emit_close_write "Some Group (group).txt"
    sleep 0.5
    if [[ -s "$FIRESTORM_TEST_WMCTRL_CALLS" ]]; then
        printf 'ignored files should never trigger a wmctrl call\n' >&2
        stop_monitor
        return 1
    fi

    emit_close_write "Some Resident.txt"
    wait_for 2 "wmctrl demands_attention call" file_contains "$FIRESTORM_TEST_WMCTRL_CALLS" "demands_attention" || {
        stop_monitor
        return 1
    }

    stop_monitor
}

test_20_never_reads_file_content() {
    local script="$PROJECT_ROOT/scripts/firestorm-im-alert"
    if grep -qE '(^|[^A-Za-z0-9_])(cat|tail|sed|less|more)([^A-Za-z0-9_]|$)' "$script"; then
        printf 'monitor script references a content-reading command\n' >&2
        return 1
    fi
    if grep -qE '<\s*"\$LOG_DIR' "$script"; then
        printf 'monitor script appears to read from a file under LOG_DIR\n' >&2
        return 1
    fi
}

test_21_focused_no_alert() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" "$TEST_ROOT/opt/firestorm/firestorm"
    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "install" || return 1

    FIRESTORM_TEST_XPROP_ACTIVE="0x02a00003" # Firestorm's own window id
    export FIRESTORM_TEST_XPROP_ACTIVE

    start_monitor
    wait_for_inotify_ready || { stop_monitor; return 1; }

    emit_close_write "Some Resident.txt"
    sleep 0.5
    if grep -q "demands_attention" "$FIRESTORM_TEST_WMCTRL_CALLS"; then
        printf 'should not alert while Firestorm already has focus\n' >&2
        stop_monitor
        return 1
    fi

    stop_monitor
}

test_22_unfocused_triggers_alert() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" "$TEST_ROOT/opt/firestorm/firestorm"
    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "install" || return 1

    FIRESTORM_TEST_XPROP_ACTIVE="0x01200008"
    export FIRESTORM_TEST_XPROP_ACTIVE

    start_monitor
    wait_for_inotify_ready || { stop_monitor; return 1; }

    emit_close_write "Some Resident.txt"
    wait_for 2 "wmctrl demands_attention call" file_contains "$FIRESTORM_TEST_WMCTRL_CALLS" "demands_attention" || {
        stop_monitor
        return 1
    }
    grep -q -- "-i -r 0x02a00003 -b add,demands_attention" "$FIRESTORM_TEST_WMCTRL_CALLS" \
        || { printf 'wmctrl was not called with the expected window id\n' >&2; stop_monitor; return 1; }

    stop_monitor
}

test_23_window_id_normalization() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" "$TEST_ROOT/opt/firestorm/firestorm"
    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "install" || return 1

    # Firestorm's window id has leading zeros (0x02a00003); report the
    # active window as the same id WITHOUT leading zeros. Firestorm must
    # still be recognized as focused, so no alert should fire.
    FIRESTORM_TEST_XPROP_ACTIVE="0x2a00003"
    export FIRESTORM_TEST_XPROP_ACTIVE

    start_monitor
    wait_for_inotify_ready || { stop_monitor; return 1; }

    emit_close_write "Some Resident.txt"
    sleep 0.5
    if grep -q "demands_attention" "$FIRESTORM_TEST_WMCTRL_CALLS"; then
        printf 'ids differing only in leading zeros should be treated as the same window\n' >&2
        stop_monitor
        return 1
    fi

    stop_monitor
}

test_24_monitor_stops_with_wrapper() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" "$TEST_ROOT/opt/firestorm/firestorm"
    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "install" || return 1

    FIRESTORM_TEST_FAKE_SLEEP=0.5
    export FIRESTORM_TEST_FAKE_SLEEP

    "$HOME/.local/bin/firestorm-with-im-alert" &
    local wrapper_pid=$!

    wait_for 2 "monitor's inotifywait stub started" file_contains "$FIRESTORM_TEST_INOTIFY_CALLS" "close_write" || {
        kill "$wrapper_pid" 2>/dev/null || true
        return 1
    }

    wait "$wrapper_pid"

    sleep 0.3
    if pgrep -f -- "$HOME/.local/bin/firestorm-im-alert" >/dev/null 2>&1; then
        printf 'monitor process is still running after the wrapper exited\n' >&2
        return 1
    fi
}

test_25_no_orphan_processes() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" "$TEST_ROOT/opt/firestorm/firestorm"
    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "install" || return 1

    FIRESTORM_TEST_FAKE_SLEEP=0.3
    export FIRESTORM_TEST_FAKE_SLEEP

    "$HOME/.local/bin/firestorm-with-im-alert" &
    local wrapper_pid=$!
    wait_for 2 "monitor's inotifywait stub started" file_contains "$FIRESTORM_TEST_INOTIFY_CALLS" "close_write" || {
        kill "$wrapper_pid" 2>/dev/null || true
        return 1
    }
    wait "$wrapper_pid"
    sleep 0.3

    if pgrep -f -- "$STUB_BIN/inotifywait" >/dev/null 2>&1; then
        printf 'inotifywait stub was left running (orphan)\n' >&2
        return 1
    fi
    if pgrep -f -- "$HOME/.local/bin/firestorm-im-alert" >/dev/null 2>&1; then
        printf 'monitor was left running (orphan)\n' >&2
        return 1
    fi
}

test_26_uninstall_idempotent() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" "$TEST_ROOT/opt/firestorm/firestorm"
    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "install" || return 1

    uninstall_project
    assert_eq "$LAST_STATUS" 0 "first uninstall: $LAST_STDERR" || return 1

    uninstall_project
    assert_eq "$LAST_STATUS" 0 "second uninstall: $LAST_STDERR" || return 1
    assert_contains "$LAST_STDOUT" "Nothing to do" "second uninstall should report nothing left to do" || return 1
}

test_27_desktop_file_user_modified_after_install() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$HOME/.local/share/applications/firestorm-viewer.desktop" "$TEST_ROOT/opt/firestorm/firestorm"
    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "install" || return 1

    # Simulate the user hand-editing the launcher's Icon after installation.
    sed -i 's/^Icon=.*/Icon=my-custom-icon.png/' "$HOME/.local/share/applications/firestorm-viewer.desktop"

    uninstall_project
    assert_eq "$LAST_STATUS" 0 "uninstall: $LAST_STDERR" || return 1

    assert_contains "$LAST_STDERR" "edited by hand" "uninstall should warn about the hand edit" || return 1
    file_contains "$HOME/.local/share/applications/firestorm-viewer.desktop" "Icon=my-custom-icon.png" \
        || { printf 'hand-edited launcher should be left untouched without --force\n' >&2; return 1; }

    uninstall_project --force
    assert_eq "$LAST_STATUS" 0 "forced uninstall: $LAST_STDERR" || return 1
    file_contains "$HOME/.local/share/applications/firestorm-viewer.desktop" "Exec=$TEST_ROOT/opt/firestorm/firestorm" \
        || { printf '--force should restore from backup\n' >&2; return 1; }
}

test_28_foreign_files_untouched() {
    all_stubs
    make_fake_firestorm_bin "$TEST_ROOT/opt/firestorm/firestorm"
    make_log_dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    make_desktop_file "$XDG_DATA_DIRS/applications/firestorm-viewer.desktop" "$TEST_ROOT/opt/firestorm/firestorm"

    mkdir -p "$HOME/.local/bin" "$HOME/.local/share/applications" "$HOME/.config/some-other-app"
    printf '#!/bin/sh\necho unrelated\n' >"$HOME/.local/bin/some-other-tool"
    make_desktop_file "$HOME/.local/share/applications/some-other-app.desktop" "/usr/bin/some-other-app"
    printf 'unrelated=1\n' >"$HOME/.config/some-other-app/config"

    install_project --firestorm-bin "$TEST_ROOT/opt/firestorm/firestorm" \
        --log-dir "$TEST_ROOT/opt/firestorm/logs/resident_one"
    assert_eq "$LAST_STATUS" 0 "install: $LAST_STDERR" || return 1

    uninstall_project
    assert_eq "$LAST_STATUS" 0 "uninstall: $LAST_STDERR" || return 1

    assert_file_exists "$HOME/.local/bin/some-other-tool" "unrelated bin file must survive" || return 1
    assert_file_exists "$HOME/.local/share/applications/some-other-app.desktop" "unrelated desktop file must survive" || return 1
    assert_file_exists "$HOME/.config/some-other-app/config" "unrelated config must survive" || return 1
    file_contains "$HOME/.local/share/applications/some-other-app.desktop" "Exec=/usr/bin/some-other-app" \
        || { printf 'unrelated desktop file must not be rewritten\n' >&2; return 1; }
}

# ---------------------------------------------------------------------------
# Runner
# ---------------------------------------------------------------------------
TESTS=(
    test_01_bash_syntax
    test_02_fresh_install
    test_03_idempotent_reinstall
    test_04_backup_created_on_existing_launcher
    test_05_uninstall_restores_backup
    test_06_paths_with_spaces
    test_07_missing_wmctrl
    test_08_missing_xprop
    test_09_missing_inotifywait
    test_10_missing_firestorm_bin
    test_11_missing_log_dir
    test_12_missing_desktop_file
    test_13_multiple_launchers_ambiguous
    test_14_multiple_log_dirs_ambiguous
    test_15_wrapper_preserves_arguments
    test_16_desktop_field_codes_preserved
    test_17_system_launcher_copied_to_user
    test_18_existing_user_launcher_reused
    test_19_monitor_filters_files
    test_20_never_reads_file_content
    test_21_focused_no_alert
    test_22_unfocused_triggers_alert
    test_23_window_id_normalization
    test_24_monitor_stops_with_wrapper
    test_25_no_orphan_processes
    test_26_uninstall_idempotent
    test_27_desktop_file_user_modified_after_install
    test_28_foreign_files_untouched
)

main() {
    build_safe_path_dir

    local original_home="$HOME" original_path="$PATH"
    local name output status

    for name in "${TESTS[@]}"; do
        setup_test_env
        output="$( { "$name"; } 2>&1 )"
        status=$?
        if [[ $status -eq 0 ]]; then
            printf 'ok      - %s\n' "$name"
            PASS_COUNT=$((PASS_COUNT + 1))
        else
            printf 'FAIL    - %s\n' "$name"
            printf '%s\n' "$output" | sed 's/^/          /'
            FAIL_COUNT=$((FAIL_COUNT + 1))
            FAILURE_LOG+=("$name")
        fi
        rm -rf -- "$TEST_ROOT"
        HOME="$original_home"
        PATH="$original_path"
    done

    printf '\n%d passed, %d failed (of %d)\n' "$PASS_COUNT" "$FAIL_COUNT" "${#TESTS[@]}"

    if [[ $FAIL_COUNT -gt 0 ]]; then
        printf 'Failed: %s\n' "${FAILURE_LOG[*]}"
        exit 1
    fi
}

main
