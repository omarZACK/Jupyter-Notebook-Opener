#!/usr/bin/env bash

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/jupyter-notebook-opener-tests.XXXXXX")
COMMANDS_DIR="$TEST_ROOT/commands"
JUPYTER_STUB="$TEST_ROOT/jupyter-stub"

cleanup() {
    rm -rf -- "$TEST_ROOT"
}
trap cleanup EXIT

fail() {
    printf 'not ok - %s\n' "$1" >&2
    exit 1
}

pass() {
    printf 'ok - %s\n' "$1"
}

wait_for_file_content() {
    local path="$1"
    for _ in {1..20}; do
        [ -s "$path" ] && return 0
        /bin/sleep 0.05
    done
    return 1
}

mkdir -p "$COMMANDS_DIR"

cat > "$JUPYTER_STUB" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "notebook" && "${2:-}" == "list" ]]; then
    if [[ -n "${JUPYTER_LIST_FILE:-}" && -f "$JUPYTER_LIST_FILE" ]]; then
        cat -- "$JUPYTER_LIST_FILE"
    fi
    exit 0
fi

printf '%s\n' "$*" > "$JUPYTER_ARGS_FILE"
printf 'http://localhost:8765/?token=launch123\n'
EOF
chmod +x "$JUPYTER_STUB"

cat > "$COMMANDS_DIR/nohup" <<'EOF'
#!/usr/bin/env bash
printf 'started\n' >> "$NOHUP_CALLS"
printf '%s\n' "$*" > "$JUPYTER_ARGS_FILE"
printf 'http://localhost:8765/?token=launch123\n'
EOF

cat > "$COMMANDS_DIR/xdg-open" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$OPENED_URL_FILE"
EOF

cat > "$COMMANDS_DIR/sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$COMMANDS_DIR/xdg-mime" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    query)
        [[ -f "$MIME_DEFAULT_FILE" ]] && cat -- "$MIME_DEFAULT_FILE"
        ;;
    default)
        printf '%s\n' "$2" > "$MIME_DEFAULT_FILE"
        if [[ "${FAIL_XDG_MIME_DEFAULT:-0}" == 1 && "$2" == "jupyter-ipynb.desktop" ]]; then
            exit 1
        fi
        ;;
    *)
        exit 2
        ;;
esac
EOF

cat > "$COMMANDS_DIR/python3" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" != "-m" || "${2:-}" != "venv" || -z "${3:-}" ]]; then
    exit 2
fi

env_path="$3"
mkdir -p "$env_path/bin"
printf 'PATH="%s/bin:$PATH"; export PATH\n' "$env_path" > "$env_path/bin/activate"
cp -- "$JUPYTER_STUB" "$env_path/bin/jupyter"
chmod +x "$env_path/bin/jupyter"
EOF

cat > "$COMMANDS_DIR/uv" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "venv" ]]; then
    exec "$COMMANDS_DIR/python3" -m venv "${2:-}"
