#!/usr/bin/env bash

set -Eeuo pipefail

# ==============================================================================
# Linuxino - Instalador Optimizado del Entorno Arduino en Linux
# Soporta: Omarchy (v4+), Arch Linux y derivados, Debian/Ubuntu, Fedora, openSUSE
# ==============================================================================

readonly SCRIPT_VERSION="2.0.0"
readonly UDEV_RULES_PATH="/etc/udev/rules.d/99-arduino.rules"
readonly ERROR_LOG="linuxino-errors.txt"

# Colores (se desactivan automáticamente si stdout no es una terminal)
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

# Opciones de ejecución
AUTO_YES=false
INSTALL_IDE=true
INSTALL_AVR_CORE=true
DRY_RUN=false
CLI_USER=""

# Entorno detectado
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
# Utilidades de salida y registro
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
        printf '%b[dry-run como %s]%b %s\n' "${BLUE}" "${TARGET_USER:-actual}" "${NC}" "$*"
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

# Pregunta S/N que devuelve 0 (sí) o 1 (no) sin abortar el script.
ask_yes_no() {
    local prompt="$1"
    local default="${2:-y}"
    local hint reply

    if [[ "$AUTO_YES" == true ]]; then
        return 0
    fi

    if [[ "$default" == "y" ]]; then
        hint="S/n"
    else
        hint="s/N"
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
    [[ "$reply" =~ ^[SsYy]$ ]]
}

