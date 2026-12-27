#!/bin/bash

set -Eeuo pipefail

ENV_PATH="$HOME/.Jenv"
INSTALL_DIR="$HOME/.local/share/applications"
BIN_DIR="$HOME/.local/bin"
MIME_DIR="$HOME/.local/share/mime"
CONFIG_DIR="$HOME/.config"
STATE_DIR="$HOME/.local/share/jupyter-notebook-opener"
MANIFEST="$STATE_DIR/manifest"
MIME_TYPE="application/x-ipynb+json"
DESKTOP_ID="jupyter-ipynb.desktop"
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MIMEAPPS_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/mimeapps.list"
MIMEAPPS_DIR="$(dirname "$MIMEAPPS_FILE")"

DRY_RUN=0
usage() {
    cat <<EOF
Usage: $0 [--dry-run] [--help]

Install the Jupyter Notebook Opener desktop integration.

Options:
  -n, --dry-run  Show the planned actions without changing anything
  -h, --help     Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        -n|--dry-run) DRY_RUN=1 ;;
        -h|--help) usage; exit 0 ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
    shift
done

TOTAL_STAGES=4
CURRENT_STAGE=0

# Update the progress bar after each installation stage completes.
complete_stage() {
    CURRENT_STAGE=$((CURRENT_STAGE + 1))
    local percent=$((CURRENT_STAGE * 100 / TOTAL_STAGES))
    local filled=$((CURRENT_STAGE * 40 / TOTAL_STAGES))
    local empty=$((40 - filled))
    local filled_bar
    local empty_bar

    printf -v filled_bar '%*s' "$filled" ''
    printf -v empty_bar '%*s' "$empty" ''
    filled_bar=${filled_bar// /=}

    printf "\r[%s%s] %3d%% - %s\n" \
        "$filled_bar" "$empty_bar" "$percent" "$1"
}

hash_file() {
    local digest
    digest=$(sha256sum -- "$1")
    printf '%s\n' "${digest%% *}"
}

declare -a CREATED_DIRS=()
declare -a BACKUP_TARGETS=()
declare -a BACKUP_KEYS=()
declare -a BACKUP_EXISTS=()
VENV_CREATED=0
VENV_NEW_THIS_RUN=0
PREV_MIME_DEFAULT=""
ORIGINAL_MIME_DEFAULT=""
INSTALL_SUCCEEDED=0
BACKUP_DIR=""
MANIFEST_TMP=""

if [ "$DRY_RUN" -eq 1 ]; then
    echo "Dry run: no changes will be made."
    if [ -d "$ENV_PATH" ]; then
        echo "Would reuse virtual environment at $ENV_PATH."
        if [ -x "$ENV_PATH/bin/jupyter" ]; then
            echo "Jupyter is already available in that environment."
        else
            echo "Would install Jupyter into that environment if missing."
        fi
    else
        echo "Would create virtual environment at $ENV_PATH and install Jupyter."
    fi
    echo "Would install the launcher at $BIN_DIR/open_ipynb.sh."
    echo "Would install the desktop entry at $INSTALL_DIR/jupyter-ipynb.desktop."
    echo "Would install the MIME definition at $MIME_DIR/packages/ipynb.xml."
    if command -v xdg-mime >/dev/null 2>&1; then
        echo "Would select $DESKTOP_ID as the .ipynb default application."
    else
        echo "Would leave the .ipynb default unchanged because xdg-mime is unavailable."
    fi
    exit 0
fi

backup_target() {
    local target="$1"
    local key="$2"

    if [ -e "$target" ] || [ -L "$target" ]; then
        cp -a -- "$target" "$BACKUP_DIR/$key"
        BACKUP_TARGETS+=("$target")
        BACKUP_KEYS+=("$key")
        BACKUP_EXISTS+=(1)
    else
        BACKUP_TARGETS+=("$target")
        BACKUP_KEYS+=("$key")
        BACKUP_EXISTS+=(0)
    fi
}

cleanup_created_dirs() {
    local changed=1
    local dir
    while [ "$changed" -eq 1 ]; do
        changed=0
        for dir in "${CREATED_DIRS[@]}"; do
            if [ -d "$dir" ] && rmdir -- "$dir" 2>/dev/null; then
                changed=1
            fi
        done
    done
}

rollback_install() {
    local status=$?
    local index
    local target

    if [ "$status" -eq 0 ] || [ "$INSTALL_SUCCEEDED" -eq 1 ]; then
        [ -z "$BACKUP_DIR" ] || rm -rf -- "$BACKUP_DIR"
        return "$status"
    fi

    trap - EXIT
    set +e
    echo "❌ Installation failed; restoring the previous state..." >&2
    if [ "$VENV_NEW_THIS_RUN" -eq 1 ]; then
        rm -rf -- "$ENV_PATH"
    fi
    if [ -n "$MANIFEST_TMP" ]; then
        rm -f -- "$MANIFEST_TMP"
    fi
    if [ -n "$BACKUP_DIR" ]; then
        for ((index=${#BACKUP_TARGETS[@]} - 1; index >= 0; index--)); do
            target=${BACKUP_TARGETS[index]}
            if [ "${BACKUP_EXISTS[index]}" -eq 1 ]; then
                rm -f -- "$target"
                cp -a -- "$BACKUP_DIR/${BACKUP_KEYS[index]}" "$target"
            else
                rm -f -- "$target"
            fi
        done
        rm -rf -- "$BACKUP_DIR"
    fi
    if [ -n "$ORIGINAL_MIME_DEFAULT" ] && command -v xdg-mime >/dev/null 2>&1; then
        xdg-mime default "$ORIGINAL_MIME_DEFAULT" "$MIME_TYPE" >/dev/null 2>&1
    fi
    cleanup_created_dirs
    exit "$status"
}

BACKUP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/jupyter-notebook-opener-install.XXXXXX")
trap rollback_install EXIT

# Load ownership information from a previous installation so reinstalling
# does not lose track of directories, the virtual environment, or the
# original default .ipynb application.
if [ -f "$MANIFEST" ]; then
    while IFS=$'\t' read -r kind value _; do
        case "$kind" in
            dir) CREATED_DIRS+=("$value") ;;
            venv) VENV_CREATED=1 ;;
            mime_default)
                if [ "$value" = "-" ]; then
                    value=""
                fi
                PREV_MIME_DEFAULT="$value"
                ;;
            mime_default_none) PREV_MIME_DEFAULT="" ;;
        esac
    done < "$MANIFEST"
