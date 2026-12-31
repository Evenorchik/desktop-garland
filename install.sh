#!/bin/sh
# Garland for Linux and macOS:
#   curl -fsSL https://raw.githubusercontent.com/Evenorchik/desktop-garland/main/install.sh | sh
# Puts two files into ~/.local/share/garland, a link into ~/.local/bin, and hangs the garland up.
# Remove everything:  garland stop; rm -rf ~/.local/share/garland ~/.local/bin/garland
set -e
main() {
    url=${GARLAND_URL:-https://github.com/Evenorchik/desktop-garland/releases/latest/download/garland-linux-macos.tar.gz}
    app=${XDG_DATA_HOME:-$HOME/.local/share}/garland
    bin=$HOME/.local/bin
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    echo "Downloading $url"
    curl -fsSL "$url" -o "$tmp/garland.tar.gz"
    tar -xzf "$tmp/garland.tar.gz" -C "$tmp"
    mkdir -p "$app" "$bin"
    cp "$tmp/garland/garland" "$tmp/garland/garland.py" "$app/"
    chmod +x "$app/garland"
    ln -sf "$app/garland" "$bin/garland"
    echo "Installed: $bin/garland"
    case ":$PATH:" in *":$bin:"*) ;; *) echo "Note: $bin is not in your PATH, so call it as ~/.local/bin/garland" ;; esac
    "$bin/garland" stop >/dev/null 2>&1 || true
    "$bin/garland" </dev/null
}
main