fi
exit 2
EOF
chmod +x "$COMMANDS_DIR"/*

export PATH="$COMMANDS_DIR:$PATH"
export COMMANDS_DIR

setup_launcher_home() {
    HOME=$(mktemp -d "$TEST_ROOT/launcher-home.XXXXXX")
    TMPDIR="$TEST_ROOT/tmp"
    mkdir -p "$HOME/.Jenv/bin" "$TMPDIR"
    export HOME TMPDIR
    export OPENED_URL_FILE="$TEST_ROOT/opened-url"
    export NOHUP_CALLS="$TEST_ROOT/nohup-calls"
    export JUPYTER_ARGS_FILE="$TEST_ROOT/jupyter-args"
    export JUPYTER_LIST_FILE="$TEST_ROOT/jupyter-list"
    : > "$OPENED_URL_FILE"
    : > "$NOHUP_CALLS"
    : > "$JUPYTER_LIST_FILE"
    cp -- "$JUPYTER_STUB" "$HOME/.Jenv/bin/jupyter"
    chmod +x "$HOME/.Jenv/bin/jupyter"
    printf "PATH=\"%s/.Jenv/bin:\$PATH\"; export PATH\n" "$HOME" > "$HOME/.Jenv/bin/activate"
}

test_url_encoding_and_startup() {
    setup_launcher_home
    local notebook="$TEST_ROOT/notebooks/folder with spaces/notebook 100% #1.ipynb"
    mkdir -p "$(dirname "$notebook")"
    : > "$notebook"

    "$PROJECT_ROOT/scripts/open_ipynb.sh" "$notebook" >/dev/null

    wait_for_file_content "$OPENED_URL_FILE" || fail 'launcher invokes the browser opener'
    local opened_url
    opened_url=$(<"$OPENED_URL_FILE")
    [[ "$opened_url" == http://localhost:8765/notebooks/* ]] || fail 'launcher builds a notebook URL'
    [[ "$opened_url" == *'folder%20with%20spaces/notebook%20100%25%20%231.ipynb?token=launch123' ]] || fail 'spaces and reserved characters are URL-encoded'
    [[ "$opened_url" != *' '* && "$opened_url" != *'#'* ]] || fail 'opened URL contains no unencoded spaces or fragments'
    [[ -s "$NOHUP_CALLS" ]] || fail 'launcher starts a server when none is running'
    local server_args
    server_args=$(<"$JUPYTER_ARGS_FILE")
    [[ "$server_args" == *'--ServerApp.root_dir=/'* ]] || fail 'new server uses the shared root'
    [[ "$server_args" == *'--ContentsManager.allow_hidden=True'* ]] || fail 'new server enables hidden files'
    pass 'launcher starts Jupyter and encodes notebook paths'
}

test_server_reuse() {
    setup_launcher_home
    local notebook="$TEST_ROOT/reuse/notebook.ipynb"
    mkdir -p "$(dirname "$notebook")"
    : > "$notebook"
    printf 'http://localhost:8123/?token=reuse123 :: /\n' > "$JUPYTER_LIST_FILE"

    "$PROJECT_ROOT/scripts/open_ipynb.sh" "$notebook" >/dev/null

    wait_for_file_content "$OPENED_URL_FILE" || fail 'launcher invokes the browser opener for a reused server'
    [[ ! -s "$NOHUP_CALLS" ]] || fail 'matching server is reused without starting another process'
    [[ "$(<"$OPENED_URL_FILE")" == http://localhost:8123/notebooks/* ]] || fail 'reused server URL opens the requested notebook'
    [[ "$(<"$OPENED_URL_FILE")" == *'?token=reuse123' ]] || fail 'reused server token is retained'
    pass 'launcher reuses an existing shared server'
}

test_install_uninstall_safety() {
    HOME=$(mktemp -d "$TEST_ROOT/install-home.XXXXXX")
    export HOME
    export XDG_CONFIG_HOME="$HOME/.config"
    export JUPYTER_STUB
    export MIME_DEFAULT_FILE="$TEST_ROOT/mime-default"
    printf 'previous-notebook.desktop\n' > "$MIME_DEFAULT_FILE"

    "$PROJECT_ROOT/scripts/install.sh" > "$TEST_ROOT/install-output"

    local launcher="$HOME/.local/bin/open_ipynb.sh"
    local manifest="$HOME/.local/share/jupyter-notebook-opener/manifest"
    [[ -f "$launcher" && -f "$manifest" ]] || fail 'installer places launcher and ownership manifest'
    [[ "$(<"$MIME_DEFAULT_FILE")" == jupyter-ipynb.desktop ]] || fail 'installer selects its desktop handler'
    [[ -f "$HOME/.Jenv/.jupyter-notebook-opener-venv" ]] || fail 'installer marks the virtual environment it created'

    local dry_run_output
    dry_run_output=$("$PROJECT_ROOT/scripts/uninstall.sh" --dry-run 2>&1) || fail 'uninstaller accepts --dry-run'
    [[ "$dry_run_output" == *"Would remove"* ]] || fail 'uninstall dry-run previews installed files'
    [[ -f "$launcher" && -f "$manifest" && -d "$HOME/.Jenv" ]] || fail 'uninstall dry-run leaves installed files and environment untouched'
    [[ "$(<"$MIME_DEFAULT_FILE")" == jupyter-ipynb.desktop ]] || fail 'uninstall dry-run leaves the MIME default unchanged'

    printf '\n# local user change\n' >> "$launcher"
    dry_run_output=$("$PROJECT_ROOT/scripts/uninstall.sh" --dry-run --force 2>&1) || fail 'uninstaller accepts dry-run with force'
    [[ "$dry_run_output" == *"Would remove modified file: $launcher (--force)"* ]] || fail 'forced uninstall dry-run previews the modified file'
    [[ -f "$launcher" && -f "$manifest" && "$(<"$MIME_DEFAULT_FILE")" == jupyter-ipynb.desktop ]] || fail 'forced uninstall dry-run leaves files and MIME default untouched'

    if "$PROJECT_ROOT/scripts/uninstall.sh" > "$TEST_ROOT/uninstall-output" 2>&1; then
        fail 'uninstaller reports a modified installed file'
    fi
    [[ -f "$launcher" && -f "$manifest" ]] || fail 'uninstaller preserves modified file and manifest'
    [[ "$(<"$MIME_DEFAULT_FILE")" == previous-notebook.desktop ]] || fail 'uninstaller restores the previous desktop handler'

    "$PROJECT_ROOT/scripts/uninstall.sh" --force > "$TEST_ROOT/uninstall-force-output" 2>&1
    [[ ! -e "$launcher" && ! -e "$manifest" ]] || fail 'force uninstall removes the remaining modified file and manifest'
    [[ ! -e "$HOME/.Jenv" ]] || fail 'uninstaller removes the installer-owned virtual environment'
    pass 'installer and uninstaller honor ownership, checksums, and MIME restoration'
}

test_install_dry_run() {
    HOME=$(mktemp -d "$TEST_ROOT/install-dry-run-home.XXXXXX")
    export HOME
    export XDG_CONFIG_HOME="$HOME/.config"
    export MIME_DEFAULT_FILE="$TEST_ROOT/dry-run-mime-default"
    printf 'previous-notebook.desktop\n' > "$MIME_DEFAULT_FILE"

    local output
    output=$("$PROJECT_ROOT/scripts/install.sh" --dry-run 2>&1) || fail 'installer accepts --dry-run'
    [[ "$output" == *"Dry run"* ]] || fail 'installer identifies dry-run mode'
    [[ ! -e "$HOME/.Jenv" && ! -e "$HOME/.local" ]] || fail 'install dry-run creates no environment or integration files'
    [[ "$(<"$MIME_DEFAULT_FILE")" == previous-notebook.desktop ]] || fail 'install dry-run leaves the MIME default unchanged'
    pass 'installer dry-run reports planned work without changing the home directory'
}

test_install_failure_rollback() {
    HOME=$(mktemp -d "$TEST_ROOT/install-rollback-home.XXXXXX")
    export HOME
    export XDG_CONFIG_HOME="$HOME/.config"
    export MIME_DEFAULT_FILE="$TEST_ROOT/rollback-mime-default"
    export FAIL_XDG_MIME_DEFAULT=1
    mkdir -p "$HOME/.local/bin" "$HOME/.local/share/applications" "$HOME/.local/share/mime/packages"
    printf 'user launcher\n' > "$HOME/.local/bin/open_ipynb.sh"
    printf 'user desktop entry\n' > "$HOME/.local/share/applications/jupyter-ipynb.desktop"
    printf 'user MIME definition\n' > "$HOME/.local/share/mime/packages/ipynb.xml"
    printf 'previous-notebook.desktop\n' > "$MIME_DEFAULT_FILE"

    if "$PROJECT_ROOT/scripts/install.sh" > "$TEST_ROOT/install-rollback-output" 2>&1; then
        fail 'installer reports failure when setting the MIME default fails'
    fi

    [[ "$(<"$HOME/.local/bin/open_ipynb.sh")" == 'user launcher' ]] || fail 'failed install restores the existing launcher'
    [[ "$(<"$HOME/.local/share/applications/jupyter-ipynb.desktop")" == 'user desktop entry' ]] || fail 'failed install restores the existing desktop entry'
    [[ "$(<"$HOME/.local/share/mime/packages/ipynb.xml")" == 'user MIME definition' ]] || fail 'failed install restores the existing MIME definition'
    [[ "$(<"$MIME_DEFAULT_FILE")" == previous-notebook.desktop ]] || fail 'failed install restores the previous MIME default'
    [[ ! -e "$HOME/.Jenv" && ! -e "$HOME/.local/share/jupyter-notebook-opener/manifest" ]] || fail 'failed install removes its new environment and incomplete manifest'

    HOME=$(mktemp -d "$TEST_ROOT/install-rollback-cleanup-home.XXXXXX")
    export HOME
    export XDG_CONFIG_HOME="$HOME/.config"
    export MIME_DEFAULT_FILE="$TEST_ROOT/rollback-cleanup-mime-default"
    printf 'previous-notebook.desktop\n' > "$MIME_DEFAULT_FILE"
    if "$PROJECT_ROOT/scripts/install.sh" > "$TEST_ROOT/install-rollback-cleanup-output" 2>&1; then
        fail 'installer reports failure in a fresh home directory'
    fi
    [[ ! -e "$HOME/.Jenv" && ! -e "$HOME/.local" && ! -e "$HOME/.config" ]] || fail 'failed install removes its environment and newly created empty directories'

    unset FAIL_XDG_MIME_DEFAULT
    pass 'failed installation rolls back replaced files, MIME state, and owned environment'
}

test_install_dry_run
test_install_failure_rollback
test_url_encoding_and_startup
test_server_reuse
test_install_uninstall_safety

printf 'All automated checks passed.\n'