show_help() {
    cat <<EOF
Linuxino v${SCRIPT_VERSION} - Configuración Automática de Arduino en Linux

Uso:
  sudo ./Linuxino_ES.sh [opciones]

Opciones:
  -y, --yes         Modo desatendido (acepta valores por defecto automáticamente)
      --no-ide      Omite Arduino IDE GUI (instala solo toolchain + arduino-cli)
      --cli-only    Alias de --no-ide
      --no-core     Omite la instalación del core 'arduino:avr' vía arduino-cli
      --user USUARIO  Especifica el usuario destino para grupos serie y arduino-cli
      --dry-run     Simula las acciones sin modificar el sistema
  -h, --help        Muestra esta ayuda y sale

Ejemplos:
  sudo ./Linuxino_ES.sh -y
  sudo ./Linuxino_ES.sh -y --cli-only
  ./Linuxino_ES.sh --dry-run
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
                [[ $# -gt 0 ]] || error_msg "Falta el nombre de usuario después de --user"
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
                error_msg "Opción desconocida: $1 (usa --help para ver las opciones)"
                ;;
        esac
        shift
    done
}

# ------------------------------------------------------------------------------
# Privilegios y Detección del Entorno
# ------------------------------------------------------------------------------
ensure_privileges() {
    local original_args=("$@")

    if [[ "$DRY_RUN" == true ]]; then
        return 0
    fi

    if (( EUID != 0 )); then
        if command_exists sudo && [[ -r "${BASH_SOURCE[0]:-}" ]]; then
            info_msg "Se requieren permisos de administrador; elevando con sudo"
            exec sudo bash "${BASH_SOURCE[0]}" "${original_args[@]}"
        else
            error_msg "Este script debe ejecutarse como root (ej. sudo ./Linuxino_ES.sh)"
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
            error_msg "El usuario especificado '$candidate' no existe."
        fi
        TARGET_USER="$candidate"
        TARGET_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
        info_msg "Usuario destino: ${TARGET_USER} (${TARGET_HOME})"
    else
        warn_msg "No se detectó un usuario no-root; se omitirá la asignación de grupos y configuración CLI de usuario (usa --user <nombre> si hace falta)."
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
        error_msg "Distribución no soportada (${DISTRO_ID:-desconocida}). Instala manualmente avr-gcc, avr-libc, avrdude y arduino-cli."
    fi

    if command_exists yay; then
        AUR_HELPER="yay"
    elif command_exists paru; then
        AUR_HELPER="paru"
    fi

    success_msg "Sistema detectado: ${DISTRO_ID:-linux} (familia: ${DISTRO_FAMILY}, gestor: ${PKG_MANAGER}, grupo serie: ${SERIAL_GROUP})"
}

# ------------------------------------------------------------------------------
# Instalación de Paquetes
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
        info_msg "Instalando paquetes oficiales: ${missing_pkgs[*]}"
        if [[ ! -f /var/lib/pacman/sync/extra.db ]]; then
            info_msg "Sincronizando bases de datos de pacman"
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
            warn_msg "Intento ${attempt}/${max_attempts} de pacman falló; reintentando..."
            if (( attempt == 1 )); then
                run_cmd pacman -Sy --noconfirm || true
            fi
            ((attempt++))
            sleep 2
        done

        if [[ "$installed" != true ]]; then
            record_manual_error "pacman falló para: ${missing_pkgs[*]}"
            error_msg "Error al instalar paquetes con pacman. Detalles guardados en ${ERROR_LOG}."
        fi
    else
        success_msg "Todos los paquetes oficiales del toolchain y arduino-cli ya están instalados"
    fi

    if [[ "$INSTALL_IDE" == true ]]; then
        if pacman -Q arduino-ide-bin >/dev/null 2>&1 || pacman -Q arduino-ide >/dev/null 2>&1 || command_exists arduino-ide; then
            success_msg "Arduino IDE ya está instalado"
        elif [[ -n "$AUR_HELPER" && -n "$TARGET_USER" ]]; then
            if ask_yes_no "¿Instalar Arduino IDE 2 desde AUR (${AUR_HELPER}: arduino-ide-bin)?"; then
                info_msg "Instalando arduino-ide-bin con ${AUR_HELPER} como ${TARGET_USER}"
                if ! run_as_user "$AUR_HELPER" -S --noconfirm --needed --disable-download-timeout arduino-ide-bin; then
                    warn_msg "No se pudo instalar arduino-ide-bin con ${AUR_HELPER}. El toolchain y arduino-cli siguen listos; instálalo luego con: ${AUR_HELPER} -S arduino-ide-bin"
                    record_manual_error "Falló instalación AUR: ${AUR_HELPER} -S arduino-ide-bin"
                else
                    success_msg "Arduino IDE 2 instalado"
                    setup_wayland_ide_flags
                fi
            else
                info_msg "Omitiendo instalación gráfica de Arduino IDE"
            fi
        else
            warn_msg "No se detectó ayudante AUR (yay/paru) o usuario no-root; se omite Arduino IDE 2 GUI. Instálalo luego con: yay -S arduino-ide-bin"
        fi
    fi
}

setup_wayland_ide_flags() {
    if [[ -z "$TARGET_USER" || -z "$TARGET_HOME" ]]; then
        return 0
    fi
    local flags_file="${TARGET_HOME}/.config/arduino-flags.conf"
    if [[ ! -f "$flags_file" ]]; then
        info_msg "Configurando ${flags_file} para compatibilidad con Wayland/Hyprland"
        if [[ "$DRY_RUN" == true ]]; then
            info_msg "[dry-run] Escribiría --no-sandbox y --ozone-platform-hint=auto en ${flags_file}"
            return 0
        fi
        run_as_user mkdir -p "${TARGET_HOME}/.config"
        printf '%s\n' "--no-sandbox" "--ozone-platform-hint=auto" | run_as_user tee "$flags_file" >/dev/null
        success_msg "Creado ${flags_file}"
    fi
}

install_debian_packages() {
    local base_pkgs=("gcc-avr" "avr-libc" "avrdude" "usbutils" "python3-serial")
    local opt_pkgs=("arduino-cli" "arduino" "arduino-core")
    local to_install=()
    local pkg

    info_msg "Actualizando índice de paquetes apt"
    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get update || error_msg "Error al ejecutar apt-get update"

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

    info_msg "Instalando paquetes apt: ${to_install[*]}"
    if ! run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y "${to_install[@]}"; then
        record_manual_error "apt-get falló para: ${to_install[*]}"
        error_msg "Error al instalar paquetes con apt-get. Detalles guardados en ${ERROR_LOG}."
    fi

    if ! command_exists arduino-cli && command_exists curl; then
        if ask_yes_no "arduino-cli no está en repositorios apt. ¿Instalar binario oficial en /usr/local/bin?"; then
            info_msg "Instalando arduino-cli desde el instalador oficial de Arduino"
            if [[ "$DRY_RUN" == true ]]; then
                run_cmd sh -c 'curl -fsSL https://raw.githubusercontent.com/arduino/arduino-cli/master/install.sh | BINDIR=/usr/local/bin sh'
            else
                if ! curl -fsSL https://raw.githubusercontent.com/arduino/arduino-cli/master/install.sh | BINDIR=/usr/local/bin sh; then
                    warn_msg "No se pudo descargar arduino-cli automáticamente."
                    record_manual_error "Falló el script oficial de arduino-cli"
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

    info_msg "Instalando paquetes dnf: ${pkgs[*]}"
    if ! run_cmd dnf install -y "${pkgs[@]}"; then
        record_manual_error "dnf falló para: ${pkgs[*]}"
        error_msg "Error al instalar paquetes con dnf. Detalles guardados en ${ERROR_LOG}."
    fi

    if ! command_exists arduino-cli && command_exists curl; then
        if ask_yes_no "arduino-cli no está en repositorios dnf. ¿Instalar binario oficial en /usr/local/bin?"; then
            if [[ "$DRY_RUN" == true ]]; then
                run_cmd sh -c 'curl -fsSL https://raw.githubusercontent.com/arduino/arduino-cli/master/install.sh | BINDIR=/usr/local/bin sh'
            else
                curl -fsSL https://raw.githubusercontent.com/arduino/arduino-cli/master/install.sh | BINDIR=/usr/local/bin sh || warn_msg "No se pudo descargar arduino-cli automáticamente."
            fi
        fi
    fi
}

install_suse_packages() {
    local pkgs=("avr-libc" "avrdude" "usbutils")
    local gcc_pkg=""

    run_cmd zypper --non-interactive refresh || error_msg "Error al ejecutar zypper refresh"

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

    info_msg "Instalando paquetes zypper: ${pkgs[*]}"
    if ! run_cmd zypper --non-interactive install -y "${pkgs[@]}"; then
        record_manual_error "zypper falló para: ${pkgs[*]}"
        error_msg "Error al instalar paquetes con zypper. Detalles guardados en ${ERROR_LOG}."
    fi
}

install_dependencies() {
    step_msg "Instalando toolchain y dependencias de Arduino"
    case "$DISTRO_FAMILY" in
        arch)   install_arch_packages ;;
        debian) install_debian_packages ;;
        fedora) install_fedora_packages ;;
        suse)   install_suse_packages ;;
    esac
    success_msg "Dependencias procesadas correctamente"
}

