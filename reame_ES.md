# Linuxino - Configuración Automática del Entorno Arduino en Linux

**Linuxino** automatiza por completo la configuración del entorno de desarrollo **Arduino** en distribuciones Linux modernas, incluyendo **Omarchy (v4+)**, **Arch Linux**, **Debian/Ubuntu**, **Fedora** y **openSUSE**. Instala el toolchain AVR y `arduino-cli` (además de Arduino IDE 2 cuando está disponible), configura automáticamente el grupo serie correcto (`uucp` o `dialout`), crea reglas `udev` completas con `uaccess`, evita conflictos con ModemManager y BRLTTY, e inicializa el core `arduino:avr`.

## Características

- **Soporte multi-distribución y listo para Omarchy 4**:
  - **Omarchy / Arch Linux y derivados** (`pacman` + `yay`/`paru` para `arduino-ide-bin`, detección automática de grupos `uucp` y `lock`).
  - **Debian / Ubuntu / Mint / Pop!_OS** (`apt-get` + respaldo oficial de `arduino-cli`, grupo `dialout`).
  - **Fedora / RHEL** (`dnf`, grupo `dialout`).
  - **openSUSE** (`zypper`, grupo `dialout`).
- **Idempotente y rápido**: Omite paquetes ya instalados, membresías de grupo existentes y reglas `udev` sin cambios.
- **Reglas `udev` completas (`/etc/udev/rules.d/99-arduino.rules`)**:
  - Placas Arduino oficiales (`2341`, `2a03`), FTDI, WCH CH340/CH341/CH9102, Silicon Labs CP210x, Prolific PL2303, Espressif USB nativo (ESP32-S2/S3/C3/C6), Raspberry Pi Pico (RP2040/RP2350), PJRC Teensy y programadores USB AVR (`USBasp`, `AVRISP mkII`, `Atmel-ICE`, `USBtinyISP`).
  - Incluye `TAG+="uaccess"` y `ENV{ID_MM_DEVICE_IGNORE}="1"` para acceso inmediato en sesión gráfica y evitar que ModemManager bloquee placas CDC-ACM.
- **Mitigación inteligente de BRLTTY**: Solo actúa si BRLTTY está instalado o activo, deteniendo y enmascarando `brltty.service`, `brltty-udev.service` y `brltty.path`.
- **Opciones CLI**: Soporta `-y`/`--yes`, `--cli-only`, `--no-core`, `--user` y `--dry-run`.

## Uso

### Inicio Rápido (Clonar y Ejecutar)

```bash
git clone https://github.com/Guerra-666/Linuxino.git
cd Linuxino
sudo ./Linuxino_ES.sh -y
```

> **Nota:** Para la versión en inglés, usa `sudo ./Linuxino.sh -y`.

### Ejecución Remota en Una Línea

```bash
curl -fsSL https://raw.githubusercontent.com/Guerra-666/Linuxino/master/Linuxino_ES.sh | sudo bash -s -- -y
```

### Opciones Disponibles

| Opción | Descripción |
| :--- | :--- |
| `-y`, `--yes` | Modo desatendido (acepta los valores por defecto automáticamente) |
| `--no-ide`, `--cli-only` | Instala solo el toolchain AVR + `arduino-cli` + permisos (sin IDE gráfico) |
| `--no-core` | Omite la instalación del core `arduino:avr` vía `arduino-cli` |
| `--user USUARIO` | Define explícitamente el usuario destino para grupos y `arduino-cli` |
| `--dry-run` | Simula todo el proceso sin modificar el sistema |
| `-h`, `--help` | Muestra la ayuda y sale |

### Aplicar Cambios de Grupo

Gracias a `TAG+="uaccess"` en `/etc/udev/rules.d/99-arduino.rules`, las aplicaciones de escritorio suelen tener acceso inmediato al conectar la placa. Para terminales ya abiertas, cierra sesión y vuelve a entrar, o ejecuta:

```bash
newgrp uucp    # Omarchy / Arch Linux
# o
newgrp dialout # Debian / Ubuntu / Fedora / openSUSE
```

## Solución de Problemas

- Si ocurre algún fallo al instalar paquetes, revisa el archivo `linuxino-errors.txt` en el directorio de ejecución.
- Verifica que tu placa sea detectada en `/dev/ttyUSB*` o `/dev/ttyACM*` ejecutando `arduino-cli board list`.

## Licencia

Este proyecto está licenciado bajo la [MIT License](https://opensource.org/licenses/MIT).
