#!/usr/bin/env bash

set -Eeuo pipefail

# ==============================================================================
# Linuxino - Optimized Automatic Arduino Environment Setup on Linux
# Supports: Omarchy (v4+), Arch Linux & derivatives, Debian/Ubuntu, Fedora, openSUSE
# ==============================================================================

readonly SCRIPT_VERSION="2.0.0"
readonly UDEV_RULES_PATH="/etc/udev/rules.d/99-arduino.rules"
readonly ERROR_LOG="linuxino-errors.txt"

# Colors (disabled automatically when stdout is not a TTY)
if [[ -t 1 ]]; then
    readonly GREEN='\033[0;32m'
    readonly YELLOW='\033[1;33m'
    readonly BLUE='\033[0;34m'
    readonly RED='\033[0;31m'
    readonly BOLD='\033[1m'
    readonly NC='\033[0m'
else
    readonly GREEN=''
    readonly YELLOW=''
    readonly BLUE=''
    readonly RED=''
    readonly BOLD=''
    readonly NC=''
fi

# Runtime options
AUTO_YES=false
INSTALL_IDE=true
INSTALL_AVR_CORE=true
DRY_RUN=false
CLI_USER=""

# Detected environment
DISTRO_ID=""
DISTRO_LIKE=""
DISTRO_FAMILY=""
PKG_MANAGER=""
SERIAL_GROUP=""
EXTRA_GROUPS=()
TARGET_USER=""
TARGET_HOME=""
AUR_HELPER=""
WARNINGS=()

# ------------------------------------------------------------------------------
# Output & Logging Helpers
# ------------------------------------------------------------------------------
success_msg() { printf '%b[✔] %s%b\n' "${GREEN}" "$1" "${NC}"; }
info_msg()    { printf '%b[➤] %s%b\n' "${YELLOW}" "$1" "${NC}"; }
step_msg()    { printf '\n%b%b==> %s%b\n' "${BLUE}" "${BOLD}" "$1" "${NC}"; }
warn_msg()    { printf '%b[!] %s%b\n' "${YELLOW}" "$1" "${NC}"; WARNINGS+=("$1"); }
error_msg()   { printf '%b[✘] %s%b\n' "${RED}" "$1" "${NC}" >&2; exit 1; }

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

record_manual_error() {
    local msg="$1"
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$msg" >> "$ERROR_LOG"
}

run_cmd() {
    if [[ "$DRY_RUN" == true ]]; then
        printf '%b[dry-run]%b %s\n' "${BLUE}" "${NC}" "$*"
        return 0
    fi
    "$@"
}

run_as_user() {
    if [[ "$DRY_RUN" == true ]]; then
        printf '%b[dry-run as %s]%b %s\n' "${BLUE}" "${TARGET_USER:-current}" "${NC}" "$*"
        return 0
    fi

    if [[ -z "$TARGET_USER" || "$TARGET_USER" == "root" ]]; then
        "$@"
        return $?
    fi

    if command_exists sudo; then
        sudo -u "$TARGET_USER" env HOME="$TARGET_HOME" "$@"
    elif command_exists runuser; then
        runuser -u "$TARGET_USER" -- env HOME="$TARGET_HOME" "$@"
    else
        su -s /bin/bash "$TARGET_USER" -c "$(printf '%q ' "$@")"
    fi
}

# Interactive Y/N prompt that returns 0 (yes) or 1 (no) without aborting the script.
ask_yes_no() {
    local prompt="$1"
    local default="${2:-y}"
    local hint reply

    if [[ "$AUTO_YES" == true ]]; then
        return 0
    fi

    if [[ "$default" == "y" ]]; then
        hint="Y/n"
    else
        hint="y/N"
    fi

    if [[ -t 0 ]]; then
        read -r -n 1 -p "$prompt [$hint]: " reply
        printf '\n'
    elif [[ -r /dev/tty ]] && (: < /dev/tty) 2>/dev/null; then
        read -r -n 1 -p "$prompt [$hint]: " reply < /dev/tty
        printf '\n'
    else
        reply="$default"
    fi

    reply="${reply:-$default}"
    [[ "$reply" =~ ^[Yy]$ ]]
}

