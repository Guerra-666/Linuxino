# Linuxino: Automatic Arduino Environment Setup on Linux

**Linuxino** automates the full setup of the **Arduino** development environment on modern Linux distributions—including **Omarchy (v4+)**, **Arch Linux**, **Debian/Ubuntu**, **Fedora**, and **openSUSE**. It installs the AVR toolchain and `arduino-cli` (plus Arduino IDE 2 where available), configures distro-accurate serial permissions (`uucp` or `dialout`), creates comprehensive `udev` rules with `uaccess`, prevents ModemManager/BRLTTY conflicts, and initializes the `arduino:avr` board core.

## Features

- **Multi-distribution & Omarchy 4 ready**:
  - **Omarchy / Arch Linux & derivatives** (`pacman` + `yay`/`paru` for `arduino-ide-bin`, automatic `uucp` & `lock` serial group detection).
  - **Debian / Ubuntu / Mint / Pop!_OS** (`apt-get` + official `arduino-cli` fallback, `dialout` group).
  - **Fedora / RHEL** (`dnf`, `dialout` group).
  - **openSUSE** (`zypper`, `dialout` group).
- **Idempotent & fast**: Skips already-installed packages, existing group memberships, and unchanged `udev` rules.
- **Comprehensive `udev` rules (`/etc/udev/rules.d/99-arduino.rules`)**:
  - Official Arduino boards (`2341`, `2a03`), FTDI, WCH CH340/CH341/CH9102, Silicon Labs CP210x, Prolific PL2303, Espressif native USB (ESP32-S2/S3/C3/C6), Raspberry Pi Pico (RP2040/RP2350), PJRC Teensy, and AVR USB programmers (`USBasp`, `AVRISP mkII`, `Atmel-ICE`, `USBtinyISP`).
  - Sets `TAG+="uaccess"` and `ENV{ID_MM_DEVICE_IGNORE}="1"` so desktop apps get immediate access and ModemManager does not hijack CDC-ACM boards.
- **Smart BRLTTY conflict mitigation**: Only prompts/acts if BRLTTY services are actually present, disabling and masking `brltty.service`, `brltty-udev.service`, and `brltty.path`.
- **Automation flags**: Supports `-y`/`--yes`, `--cli-only`, `--no-core`, `--user`, and `--dry-run`.

## Usage

### Quick Start (Clone & Run)

```bash
git clone https://github.com/Guerra-666/Linuxino.git
cd Linuxino
sudo ./Linuxino.sh -y
```

> **Note:** For Spanish, run `sudo ./Linuxino_ES.sh -y`.

### One-Line Remote Execution

```bash
curl -fsSL https://raw.githubusercontent.com/Guerra-666/Linuxino/master/Linuxino.sh | sudo bash -s -- -y
```

### CLI Options

| Flag | Description |
| :--- | :--- |
| `-y`, `--yes` | Non-interactive mode (accepts default options automatically) |
| `--no-ide`, `--cli-only` | Install AVR toolchain + `arduino-cli` + permissions only (skip GUI IDE) |
| `--no-core` | Skip installing the `arduino:avr` board core via `arduino-cli` |
| `--user USER` | Explicitly set target non-root user for groups and `arduino-cli` |
| `--dry-run` | Preview all steps without modifying the system |
| `-h`, `--help` | Display usage information |

### Applying Group Changes

Thanks to `TAG+="uaccess"` in `/etc/udev/rules.d/99-arduino.rules`, desktop applications can access newly plugged boards immediately. For open terminal sessions to pick up the new serial group (`uucp` on Omarchy/Arch, `dialout` on Debian/Fedora/openSUSE), log out and back in or run:

```bash
newgrp uucp   # Omarchy / Arch Linux
# or
newgrp dialout # Debian / Ubuntu / Fedora / openSUSE
```

## Troubleshooting

- If any installation step fails, check `linuxino-errors.txt` in the working directory for details.
- Verify your board appears under `/dev/ttyUSB*` or `/dev/ttyACM*` after plugging it in (`arduino-cli board list`).

## License

This project is licensed under the [MIT License](https://opensource.org/licenses/MIT).
