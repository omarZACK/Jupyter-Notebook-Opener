#!/bin/bash

set -euo pipefail

ENV_PATH="$HOME/.Jenv"
INSTALL_DIR="$HOME/.local/share/applications"
MIME_DIR="$HOME/.local/share/mime"
BIN_DIR="$HOME/.local/bin"
STATE_DIR="$HOME/.local/share/jupyter-notebook-opener"
MANIFEST="$STATE_DIR/manifest"
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VENV_MARKER_NAME=".jupyter-notebook-opener-venv"
MIME_TYPE="application/x-ipynb+json"
DESKTOP_ID="jupyter-ipynb.desktop"

FORCE=0
KEEP_VENV=0

usage() {
    cat <<EOF
Usage: $0 [OPTIONS]

Uninstall the Jupyter Notebook Opener launcher and its desktop integration.

Options:
  -f, --force      Remove installed files even if their checksum no longer matches
      --keep-venv  Keep the virtual environment at $ENV_PATH
  -h, --help       Show this help message

Files are removed only when their SHA-256 checksum matches the installation
manifest, so locally modified files are preserved unless --force is used.
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        -f|--force) FORCE=1 ;;
        --keep-venv) KEEP_VENV=1 ;;
        -h|--help) usage; exit 0 ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
    shift
done

declare -a CREATED_DIRS=()
SKIPPED=0
MANIFEST_FOUND=0
VENV_TO_REMOVE=""
RESTORE_MIME_DEFAULT=""
UNSET_MIME_DEFAULT=0

CURRENT_MIME_DEFAULT=""
if command -v xdg-mime >/dev/null 2>&1; then
    CURRENT_MIME_DEFAULT=$(xdg-mime query default "$MIME_TYPE" 2>/dev/null || true)
fi

hash_file() {
    local digest
    digest=$(sha256sum -- "$1")
    printf '%s\n' "${digest%% *}"
}

remove_verified_file() {
    local expected_hash="$1"
    local path="$2"

    if [ -L "$path" ]; then
        if [ "$FORCE" -eq 1 ]; then
            rm -f -- "$path"
            echo "⚠️ Removed modified symlink: $path (--force)"
        else
            echo "⚠️ Skipping $path: expected a regular file, found a symlink." >&2
            SKIPPED=1
        fi
        return
    fi

    if [ ! -e "$path" ]; then
        echo "ℹ️ Already absent: $path"
        return
    fi

    if [ ! -f "$path" ]; then
        echo "⚠️ Skipping $path: it is not a regular file." >&2
        SKIPPED=1
        return
    fi

    if [ -z "$expected_hash" ]; then
        if [ "$FORCE" -eq 1 ]; then
            rm -f -- "$path"
            echo "⚠️ Removed unverified file: $path (--force)"
        else
            echo "⚠️ Skipping $path: expected checksum is unavailable." >&2
            SKIPPED=1
        fi
        return
    fi

    local current_hash
    current_hash=$(hash_file "$path")
    if [ "$current_hash" = "$expected_hash" ]; then
        rm -f -- "$path"
        echo "🗑️ Removed $path"
    elif [ "$FORCE" -eq 1 ]; then
        rm -f -- "$path"
        echo "⚠️ Removed modified file: $path (--force)"
    else
        echo "⚠️ Skipped modified file: $path" >&2
        echo "   Expected SHA-256: $expected_hash" >&2
        echo "   Current SHA-256:  $current_hash" >&2
        SKIPPED=1
    fi
}

remove_legacy_file() {
    local source="$1"
    local path="$2"

    if [ -f "$source" ]; then
        remove_verified_file "$(hash_file "$source")" "$path"
    else
        remove_verified_file "" "$path"
    fi
}

remove_legacy_desktop_file() {
    local source="$1"
    local path="$2"

    if [ ! -f "$source" ]; then
        remove_verified_file "" "$path"
        return
    fi

    local tmp
    tmp=$(mktemp "${TMPDIR:-/tmp}/jupyter-notebook-opener.XXXXXX")
    sed "s|^Exec=.*|Exec=$BIN_DIR/open_ipynb.sh %F|" "$source" > "$tmp"
    local expected_hash
    expected_hash=$(hash_file "$tmp")
    rm -f -- "$tmp"
    remove_verified_file "$expected_hash" "$path"
}