# ------------------------------------------------------------------------------
# Configuración de Grupos Serie y Permisos
# ------------------------------------------------------------------------------
configure_serial_groups() {
    step_msg "Configurando permisos de puertos serie (${SERIAL_GROUP})"

    if ! getent group "$SERIAL_GROUP" >/dev/null 2>&1; then
        info_msg "Creando grupo '${SERIAL_GROUP}'"
        run_cmd groupadd "$SERIAL_GROUP" || error_msg "Error al crear el grupo '${SERIAL_GROUP}'"
    fi

    if [[ -z "$TARGET_USER" ]]; then
        warn_msg "No se detectó usuario destino; omitiendo usermod"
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
        success_msg "El usuario '${TARGET_USER}' ya pertenece a: ${target_groups[*]}"
        return 0
    fi

    local joined_groups
    joined_groups=$(IFS=','; printf '%s' "${missing_groups[*]}")
    info_msg "Añadiendo a '${TARGET_USER}' al grupo(s): ${joined_groups}"
    run_cmd usermod -aG "$joined_groups" "$TARGET_USER" || error_msg "Error al añadir '${TARGET_USER}' a ${joined_groups}"
    success_msg "Usuario '${TARGET_USER}' añadido a: ${joined_groups}"
}

# ------------------------------------------------------------------------------
# Reglas udev
# ------------------------------------------------------------------------------
setup_udev_rules() {
    step_msg "Configurando reglas udev para placas Arduino y microcontroladores"

    local tmp_rules
    tmp_rules=$(mktemp)

    cat <<EOF > "$tmp_rules"
# Reglas udev de Linuxino para Arduino, clones, ESP32, RP2040/RP2350, Teensy y programadores AVR
# Generado automáticamente para el grupo serie: ${SERIAL_GROUP}

# Placas Arduino oficiales (Uno, Mega, Leonardo, Micro, Due, Zero, MKR, Nano Every/33, Uno R4, Giga)
SUBSYSTEM=="tty", ATTRS{idVendor}=="2341", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="tty", ATTRS{idVendor}=="2a03", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="usb", ATTRS{idVendor}=="2341", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"
SUBSYSTEM=="usb", ATTRS{idVendor}=="2a03", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"

# FTDI USB-Serial (Arduino Nano clásico, adaptadores Pro Mini)
SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6010", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6014", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6015", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"

# WCH CH340 / CH341 / CH9102 (clones de Arduino Nano/Uno, ESP8266, ESP32)
SUBSYSTEM=="tty", ATTRS{idVendor}=="1a86", ATTRS{idProduct}=="7523", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="tty", ATTRS{idVendor}=="1a86", ATTRS{idProduct}=="5523", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="tty", ATTRS{idVendor}=="1a86", ATTRS{idProduct}=="55d4", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="tty", ATTRS{idVendor}=="1a86", ATTRS{idProduct}=="55d3", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"

# Silicon Labs CP210x (ESP32, NodeMCU, adaptadores serie)
SUBSYSTEM=="tty", ATTRS{idVendor}=="10c4", ATTRS{idProduct}=="ea60", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="tty", ATTRS{idVendor}=="10c4", ATTRS{idProduct}=="ea70", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"

# Prolific PL2303
SUBSYSTEM=="tty", ATTRS{idVendor}=="067b", ATTRS{idProduct}=="2303", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"

# Espressif USB nativo (ESP32-S2 / S3 / C3 / C6)
SUBSYSTEM=="tty", ATTRS{idVendor}=="303a", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="usb", ATTRS{idVendor}=="303a", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"

# Raspberry Pi Pico / RP2040 / RP2350
SUBSYSTEM=="tty", ATTRS{idVendor}=="2e8a", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="usb", ATTRS{idVendor}=="2e8a", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"

# PJRC Teensy
SUBSYSTEM=="tty", ATTRS{idVendor}=="16c0", ATTRS{idProduct}=="0483", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
SUBSYSTEM=="usb", ATTRS{idVendor}=="16c0", ATTRS{idProduct}=="0478", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"

# Programadores USB AVR (USBasp, AVRISP mkII, Atmel-ICE, USBtinyISP)
SUBSYSTEM=="usb", ATTRS{idVendor}=="16c0", ATTRS{idProduct}=="05dc", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"
SUBSYSTEM=="usb", ATTRS{idVendor}=="03eb", ATTRS{idProduct}=="2104", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"
SUBSYSTEM=="usb", ATTRS{idVendor}=="03eb", ATTRS{idProduct}=="2141", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"
SUBSYSTEM=="usb", ATTRS{idVendor}=="1781", ATTRS{idProduct}=="0c9f", MODE="0660", GROUP="${SERIAL_GROUP}", TAG+="uaccess"
EOF

    if [[ -f "$UDEV_RULES_PATH" ]] && cmp -s "$tmp_rules" "$UDEV_RULES_PATH"; then
        rm -f "$tmp_rules"
        success_msg "Las reglas udev en ${UDEV_RULES_PATH} ya están actualizadas"
        return 0
    fi

    if [[ "$DRY_RUN" == true ]]; then
        rm -f "$tmp_rules"
        info_msg "[dry-run] Escribiría ${UDEV_RULES_PATH} y recargaría las reglas udev"
        return 0
    fi

    install -m 0644 "$tmp_rules" "$UDEV_RULES_PATH"
    rm -f "$tmp_rules"
    success_msg "Archivo ${UDEV_RULES_PATH} creado"

    info_msg "Recargando reglas udev para subsistemas tty y usb"
    udevadm control --reload-rules || error_msg "Error al recargar reglas udev"
    udevadm trigger --subsystem-match=tty --subsystem-match=usb || warn_msg "udevadm trigger devolvió un aviso; desconecta y vuelve a conectar la placa si ya estaba conectada"
    success_msg "Reglas udev recargadas correctamente"
}