show_help() {
    cat <<EOF
Linuxino v${SCRIPT_VERSION} - Automatic Arduino Setup on Linux

Usage:
  sudo ./Linuxino.sh [options]

Options:
  -y, --yes         Non-interactive mode (accept defaults automatically)
      --no-ide      Skip installing Arduino IDE GUI (installs toolchain + CLI only)
      --cli-only    Alias for --no-ide
      --no-core     Skip installing the 'arduino:avr' board core via arduino-cli
      --user USER   Specify target user for serial group & arduino-cli setup
      --dry-run     Simulate actions without modifying the system
  -h, --help        Show this help message and exit

Examples:
  sudo ./Linuxino.sh -y
  sudo ./Linuxino.sh -y --cli-only
  ./Linuxino.sh --dry-run
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -y|--yes)
                AUTO_YES=true
                ;;
            --no-ide|--cli-only)
                INSTALL_IDE=false
                ;;
            --no-core)
                INSTALL_AVR_CORE=false
                ;;
            --user)
                shift
                [[ $# -gt 0 ]] || error_msg "Missing username after --user"
                CLI_USER="$1"
                ;;
            --dry-run)
                DRY_RUN=true
                ;;
            -h|--help)
                show_help
                exit 0
                ;;
            *)
                error_msg "Unknown option: $1 (use --help for usage)"
                ;;
        esac
        shift
    done
}

# ------------------------------------------------------------------------------
# Privilege & Environment Detection
# ------------------------------------------------------------------------------
ensure_privileges() {
    local original_args=("$@")

    if [[ "$DRY_RUN" == true ]]; then
        return 0
    fi

    if (( EUID != 0 )); then
        if command_exists sudo && [[ -r "${BASH_SOURCE[0]:-}" ]]; then
            info_msg "Root privileges required; elevating with sudo"
            exec sudo bash "${BASH_SOURCE[0]}" "${original_args[@]}"
        else
            error_msg "This script must be run as root (e.g., sudo ./Linuxino.sh)"
        fi
    fi
}

resolve_target_user() {
    local candidate=""

    if [[ -n "$CLI_USER" ]]; then
        candidate="$CLI_USER"
    elif [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
        candidate="$SUDO_USER"
    elif [[ -n "${DOAS_USER:-}" && "$DOAS_USER" != "root" ]]; then
        candidate="$DOAS_USER"
    else
        candidate=$(logname 2>/dev/null || true)
        if [[ "$candidate" == "root" ]]; then
            candidate=""
        fi
    fi

    if [[ -z "$candidate" && "$DRY_RUN" == true && "${USER:-}" != "root" ]]; then
        candidate="${USER:-}"
    fi

    if [[ -n "$candidate" ]]; then
        if ! id "$candidate" >/dev/null 2>&1; then
            error_msg "Specified user '$candidate' does not exist."
        fi
        TARGET_USER="$candidate"
        TARGET_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
        info_msg "Target user: ${TARGET_USER} (${TARGET_HOME})"
    else
        warn_msg "Could not detect a non-root user; skipping user group membership and user-level CLI setup (pass --user <name> if needed)."
    fi
}

detect_distro() {
    local key val

    if [[ -r /etc/os-release ]]; then
        while IFS='=' read -r key val; do
            val="${val%\"}"
            val="${val#\"}"
            case "$key" in
                ID)      DISTRO_ID="${val,,}" ;;
                ID_LIKE) DISTRO_LIKE="${val,,}" ;;
            esac
        done < /etc/os-release
    fi

    local combined=" ${DISTRO_ID} ${DISTRO_LIKE} "

    if [[ "$combined" == *" arch "* || "$DISTRO_ID" == "omarchy" ]] || command_exists pacman; then
        DISTRO_FAMILY="arch"
        PKG_MANAGER="pacman"
        SERIAL_GROUP="uucp"
        if grep -q '^lock:' /etc/group 2>/dev/null; then
            EXTRA_GROUPS+=("lock")
        fi
    elif [[ "$combined" == *" debian "* || "$combined" == *" ubuntu "* ]] || command_exists apt-get; then
        DISTRO_FAMILY="debian"
        PKG_MANAGER="apt-get"
        SERIAL_GROUP="dialout"
    elif [[ "$combined" == *" fedora "* || "$combined" == *" rhel "* ]] || command_exists dnf; then
        DISTRO_FAMILY="fedora"
        PKG_MANAGER="dnf"
        SERIAL_GROUP="dialout"
        if grep -q '^lock:' /etc/group 2>/dev/null; then
            EXTRA_GROUPS+=("lock")
        fi
    elif [[ "$combined" == *" suse "* ]] || command_exists zypper; then
        DISTRO_FAMILY="suse"
        PKG_MANAGER="zypper"
        SERIAL_GROUP="dialout"
    else
        error_msg "Unsupported Linux distribution (${DISTRO_ID:-unknown}). Install avr-gcc, avr-libc, avrdude, and arduino-cli manually."
    fi

    if command_exists yay; then
        AUR_HELPER="yay"
    elif command_exists paru; then
        AUR_HELPER="paru"
    fi

    success_msg "Detected ${DISTRO_ID:-linux} (family: ${DISTRO_FAMILY}, package manager: ${PKG_MANAGER}, serial group: ${SERIAL_GROUP})"
}