fi

# Create a directory and record every missing parent directory so the
# uninstaller can remove only empty directories that the installer created.
ensure_dir() {
    local target="$1"
    local probe="$target"
    local -a missing=()

    while [ ! -d "$probe" ]; do
        missing+=("$probe")
        probe="$(dirname "$probe")"
    done
    mkdir -p -- "$target"
    CREATED_DIRS+=("${missing[@]}")
}

# Write checksums and ownership details used by the uninstaller to verify
# that a file is still the one this installer placed there.
write_manifest() {
    ensure_dir "$STATE_DIR"
    local tmp="$MANIFEST.tmp.$$"
    local dir
    MANIFEST_TMP="$tmp"

    {
        printf '# jupyter-notebook-opener manifest v1\n'
        printf 'file\t%s\t%s\n' "$(hash_file "$BIN_DIR/open_ipynb.sh")" "$BIN_DIR/open_ipynb.sh"
        printf 'file\t%s\t%s\n' "$(hash_file "$INSTALL_DIR/jupyter-ipynb.desktop")" "$INSTALL_DIR/jupyter-ipynb.desktop"
        printf 'file\t%s\t%s\n' "$(hash_file "$MIME_DIR/packages/ipynb.xml")" "$MIME_DIR/packages/ipynb.xml"
        for dir in "${CREATED_DIRS[@]}"; do
            printf 'dir\t%s\n' "$dir"
        done
        if [ "$VENV_CREATED" -eq 1 ]; then
            printf 'venv\t%s\n' "$ENV_PATH"
        fi
        if [ -n "$PREV_MIME_DEFAULT" ]; then
            printf 'mime_default\t%s\n' "$PREV_MIME_DEFAULT"
        else
            printf 'mime_default\t-\n'
        fi
    } > "$tmp"
    mv -- "$tmp" "$MANIFEST"
    MANIFEST_TMP=""
}

print_python_setup_help() {
    local distro="your distribution"

    if [ -r /etc/os-release ]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        distro="${ID:-$distro}"
    fi

    echo "❌ Python virtual-environment support is unavailable."
    echo "Install Python 3 and its venv package for $distro, then run this script again."
    case "$distro" in
        debian|ubuntu|linuxmint|pop)
            echo "Example: sudo apt install python3 python3-venv"
            ;;
        fedora|rhel|centos|rocky|almalinux)
            echo "Example: sudo dnf install python3"
            ;;
        arch|manjaro)
            echo "Example: sudo pacman -S python"
            ;;
        opensuse*|sles)
            echo "Example: sudo zypper install python311"
            ;;
        gentoo)
            echo "Example: sudo emerge dev-lang/python"
            ;;
    esac
}