# ------------------------------------------------------------------------------
# Mitigación de Conflictos con BRLTTY
# ------------------------------------------------------------------------------
disable_brltty() {
    step_msg "Comprobando conflictos con BRLTTY"

    if ! command_exists systemctl; then
        info_msg "systemctl no está disponible; omitiendo comprobación de BRLTTY"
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
        success_msg "BRLTTY no está instalado — sin conflictos USB serie"
        return 0
    fi

    info_msg "BRLTTY (daemon para lectores braille) suele apropiarse de puertos USB-serie CH340/FTDI usados por Arduino."
    if ! ask_yes_no "¿Deshabilitar y enmascarar los servicios de BRLTTY para evitar conflictos?"; then
        info_msg "Manteniendo la configuración actual de BRLTTY"
        return 0
    fi

    for unit in "${detected_units[@]}"; do
        run_cmd systemctl stop "$unit" 2>/dev/null || true
        run_cmd systemctl disable "$unit" 2>/dev/null || true
        run_cmd systemctl mask "$unit" 2>/dev/null || true
    done

    local instance
    while IFS= read -r instance; do
        [[ -n "$instance" ]] && run_cmd systemctl stop "$instance" 2>/dev/null || true
    done < <(systemctl list-units 'brltty@*.service' --state=active --no-legend --plain 2>/dev/null | awk '{print $1}')

    success_msg "Servicios BRLTTY deshabilitados y enmascarados"
}