# ------------------------------------------------------------------------------
# Package Installation
# ------------------------------------------------------------------------------
install_arch_packages() {
    local official_pkgs=("avr-gcc" "avr-libc" "avrdude" "arduino-cli" "usbutils" "python-pyserial")
    local missing_pkgs=()
    local pkg

    for pkg in "${official_pkgs[@]}"; do
        if ! pacman -Q "$pkg" >/dev/null 2>&1; then
            missing_pkgs+=("$pkg")
        fi
    done

    if (( ${#missing_pkgs[@]} > 0 )); then
        info_msg "Installing official packages: ${missing_pkgs[*]}"
        if [[ ! -f /var/lib/pacman/sync/extra.db ]]; then
            info_msg "Syncing pacman package databases"
            run_cmd pacman -Sy --noconfirm || true
        fi

        local attempt=1
        local max_attempts=3
        local installed=false

        while (( attempt <= max_attempts )); do
            if run_cmd pacman -S --needed --noconfirm --disable-download-timeout "${missing_pkgs[@]}"; then
                installed=true
                break
            fi
            warn_msg "pacman attempt ${attempt}/${max_attempts} failed; retrying..."
            if (( attempt == 1 )); then
                run_cmd pacman -Sy --noconfirm || true
            fi
            ((attempt++))
            sleep 2
        done

        if [[ "$installed" != true ]]; then
            record_manual_error "pacman failed for: ${missing_pkgs[*]}"
            error_msg "Failed to install packages with pacman. Details written to ${ERROR_LOG}."
        fi
    else
        success_msg "All official Arduino toolchain & CLI packages are already installed"
    fi

    if [[ "$INSTALL_IDE" == true ]]; then
        if pacman -Q arduino-ide-bin >/dev/null 2>&1 || pacman -Q arduino-ide >/dev/null 2>&1 || command_exists arduino-ide; then
            success_msg "Arduino IDE is already installed"
        elif [[ -n "$AUR_HELPER" && -n "$TARGET_USER" ]]; then
            if ask_yes_no "Install Arduino IDE 2 via AUR (${AUR_HELPER}: arduino-ide-bin)?"; then
                info_msg "Installing arduino-ide-bin with ${AUR_HELPER} as ${TARGET_USER}"
                if ! run_as_user "$AUR_HELPER" -S --noconfirm --needed --disable-download-timeout arduino-ide-bin; then
                    warn_msg "Could not install arduino-ide-bin via ${AUR_HELPER}. Toolchain and arduino-cli remain ready; install manually with: ${AUR_HELPER} -S arduino-ide-bin"
                    record_manual_error "AUR install failed: ${AUR_HELPER} -S arduino-ide-bin"
                else
                    success_msg "Arduino IDE 2 installed"
                    setup_wayland_ide_flags
                fi
            else
                info_msg "Skipping Arduino IDE GUI installation"
            fi
        else
            warn_msg "No AUR helper (yay/paru) or non-root user detected; skipping Arduino IDE 2 GUI. Install later with: yay -S arduino-ide-bin"
        fi
    fi
}

setup_wayland_ide_flags() {
    if [[ -z "$TARGET_USER" || -z "$TARGET_HOME" ]]; then
        return 0
    fi
    local flags_file="${TARGET_HOME}/.config/arduino-flags.conf"
    if [[ ! -f "$flags_file" ]]; then
        info_msg "Configuring ${flags_file} for Wayland/Hyprland compatibility"
        if [[ "$DRY_RUN" == true ]]; then
            info_msg "[dry-run] Would write --no-sandbox and --ozone-platform-hint=auto to ${flags_file}"
            return 0
        fi
        run_as_user mkdir -p "${TARGET_HOME}/.config"
        printf '%s\n' "--no-sandbox" "--ozone-platform-hint=auto" | run_as_user tee "$flags_file" >/dev/null
        success_msg "Created ${flags_file}"
    fi
}

install_debian_packages() {
    local base_pkgs=("gcc-avr" "avr-libc" "avrdude" "usbutils" "python3-serial")
    local opt_pkgs=("arduino-cli" "arduino" "arduino-core")
    local to_install=()
    local pkg

    info_msg "Updating apt package index"
    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get update || error_msg "apt-get update failed"

    for pkg in "${base_pkgs[@]}"; do
        to_install+=("$pkg")
    done

    for pkg in "${opt_pkgs[@]}"; do
        if [[ "$pkg" == "arduino" && "$INSTALL_IDE" == false ]]; then
            continue
        fi
        if apt-cache show "$pkg" >/dev/null 2>&1; then
            to_install+=("$pkg")
        fi
    done

    info_msg "Installing apt packages: ${to_install[*]}"
    if ! run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y "${to_install[@]}"; then
        record_manual_error "apt-get failed for: ${to_install[*]}"
        error_msg "Failed to install packages with apt-get. Details written to ${ERROR_LOG}."
    fi

    if ! command_exists arduino-cli && command_exists curl; then
        if ask_yes_no "arduino-cli is not in apt repos. Install official arduino-cli binary to /usr/local/bin?"; then
            info_msg "Installing arduino-cli from official Arduino release script"
            if [[ "$DRY_RUN" == true ]]; then
                run_cmd sh -c 'curl -fsSL https://raw.githubusercontent.com/arduino/arduino-cli/master/install.sh | BINDIR=/usr/local/bin sh'
            else
                if ! curl -fsSL https://raw.githubusercontent.com/arduino/arduino-cli/master/install.sh | BINDIR=/usr/local/bin sh; then
                    warn_msg "Could not download arduino-cli automatically."
                    record_manual_error "arduino-cli install script failed"
                fi
            fi
        fi
    fi
}

install_fedora_packages() {
    local pkgs=("avr-gcc" "avr-libc" "avrdude" "usbutils" "python3-pyserial")
    local opt

    for opt in arduino-cli arduino; do
        if [[ "$opt" == "arduino" && "$INSTALL_IDE" == false ]]; then
            continue
        fi
        if dnf list --available "$opt" >/dev/null 2>&1 || rpm -q "$opt" >/dev/null 2>&1; then
            pkgs+=("$opt")
        fi
    done

    info_msg "Installing dnf packages: ${pkgs[*]}"
    if ! run_cmd dnf install -y "${pkgs[@]}"; then
        record_manual_error "dnf failed for: ${pkgs[*]}"
        error_msg "Failed to install packages with dnf. Details written to ${ERROR_LOG}."
    fi

    if ! command_exists arduino-cli && command_exists curl; then
        if ask_yes_no "arduino-cli is not in dnf repos. Install official arduino-cli binary to /usr/local/bin?"; then
            if [[ "$DRY_RUN" == true ]]; then
                run_cmd sh -c 'curl -fsSL https://raw.githubusercontent.com/arduino/arduino-cli/master/install.sh | BINDIR=/usr/local/bin sh'
            else
                curl -fsSL https://raw.githubusercontent.com/arduino/arduino-cli/master/install.sh | BINDIR=/usr/local/bin sh || warn_msg "Could not download arduino-cli automatically."
            fi
        fi
    fi
}

install_suse_packages() {
    local pkgs=("avr-libc" "avrdude" "usbutils")
    local gcc_pkg=""

    run_cmd zypper --non-interactive refresh || error_msg "zypper refresh failed"

    if zypper --non-interactive se -x gcc-avr >/dev/null 2>&1; then
        gcc_pkg="gcc-avr"
    elif zypper --non-interactive se -x cross-avr-gcc14 >/dev/null 2>&1; then
        gcc_pkg="cross-avr-gcc14"
    elif zypper --non-interactive se -x cross-avr-gcc13 >/dev/null 2>&1; then
        gcc_pkg="cross-avr-gcc13"
    else
        gcc_pkg="cross-avr-gcc"
    fi
    pkgs+=("$gcc_pkg")

    if [[ "$INSTALL_IDE" == true ]] && zypper --non-interactive se -x arduino >/dev/null 2>&1; then
        pkgs+=("arduino")
    fi

    info_msg "Installing zypper packages: ${pkgs[*]}"
    if ! run_cmd zypper --non-interactive install -y "${pkgs[@]}"; then
        record_manual_error "zypper failed for: ${pkgs[*]}"
        error_msg "Failed to install packages with zypper. Details written to ${ERROR_LOG}."
    fi
}

install_dependencies() {
    step_msg "Installing Arduino toolchain and dependencies"
    case "$DISTRO_FAMILY" in
        arch)   install_arch_packages ;;
        debian) install_debian_packages ;;
        fedora) install_fedora_packages ;;
        suse)   install_suse_packages ;;
    esac
    success_msg "Dependencies step completed"
}

