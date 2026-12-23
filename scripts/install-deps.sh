#!/bin/bash
set -Eeuo pipefail

MIN_NODE_MAJOR=20
NODEJS_MAJOR="${NODEJS_MAJOR:-22}"

info() {
    echo "[INFO] $*"
}

warn() {
    echo "[WARN] $*" >&2
}

error() {
    echo "[ERROR] $*" >&2
    exit 1
}

detect_distro() {
    if command -v apt-get >/dev/null 2>&1; then
        echo "apt"
    elif command -v dnf5 >/dev/null 2>&1; then
        echo "dnf5"
    elif command -v dnf >/dev/null 2>&1; then
        echo "dnf"
    elif command -v pacman >/dev/null 2>&1; then
        echo "pacman"
    elif command -v zypper >/dev/null 2>&1; then
        echo "zypper"
    else
        echo "unknown"
    fi
}

node_major() {
    local version major

    command -v node >/dev/null 2>&1 || return 1
    version="$(node -v 2>/dev/null || true)"
    major="${version#v}"
    major="${major%%.*}"

    case "$major" in
        ""|*[!0-9]*) return 1 ;;
        *) echo "$major" ;;
    esac
}

has_compatible_nodejs() {
    local major

    major="$(node_major 2>/dev/null || true)"
    [ -n "$major" ] \
        && [ "$major" -ge "$MIN_NODE_MAJOR" ] \
        && command -v npm >/dev/null 2>&1 \
        && command -v npx >/dev/null 2>&1
}

validate_nodejs_major() {
    case "$NODEJS_MAJOR" in
        ""|*[!0-9]*)
            error "NODEJS_MAJOR must be numeric, for example: NODEJS_MAJOR=22 bash scripts/install-deps.sh"
            ;;
    esac

    [ "$NODEJS_MAJOR" -ge "$MIN_NODE_MAJOR" ] || error "NODEJS_MAJOR must be >= $MIN_NODE_MAJOR"
}

apt_pkg_available() {
    local candidate

    candidate="$(apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/ { print $2; exit }' || true)"
    [ -n "$candidate" ] && [ "$candidate" != "(none)" ]
}

install_nodesource_nodejs() {
    validate_nodejs_major

    local apt_arch keyring source_list tmp_key

    apt_arch="$(dpkg --print-architecture)"
    case "$apt_arch" in
        amd64|arm64|armhf) ;;
        *) error "NodeSource does not support apt architecture: $apt_arch" ;;
    esac

    keyring="/etc/apt/keyrings/nodesource.gpg"
    source_list="/etc/apt/sources.list.d/nodesource.list"
    tmp_key="$(mktemp)"

    info "Installing Node.js ${NODEJS_MAJOR}.x from NodeSource"
    sudo apt-get install -y ca-certificates gnupg
    sudo install -d -m 0755 /etc/apt/keyrings
    curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key -o "$tmp_key"
    gpg --dearmor < "$tmp_key" | sudo tee "$keyring" >/dev/null
    rm -f "$tmp_key"
    sudo chmod 0644 "$keyring"

    printf 'deb [arch=%s signed-by=%s] https://deb.nodesource.com/node_%s.x nodistro main\n' \
        "$apt_arch" "$keyring" "$NODEJS_MAJOR" \
        | sudo tee "$source_list" >/dev/null
    sudo apt-get update -qq
    sudo apt-get install -y nodejs
}

ensure_apt_nodejs() {
    if has_compatible_nodejs; then
        info "Node.js toolchain ready: node $(node -v), npm $(npm -v), npx $(npx -v)"
        return 0
    fi

    # Prefer NodeSource: its nodejs package bundles npm in a single package.
    # Installing Ubuntu's npm package pulls hundreds of node-* dependency packages.
    install_nodesource_nodejs

    has_compatible_nodejs || error "Node.js $MIN_NODE_MAJOR+ with npm/npx is still unavailable"
    info "Node.js toolchain ready: node $(node -v), npm $(npm -v), npx $(npx -v)"
}