# ------------------------------------------------------------------------------
# Inicialización de arduino-cli y Core AVR
# ------------------------------------------------------------------------------
setup_arduino_cli_core() {
    if [[ "$INSTALL_AVR_CORE" == false ]]; then
        return 0
    fi

    if ! command_exists arduino-cli || [[ -z "$TARGET_USER" ]]; then
        return 0
    fi

    step_msg "Configurando arduino-cli y core de placas AVR"

    if [[ ! -f "${TARGET_HOME}/.arduino15/arduino-cli.yaml" ]]; then
        info_msg "Inicializando configuración de arduino-cli para ${TARGET_USER}"
        run_as_user arduino-cli config init --overwrite >/dev/null 2>&1 || run_as_user arduino-cli config init || true
    fi

    if [[ "$DRY_RUN" == false ]] && run_as_user arduino-cli core list 2>/dev/null | grep -q '^arduino:avr\b'; then
        success_msg "El core arduino:avr ya está instalado"
        return 0
    fi

    if ask_yes_no "¿Actualizar índice de arduino-cli e instalar el core 'arduino:avr' (Uno/Nano/Mega)?"; then
        info_msg "Actualizando índice e instalando arduino:avr"
        if ! run_as_user arduino-cli core update-index || ! run_as_user arduino-cli core install arduino:avr; then
            warn_msg "No se pudo instalar el core arduino:avr (verifica tu conexión). Ejecuta luego: arduino-cli core update-index && arduino-cli core install arduino:avr"
            record_manual_error "Falló arduino-cli core install arduino:avr"
        else
            success_msg "Core arduino:avr instalado y listo"
        fi
    else
        info_msg "Omitiendo instalación del core arduino:avr"
    fi
}

# ------------------------------------------------------------------------------
# Resumen de Verificación
# ------------------------------------------------------------------------------
print_summary() {
    step_msg "Resumen de Verificación"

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
        success_msg "Arduino IDE: instalado"
    fi
    if [[ -f "$UDEV_RULES_PATH" ]]; then
        success_msg "Reglas udev: ${UDEV_RULES_PATH}"
    fi
    if [[ -n "$TARGET_USER" ]]; then
        info_msg "Grupos de ${TARGET_USER}: $(id -nG "$TARGET_USER")"
    fi

    if (( ${#WARNINGS[@]} > 0 )); then
        printf '\n%b[!] Avisos durante la configuración:%b\n' "${YELLOW}" "${NC}"
        local w
        for w in "${WARNINGS[@]}"; do
            printf '    - %s\n' "$w"
        done
    fi

    printf '\n'
    success_msg "¡Configuración completada! Conecta tu placa Arduino (cierra sesión y vuelve a entrar, o usa 'newgrp ${SERIAL_GROUP}' en terminales abiertas)."
}

main() {
    parse_args "$@"
    ensure_privileges "$@"

    step_msg "Linuxino v${SCRIPT_VERSION} - Configuración de Arduino"
    detect_distro
    resolve_target_user

    if ! ask_yes_no "¿Continuar con la configuración de Arduino para ${DISTRO_ID:-linux}?"; then
        info_msg "Operación cancelada por el usuario."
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
