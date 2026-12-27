#!/bin/bash

set -e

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
VENV_CREATED=0
PREV_MIME_DEFAULT=""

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
echo "🚀 Installed launcher to $INSTALL_DIR and script to $BIN_DIR/"

echo "🎉 All set! You can now open .ipynb files from your file manager!"