remove_mime_default_entries() {
    local mimeapps tmp
    mimeapps="${XDG_CONFIG_HOME:-$HOME/.config}/mimeapps.list"
    [ -f "$mimeapps" ] || return 0

    tmp=$(mktemp "${mimeapps}.XXXXXX")
    awk -v mime="$MIME_TYPE" -v app="$DESKTOP_ID" '
        BEGIN { in_default = 0; prefix = mime "=" }
        {
            if ($0 ~ /^\[/) {
                in_default = ($0 == "[Default Applications]")
                print
                next
            }
            if (in_default && index($0, prefix) == 1) {
                value = substr($0, length(prefix) + 1)
                n = split(value, parts, ";")
                kept = ""
                for (i = 1; i <= n; i++) {
                    if (parts[i] == "" || parts[i] == app) {
                        continue
                    }
                    kept = kept (kept == "" ? "" : ";") parts[i]
                }
                if (kept != "") {
                    print prefix kept
                }
                next
            }
            print
        }
    ' "$mimeapps" > "$tmp"

    if cmp -s -- "$mimeapps" "$tmp"; then
        rm -f -- "$tmp"
    else
        mv -- "$tmp" "$mimeapps"
        echo "🧹 Removed installer default .ipynb association from $mimeapps"
    fi
}

cleanup_created_dirs() {
    if [ "${#CREATED_DIRS[@]}" -eq 0 ]; then
        return 0
    fi

    local changed=1
    local dir
    while [ "$changed" -eq 1 ]; do
        changed=0
        for dir in "${CREATED_DIRS[@]}"; do
            if [ -d "$dir" ] && rmdir -- "$dir" 2>/dev/null; then
                echo "🧹 Removed empty directory $dir"
                changed=1
            fi
        done
    done
}

if [ -f "$MANIFEST" ]; then
    MANIFEST_FOUND=1
    while IFS=$'\t' read -r kind first second; do
        case "$kind" in
            ""|\#*) continue ;;
            file) remove_verified_file "$first" "$second" ;;
            dir) CREATED_DIRS+=("$first") ;;
            venv) VENV_TO_REMOVE="$first" ;;
            mime_default)
                if [ "$first" = "-" ] || [ "$first" = "$DESKTOP_ID" ]; then
                    UNSET_MIME_DEFAULT=1
                else
                    RESTORE_MIME_DEFAULT="$first"
                fi
                ;;
            mime_default_none) UNSET_MIME_DEFAULT=1 ;;
        esac
    done < "$MANIFEST"
else
    echo "⚠️ No installation manifest found at $MANIFEST; verifying files against repository copies."
    remove_legacy_file "$SCRIPT_DIR/scripts/open_ipynb.sh" "$BIN_DIR/open_ipynb.sh"
    remove_legacy_file "$SCRIPT_DIR/desktop/ipynb.xml" "$MIME_DIR/packages/ipynb.xml"
    remove_legacy_desktop_file "$SCRIPT_DIR/desktop/jupyter-ipynb.desktop" "$INSTALL_DIR/jupyter-ipynb.desktop"
    UNSET_MIME_DEFAULT=1
    if [ -d "$ENV_PATH" ] && [ -f "$ENV_PATH/$VENV_MARKER_NAME" ]; then
        VENV_TO_REMOVE="$ENV_PATH"
    fi
fi

if [ -d "$INSTALL_DIR" ] && command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "$INSTALL_DIR"
fi

if [ -d "$MIME_DIR/packages" ] && command -v update-mime-database >/dev/null 2>&1; then
    update-mime-database "$MIME_DIR"
fi

if [ "$CURRENT_MIME_DEFAULT" = "$DESKTOP_ID" ]; then
    if [ -n "$RESTORE_MIME_DEFAULT" ] && [ "$RESTORE_MIME_DEFAULT" != "$DESKTOP_ID" ]; then
        if command -v xdg-mime >/dev/null 2>&1; then
            xdg-mime default "$RESTORE_MIME_DEFAULT" "$MIME_TYPE"
            echo "🔁 Restored default .ipynb application to $RESTORE_MIME_DEFAULT"
        fi
    elif [ "$UNSET_MIME_DEFAULT" -eq 1 ]; then
        remove_mime_default_entries
    fi
fi

if [ -n "$VENV_TO_REMOVE" ]; then
    if [ "$KEEP_VENV" -eq 1 ]; then
        echo "ℹ️ Keeping virtual environment at $VENV_TO_REMOVE (--keep-venv)."
    elif [ ! -d "$VENV_TO_REMOVE" ]; then
        echo "ℹ️ Virtual environment already absent: $VENV_TO_REMOVE"
    elif [ "$VENV_TO_REMOVE" != "$ENV_PATH" ]; then
        echo "⚠️ Skipping virtual environment at unexpected path: $VENV_TO_REMOVE" >&2
        SKIPPED=1
    elif [ -f "$VENV_TO_REMOVE/$VENV_MARKER_NAME" ] || [ "$FORCE" -eq 1 ]; then
        rm -rf -- "$VENV_TO_REMOVE"
        echo "🗑️ Removed virtual environment $VENV_TO_REMOVE"
    else
        echo "⚠️ Skipping virtual environment at $VENV_TO_REMOVE: ownership marker is missing." >&2
        echo "   Use --force to remove it anyway." >&2
        SKIPPED=1
    fi
elif [ -d "$ENV_PATH" ]; then
    echo "ℹ️ Keeping virtual environment at $ENV_PATH (it was not created by this installer)."
fi

if [ "$MANIFEST_FOUND" -eq 1 ]; then
    if [ "$SKIPPED" -eq 0 ]; then
        rm -f -- "$MANIFEST"
    else
        echo "⚠️ Keeping manifest at $MANIFEST because some items were skipped." >&2
    fi
fi

cleanup_created_dirs

if [ "$SKIPPED" -eq 1 ]; then
    echo "⚠️ Uninstallation finished with skipped items. Re-run with --force to remove them." >&2
    exit 1
fi

echo "🎉 Jupyter Notebook Opener has been uninstalled."