ensure_generic_nodejs() {
    if has_compatible_nodejs; then
        info "Node.js toolchain ready: node $(node -v), npm $(npm -v), npx $(npx -v)"
        return 0
    fi

    error "Node.js $MIN_NODE_MAJOR+ with npm and npx is required. Install a supported Node.js package for this distro and re-run this script."
}

ensure_apt_consistent() {
    sudo apt-get check >/dev/null 2>&1 && return 0

    warn "Detected broken dpkg/apt dependency state; attempting repair"
    sudo apt-get --fix-broken install -y

    sudo apt-get check >/dev/null 2>&1 \
        || error "apt dependency state is still broken. Run 'sudo apt-get --fix-broken install' manually and re-run this script."
}

install_apt() {
    local -a runtime_pkgs=(libnss3 libxss1 libsecret-1-0 libxkbfile1)

    info "Detected Debian/Ubuntu (apt)"
    sudo apt-get update -qq
    ensure_apt_consistent

    # Pick distro-specific runtime package names (t64 transitions on newer Ubuntu)
    if apt_pkg_available libgtk-3-0; then
        runtime_pkgs+=(libgtk-3-0)
    elif apt_pkg_available libgtk-3-0t64; then
        runtime_pkgs+=(libgtk-3-0t64)
    fi
    if apt_pkg_available libasound2t64; then
        runtime_pkgs+=(libasound2t64)
    elif apt_pkg_available libasound2; then
        runtime_pkgs+=(libasound2)
    fi

    sudo apt-get install -y \
        bash ca-certificates curl binutils python3 make g++ pkg-config \
        libx11-dev libxkbfile-dev libsecret-1-dev libkrb5-dev \
        dpkg-dev fakeroot desktop-file-utils imagemagick \
        "${runtime_pkgs[@]}"
    ensure_apt_nodejs
}

install_dnf5() {
    info "Detected Fedora 41+ (dnf5)"
    sudo dnf install -y \
        bash curl binutils python3 nodejs npm make gcc-c++ pkgconf-pkg-config \
        libX11-devel libxkbfile-devel libsecret-devel krb5-devel \
        rpm-build desktop-file-utils ImageMagick
    ensure_generic_nodejs
}

install_dnf() {
    info "Detected Fedora/RHEL (dnf)"
    sudo dnf install -y \
        bash curl binutils python3 nodejs npm make gcc-c++ pkgconf-pkg-config \
        libX11-devel libxkbfile-devel libsecret-devel krb5-devel \
        rpm-build desktop-file-utils ImageMagick
    ensure_generic_nodejs
}

install_pacman() {
    info "Detected Arch Linux (pacman)"
    sudo pacman -S --needed --noconfirm \
        bash curl binutils python nodejs npm base-devel zstd fakeroot \
        libx11 libxkbfile libsecret krb5 desktop-file-utils imagemagick
    ensure_generic_nodejs
}

install_zypper() {
    info "Detected openSUSE (zypper)"
    sudo zypper --non-interactive install \
        bash curl binutils python3 nodejs-default npm-default make gcc-c++ pkg-config \
        libX11-devel libxkbfile-devel libsecret-devel krb5-devel \
        rpm-build desktop-file-utils ImageMagick
    ensure_generic_nodejs
}

main() {
    local distro
    distro="$(detect_distro)"
    case "$distro" in
        apt) install_apt ;;
        dnf5) install_dnf5 ;;
        dnf) install_dnf ;;
        pacman) install_pacman ;;
        zypper) install_zypper ;;
        *)
            error "Unsupported package manager. Install bash, curl, binutils, Node.js $MIN_NODE_MAJOR+, npm, npx, g++, X11/libxkbfile/libsecret/krb5 development headers, and desktop-file-utils manually."
            ;;
    esac

    info "Dependencies are ready. Next steps:"
    info "  make download   (Download latest Linux DEB package)"
    info "  make build-app"
    info "  make package    (or make rpm / make pacman / make appimage)"
    info "  make install"
}

main "$@"