# ------------------------------------------------------------------------------
# Serial Group & Permissions Configuration
# ------------------------------------------------------------------------------
configure_serial_groups() {
    step_msg "Configuring serial device permissions (${SERIAL_GROUP})"

    if ! getent group "$SERIAL_GROUP" >/dev/null 2>&1; then
        info_msg "Creating group '${SERIAL_GROUP}'"
        run_cmd groupadd "$SERIAL_GROUP" || error_msg "Error creating group '${SERIAL_GROUP}'"
    fi

    if [[ -z "$TARGET_USER" ]]; then
        warn_msg "No target user detected; skipping usermod"
        return 0
    fi

    local target_groups=("$SERIAL_GROUP")
    if (( ${#EXTRA_GROUPS[@]} > 0 )); then
        target_groups+=("${EXTRA_GROUPS[@]}")
    fi

    local user_groups grp
    user_groups=" $(id -nG "$TARGET_USER") "
    local missing_groups=()

    for grp in "${target_groups[@]}"; do
        if [[ "$user_groups" != *" ${grp} "* ]]; then
            missing_groups+=("$grp")
        fi
    done

    if (( ${#missing_groups[@]} == 0 )); then
        success_msg "User '${TARGET_USER}' is already in: ${target_groups[*]}"
        return 0
    fi

    local joined_groups
    joined_groups=$(IFS=','; printf '%s' "${missing_groups[*]}")
    info_msg "Adding '${TARGET_USER}' to group(s): ${joined_groups}"
    run_cmd usermod -aG "$joined_groups" "$TARGET_USER" || error_msg "Error adding '${TARGET_USER}' to ${joined_groups}"
    success_msg "User '${TARGET_USER}' added to: ${joined_groups}"
}

# ------------------------------------------------------------------------------
# udev Rules Setup
# ------------------------------------------------------------------------------
setup_udev_rules() {
    step_msg "Configuring udev rules for Arduino & microcontroller boards"

    local tmp_rules
    tmp_rules=$(mktemp)

    cat <<EOF > "$tmp_rules"
# Linuxino udev rules for Arduino, clones, ESP32, RP2040/RP2350, Teensy & AVR programmers
# Generated automatically for serial group: ${SERIAL_GROUP}

# Official Arduino boards (Uno, Mega, Leonardo, Micro, Due, Zero, MKR, Nano Every/33, Uno R4, Giga)
SUBSYSTEM=="tty", ATTRS{idVendor}=="2341", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="tty", ATTRS{idVendor}=="2a03", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="usb", ATTRS{idVendor}=="2341", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"
SUBSYSTEM=="usb", ATTRS{idVendor}=="2a03", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"

# FTDI USB-to-Serial (classic Arduino Nano, Pro Mini adapters)
SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6010", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6014", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6015", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"

# WCH CH340 / CH341 / CH9102 (Arduino Nano/Uno clones, ESP8266, ESP32)
SUBSYSTEM=="tty", ATTRS{idVendor}=="1a86", ATTRS{idProduct}=="7523", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="tty", ATTRS{idVendor}=="1a86", ATTRS{idProduct}=="5523", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="tty", ATTRS{idVendor}=="1a86", ATTRS{idProduct}=="55d4", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="tty", ATTRS{idVendor}=="1a86", ATTRS{idProduct}=="55d3", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"

# Silicon Labs CP210x (ESP32, NodeMCU, serial adapters)
SUBSYSTEM=="tty", ATTRS{idVendor}=="10c4", ATTRS{idProduct}=="ea60", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="tty", ATTRS{idVendor}=="10c4", ATTRS{idProduct}=="ea70", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"

# Prolific PL2303
SUBSYSTEM=="tty", ATTRS{idVendor}=="067b", ATTRS{idProduct}=="2303", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"

# Espressif native USB (ESP32-S2 / S3 / C3 / C6)
SUBSYSTEM=="tty", ATTRS{idVendor}=="303a", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="usb", ATTRS{idVendor}=="303a", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"

# Raspberry Pi Pico / RP2040 / RP2350
SUBSYSTEM=="tty", ATTRS{idVendor}=="2e8a", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="usb", ATTRS{idVendor}=="2e8a", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"

# PJRC Teensy
SUBSYSTEM=="tty", ATTRS{idVendor}=="16c0", ATTRS{idProduct}=="0483", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="usb", ATTRS{idVendor}=="16c0", ATTRS{idProduct}=="0478", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"

# USB AVR Programmers (USBasp, AVRISP mkII, Atmel-ICE, USBtinyISP)
SUBSYSTEM=="usb", ATTRS{idVendor}=="16c0", ATTRS{idProduct}=="05dc", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"
SUBSYSTEM=="usb", ATTRS{idVendor}=="03eb", ATTRS{idProduct}=="2104", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"
SUBSYSTEM=="usb", ATTRS{idVendor}=="03eb", ATTRS{idProduct}=="2141", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"
SUBSYSTEM=="usb", ATTRS{idVendor}=="1781", ATTRS{idProduct}=="0c9f", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"
EOF

    if [[ -f "$UDEV_RULES_PATH" ]] && cmp -s "$tmp_rules" "$UDEV_RULES_PATH"; then
        rm -f "$tmp_rules"
        success_msg "udev rules at ${UDEV_RULES_PATH} are already up to date"
        return 0
    fi

    if [[ "$DRY_RUN" == true ]]; then
        rm -f "$tmp_rules"
        info_msg "[dry-run] Would write ${UDEV_RULES_PATH} and reload udev rules"
        return 0
    fi

    install -m 0644 "$tmp_rules" "$UDEV_RULES_PATH"
    rm -f "$tmp_rules"
    success_msg "Wrote ${UDEV_RULES_PATH}"

    info_msg "Reloading udev rules for tty and usb subsystems"
    udevadm control --reload-rules || error_msg "Failed to reload udev rules"
    udevadm trigger --subsystem-match=tty --subsystem-match=usb || warn_msg "udevadm trigger returned non-zero; replug your board if already connected"
    success_msg "udev rules reloaded"
}

# ------------------------------------------------------------------------------
# BRLTTY Conflict Mitigation
# ------------------------------------------------------------------------------
disable_brltty() {
    step_msg "Checking for BRLTTY conflicts"

    if ! command_exists systemctl; then
        info_msg "systemctl not found; skipping BRLTTY check"
        return 0
    fi

    local brltty_units=("brltty.service" "brltty-udev.service" "brltty.path")
    local detected_units=()
    local active_units=()
    local unit

    for unit in "${brltty_units[@]}"; do
        if systemctl list-unit-files "$unit" --no-legend 2>/dev/null | grep -q "$unit"; then
            detected_units+=("$unit")
        fi
        if systemctl is-active --quiet "$unit" 2>/dev/null; then
            active_units+=("$unit")
        fi
    done

    if (( ${#detected_units[@]} == 0 && ${#active_units[@]} == 0 )) && ! command_exists brltty; then
        success_msg "BRLTTY is not installed — no USB serial conflicts"
        return 0
    fi

    info_msg "BRLTTY (braille display daemon) can hijack CH340/FTDI USB-serial ports used by Arduino boards."
    if ! ask_yes_no "Disable and mask BRLTTY services to prevent Arduino USB conflicts?"; then
        info_msg "Keeping BRLTTY configuration untouched"
        return 0
    fi

    for unit in "${detected_units[@]}"; do
        run_cmd systemctl stop "$unit" 2>/dev/null || true
        run_cmd systemctl disable "$unit" 2>/dev/null || true
        run_cmd systemctl mask "$unit" 2>/dev/null || true
    done

    # Stop any running brltty@.service template instances
    local instance
    while IFS= read -r instance; do
        [[ -n "$instance" ]] && run_cmd systemctl stop "$instance" 2>/dev/null || true
    done < <(systemctl list-units 'brltty@*.service' --state=active --no-legend --plain 2>/dev/null | awk '{print $1}')

    success_msg "BRLTTY services disabled and masked"
}

# ------------------------------------------------------------------------------
# Arduino CLI Core Initialization
# ------------------------------------------------------------------------------
setup_arduino_cli_core() {
    if [[ "$INSTALL_AVR_CORE" == false ]]; then
        return 0
    fi

    if ! command_exists arduino-cli || [[ -z "$TARGET_USER" ]]; then
        return 0
    fi

    step_msg "Configuring arduino-cli and AVR board core"

    if [[ ! -f "${TARGET_HOME}/.arduino15/arduino-cli.yaml" ]]; then
        info_msg "Initializing arduino-cli config for ${TARGET_USER}"
        run_as_user arduino-cli config init --overwrite >/dev/null 2>&1 || run_as_user arduino-cli config init || true
    fi

    if [[ "$DRY_RUN" == false ]] && run_as_user arduino-cli core list 2>/dev/null | grep -q '^arduino:avr\b'; then
        success_msg "arduino:avr core is already installed"
        return 0
    fi

    if ask_yes_no "Update arduino-cli index and install 'arduino:avr' core (Uno/Nano/Mega)?"; then
        info_msg "Updating arduino-cli core index and installing arduino:avr"
        if ! run_as_user arduino-cli core update-index || ! run_as_user arduino-cli core install arduino:avr; then
            warn_msg "Could not install arduino:avr core (check internet connection). Run later: arduino-cli core update-index && arduino-cli core install arduino:avr"
            record_manual_error "arduino-cli core install arduino:avr failed"
        else
            success_msg "arduino:avr core installed and ready"
        fi
    else
        info_msg "Skipping arduino:avr core installation"
    fi
}

# ------------------------------------------------------------------------------
# Final Verification Summary
# ------------------------------------------------------------------------------
print_summary() {
    step_msg "Verification Summary"

    if command_exists avr-gcc; then
        success_msg "avr-gcc: $(avr-gcc --version | head -n 1)"
    fi
    if command_exists avrdude; then
        success_msg "avrdude: $(command -v avrdude)"
    fi
    if command_exists arduino-cli; then
        success_msg "arduino-cli: $(arduino-cli version 2>/dev/null | head -n 1)"
    fi
    if command_exists arduino-ide || command_exists arduino || { command_exists pacman && pacman -Q arduino-ide-bin >/dev/null 2>&1; }; then
        success_msg "Arduino IDE: installed"
    fi
    if [[ -f "$UDEV_RULES_PATH" ]]; then
        success_msg "udev rules: ${UDEV_RULES_PATH}"
    fi
    if [[ -n "$TARGET_USER" ]]; then
        info_msg "Groups for ${TARGET_USER}: $(id -nG "$TARGET_USER")"
    fi

    if (( ${#WARNINGS[@]} > 0 )); then
        printf '\n%b[!] Warnings during setup:%b\n' "${YELLOW}" "${NC}"
        local w
        for w in "${WARNINGS[@]}"; do
            printf '    - %s\n' "$w"
        done
    fi

    printf '\n'
    success_msg "Setup complete! Plug in your Arduino board (log out and back in, or run 'newgrp ${SERIAL_GROUP}' for current shells)."
}

main() {
    parse_args "$@"
    ensure_privileges "$@"

    step_msg "Linuxino v${SCRIPT_VERSION} - Arduino Setup"
    detect_distro
    resolve_target_user

    if ! ask_yes_no "Proceed with Arduino setup for ${DISTRO_ID:-linux}?"; then
        info_msg "Setup cancelled by user."
        exit 0
    fi

    install_dependencies
    configure_serial_groups
    setup_udev_rules
    disable_brltty
    setup_arduino_cli_core
    print_summary
}

main "$@"