# Step 1: Create virtual environment if not found
if [ ! -d "$ENV_PATH" ]; then
    echo "🔧 No virtual environment found at $ENV_PATH. Creating one..."
    VENV_NEW_THIS_RUN=1
    if command -v uv >/dev/null 2>&1; then
        if ! uv venv "$ENV_PATH"; then
            rm -rf "$ENV_PATH"
            echo "❌ Failed to create the virtual environment with uv." >&2
            exit 1
        fi
    else
        if ! command -v python3 >/dev/null 2>&1; then
            print_python_setup_help
            exit 1
        fi
        if ! python3 -m venv "$ENV_PATH"; then
            rm -rf "$ENV_PATH"
            print_python_setup_help
            exit 1
        fi
    fi
    echo "✅ Virtual environment created."
    : > "$ENV_PATH/.jupyter-notebook-opener-venv"
    VENV_CREATED=1
else
    echo "✅ Virtual environment already exists at $ENV_PATH."
    if [ "$VENV_CREATED" -eq 1 ] && [ ! -f "$ENV_PATH/.jupyter-notebook-opener-venv" ]; then
        VENV_CREATED=0
    fi
fi
complete_stage "Virtual environment ready"

# Step 2: Activate the environment
echo "📦 Activating virtual environment at $ENV_PATH"
# shellcheck disable=SC1090,SC1091
source "$ENV_PATH/bin/activate"
complete_stage "Virtual environment activated"

# Step 3: Install Jupyter if missing
if ! command -v jupyter &>/dev/null; then
    if command -v uv >/dev/null 2>&1; then
        echo "🔍 Jupyter not found. Installing via uv..."
        uv pip install -q --python "$ENV_PATH/bin/python" jupyter
    else
        echo "🔍 Jupyter not found. Installing via pip..."
        python -m pip install jupyter -q
    fi
    echo "✅ Jupyter installed successfully."
else
    Jupyter_Path=$(command -v jupyter)
    echo "✅ Jupyter already installed at '$Jupyter_Path'."
fi
complete_stage "Requirements installed"

# Step 4: Install launcher script and desktop entry
echo "📂 Installing launcher script and desktop entry..."
ensure_dir "$BIN_DIR"
ensure_dir "$INSTALL_DIR"
ensure_dir "$MIME_DIR/packages"
ensure_dir "$CONFIG_DIR"
if command -v xdg-mime >/dev/null 2>&1; then
    ensure_dir "$MIMEAPPS_DIR"
    ORIGINAL_MIME_DEFAULT=$(xdg-mime query default "$MIME_TYPE" 2>/dev/null || true)
fi

backup_target "$BIN_DIR/open_ipynb.sh" launcher
backup_target "$INSTALL_DIR/jupyter-ipynb.desktop" desktop-entry
backup_target "$INSTALL_DIR/mimeinfo.cache" desktop-mime-cache
backup_target "$MIME_DIR/packages/ipynb.xml" mime-definition
for cache in aliases subclasses types icons generic-icons globs globs2 magic \
    XMLnamespaces MIME.types treemagic mime.cache; do
    backup_target "$MIME_DIR/$cache" "mime-$cache"
done
backup_target "$MANIFEST" manifest
backup_target "$MIMEAPPS_FILE" mimeapps

cp "$SCRIPT_DIR/scripts/open_ipynb.sh" "$BIN_DIR/"
chmod +x "$BIN_DIR/open_ipynb.sh"

sed "s|^Exec=.*|Exec=$BIN_DIR/open_ipynb.sh %F|" \
    "$SCRIPT_DIR/desktop/jupyter-ipynb.desktop" \
    > "$INSTALL_DIR/jupyter-ipynb.desktop"

cp "$SCRIPT_DIR/desktop/ipynb.xml" "$MIME_DIR/packages/"

if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "$INSTALL_DIR"
else
    echo "⚠️ update-desktop-database is unavailable; desktop menus may refresh after logout."
fi

if command -v update-mime-database >/dev/null 2>&1; then
    update-mime-database "$MIME_DIR"
else
    echo "⚠️ update-mime-database is unavailable; MIME associations may refresh after logout."
fi

if command -v xdg-mime >/dev/null 2>&1; then
    CURRENT_MIME_DEFAULT=$(xdg-mime query default "$MIME_TYPE" 2>/dev/null || true)
    if [ "$CURRENT_MIME_DEFAULT" != "$DESKTOP_ID" ]; then
        PREV_MIME_DEFAULT="$CURRENT_MIME_DEFAULT"
    fi
fi

if command -v xdg-mime >/dev/null 2>&1; then
    xdg-mime default "$DESKTOP_ID" "$MIME_TYPE"
else
    echo "⚠️ xdg-mime is unavailable; set the default .ipynb application manually."
fi

write_manifest
complete_stage "Launcher files copied"
INSTALL_SUCCEEDED=1
echo "🚀 Installed launcher to $INSTALL_DIR and script to $BIN_DIR/"

echo "🎉 All set! You can now open .ipynb files from your file manager!"
