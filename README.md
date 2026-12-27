<p align="center">
  <img src="https://github.com/user-attachments/assets/61663781-a7a1-4551-8566-8e9dbe752e04" width="150" alt="Jupyter Notebook Launcher Logo">
  <br><br>
  <strong>Open Jupyter Notebook files from your Linux file manager in your default browser.</strong>
  <br><br>
  <a href="#-features"><strong>✨ Explore Features »</strong></a>
  <br><br>
  <img src="https://img.shields.io/badge/license-MIT-green" alt="License">
  <img src="https://img.shields.io/badge/bash-script-blue" alt="Script Type">
</p>

---

## 📚 Table of Contents

- [📖 About](#-about)
- [⚙️ How It Works](#-how-it-works)
- [✨ Features](#-features)
- [📋 Requirements](#-requirements)
- [🚀 Installation](#-installation)
- [🖱️ Usage](#-usage)
- [🧹 Uninstallation](#-uninstallation)
- [🩺 Troubleshooting](#-troubleshooting)
- [🪪 License](#-license)
- [🤝 Contact & Contribution](#-contact--contribution)

---

## 📖 About

This project adds a **per-user desktop launcher** for `.ipynb` files on Linux. After installation, open a notebook from a file manager (such as GNOME Files or Dolphin) and it will be served by Jupyter and opened in your system's default web browser.

The project is made of Bash scripts and XDG desktop/MIME integration; it does not provide a separate notebook editor or web application. Jupyter Notebook runs locally using the Python virtual environment at `~/.Jenv`.

---

## ⚙️ How It Works

1. The installer creates or reuses the virtual environment at `~/.Jenv` and installs Jupyter there if it is not already available.
2. It installs a launcher under `~/.local/bin`, registers `.ipynb` files with the desktop environment, and selects this launcher as the default application when `xdg-mime` is available.
3. When you open a notebook, the launcher reuses a Jupyter server rooted at `/` or starts one, builds the notebook URL from the file's path, and opens it with `xdg-open`.

The shared server root lets notebooks in different directories be opened through the same server. The launcher also enables hidden files in Jupyter's file browser. A server already running from this project's virtual environment with a different root may be stopped and replaced with the shared server.

---

## ✨ Features

- ✅ Automatically opens selected `.ipynb` in the browser  
- 🚀 Starts Jupyter in the background or reuses the matching shared server
- 🌐 Opens the notebook using your desktop's default browser
- 📂 Handles notebooks from different directories and mounted locations
- 🔤 URL-encodes special characters in notebook paths
- 🖱️ Registers `.ipynb` files through XDG desktop and MIME integration
- 🔒 Includes the server token in the notebook URL when Jupyter provides one

---

## 📋 Requirements

- A Linux desktop environment with XDG application/MIME support.
- Bash, Python 3 with virtual-environment support, and the usual Linux utilities used by the launcher (`readlink`, `realpath`, `grep`, `nohup`, and `xdg-open`).
- Internet access during installation if Jupyter needs to be downloaded.
- `uv` is optional. The installer uses it when present; otherwise it uses Python's built-in `venv` and `pip`.

The installer uses `update-desktop-database`, `update-mime-database`, and `xdg-mime` when available. If a database-refresh or MIME tool is missing, it prints a warning and explains any manual follow-up. Jupyter installed in an existing Anaconda or other environment is not automatically used; the launcher uses `~/.Jenv`.

**Filesystem and server note:** the shared Jupyter server is configured with `/` as its root and runs as your user. This makes the filesystem accessible through Jupyter according to your account's permissions. Jupyter's bind address is controlled by its configuration; do not configure it to listen on an untrusted network unless you intend to expose that access.

---

## 🚀 Installation

1. **Clone the repository**:
   ```bash
   git clone https://github.com/omarZACK/Jupyter-Notebook-Opener.git
   cd Jupyter-Notebook-Opener
   ```

2. **Make the installation script executable**:
   ```bash
   chmod +x scripts/install.sh
   ```

3. **Run the installer**:
   ```bash
   ./scripts/install.sh
   ```

The installer works in your user account and normally needs no administrator privileges. It creates `~/.Jenv` only if that environment does not already exist. If [`uv`](https://docs.astral.sh/uv/) is installed, it is used to create the environment and install Jupyter; otherwise the installer falls back to Python's built-in `venv` and `pip`.

To preview the planned changes without creating files or installing packages, run:

```bash
./scripts/install.sh --dry-run
```

If an installation step fails, the installer restores replaced launcher and desktop integration files, the previous MIME default, and generated desktop/MIME database caches. It also removes a virtual environment created by that attempt while preserving any pre-existing environment.

If Python's virtual-environment support is missing, install it with your distribution's package manager. Examples:

| Distribution family | Packages or command |
| --- | --- |
| Debian / Ubuntu | `sudo apt install python3 python3-venv` |
| Fedora / RHEL | `sudo dnf install python3` |
| Arch | `sudo pacman -S python` |
| openSUSE / SUSE | `sudo zypper install python311` |
| Gentoo | `sudo emerge dev-lang/python` |

The installer places the launcher and desktop integration in your user directories (`~/.local/bin`, `~/.local/share/applications`, and `~/.local/share/mime`) and, when `xdg-mime` is available, selects it as the default handler for `.ipynb` files. It records checksums and the previous MIME default in `~/.local/share/jupyter-notebook-opener/manifest` for use during uninstall.

---

## 🖱️ Usage

After installation, double-click a `.ipynb` file in your file manager. You can also invoke the launcher directly:

```bash
~/.local/bin/open_ipynb.sh /path/to/notebook.ipynb
```

The first launch starts Jupyter if a matching server is not running. Its output is logged to `${TMPDIR:-/tmp}/jupyter-notebook-opener-$UID.log`; later launches reuse the server when its root matches `/`.

---

## 🧹 Uninstallation

Run the uninstaller from the repository:

```bash
./scripts/uninstall.sh
```

To preview which files and directories would be removed without changing anything, use:

```bash
./scripts/uninstall.sh --dry-run
```

The preview follows the same checksum and ownership checks as a normal uninstall; combine it with `--force` to preview how modified or unverified files would be handled with that option.

The installer records SHA-256 checksums of installed files in its manifest. By default, the uninstaller removes a file only if its checksum still matches, preserving files you edited or replaced and reporting skipped files.

- Use `./scripts/uninstall.sh --force` to remove modified or unverified installed files and, if needed, a virtual environment without its ownership marker. Review skipped items before using this option.
- Use `./scripts/uninstall.sh --keep-venv` to keep `~/.Jenv`.
- By default, the virtual environment is removed only if this installer created it and its ownership marker is present. A pre-existing environment is kept.
- The uninstaller restores the previous `.ipynb` default application when available and removes only empty directories recorded as created by the installer.

For installations made before the manifest existed, the uninstaller verifies installed files against the copies in this repository instead.

---

## 🩺 Troubleshooting

- **The installer cannot create the environment:** install Python 3 and its `venv` support using your distribution's package manager, then rerun the installer.
- **Jupyter does not start:** check `${TMPDIR:-/tmp}/jupyter-notebook-opener-$UID.log` for the server error.
- **The file manager does not show the launcher:** check whether the installer reported missing XDG database/MIME utilities; log out and back in or follow the manual integration steps it printed.
- **A modified file was not removed:** this is intentional checksum protection. Inspect the path reported by the uninstaller, then use `--force` only if you want to delete that file.

---

## 🪪 License

This project is licensed under the [MIT License](LICENSE).

---

## 🤝 Contact & Contribution

Have a suggestion, bug report, or feature request? Feel free to open an issue or PR!

**Created by [omarZACK](https://github.com/omarZACK)** — contributions are welcome and appreciated.  
Please ⭐ the repo if you found it helpful!