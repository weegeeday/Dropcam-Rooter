# Dropcam A5s "Coconut" Local Rooting Toolchain

This repository contains scripts and utilities to permanently root, jailbreak, and manage legacy Ambarella A5s-based Dropcam devices (such as the Dropcam 2013) over USB without soldering. 

This is achieved by booting a temporary Linux kernel into RAM to dump the writeable configuration partition, patching it to include custom startup hooks (`ie_auto.sh`), and flashing it back.

If you're looking for software to use your dropcam after its been rooted, check out [droprcam](https://github.com/weegeeday/Droprcam). Turns it into a regular ip camera.

## Repository Contents

*   **setup.sh**: Host setup script. Resolves compiler and library dependencies, clones the underlying boot toolchain, and prepares the bootstrap files.
*   **root_camera.sh**: The automated jailbreak utility. Walks you through booting, dumping the stock configuration, patching the filesystem, and flashing the update.
*   **rooted_toolkit.sh**: Post-jailbreak management script. Used to open shells, modify Wi-Fi credentials, or push boot script updates to already rooted cameras.
*   **ie_auto.sh**: The custom startup script template injected into the camera's configuration partition.
*   **HOWTO.md**: Step-by-step instructions for physical preparation, booting, and flashing the camera.
*   **wiki/**: Directory containing in-depth architectural details, FAQs, and troubleshooting documentation.

## Requirements

### Host System
*   A Linux host system such as Debian, Ubuntu, Pop!_OS, or Fedora.
*   A functional compiler and standard build tools (`gcc`, `make`, `git`).
*   Linux networking tools (`iproute2`, `socat`, `ping`). Host transfers require interface binding and an IPv4 peer restriction. The scripts stop if these checks cannot be enforced. There is no wildcard listener fallback.
*   Python 3 and `pip` (to install the `jefferson` JFFS2 filesystem extractor).

### Target Hardware
*   An Ambarella A5s-based Dropcam, including the legacy Dropcam Pro hardware revision 3.
*   A Micro-USB cable connected directly to the host PC.
*   Physical access to the camera's bootloader button.

## Host network and configuration safety

The USB paths require a verified direct route through an isolated Linux USB Ethernet gadget, with exactly one owner of the expected host address and prefix. If no verified route exists yet and a single unconfigured, isolated USB gadget is detected (no default route, no global IPv4 address, and no host address conflict), the scripts offer to unmanage it in NetworkManager and assign the expected host address after confirmation, then re-verify the route before proceeding. They never modify PCI/Wi-Fi adapters, default-route interfaces, or interfaces that already carry a global IPv4 address. Renamed host interfaces are supported. Set `DROPCAM_USB_IFACE` to restrict selection to one interface. A default-route interface is always rejected.

The full installer checks for existing startup hooks, account overrides, access keys, missing or unsupported hardware versions and unsafe configuration paths. If an already-rooted or Droprcam-managed configuration is detected, it warns and requires typing `OVERWRITE` before continuing (offline `--inspect` always refuses). It saves each original dump in a separate private directory. Protect that directory and keep an independent backup. These files can contain credentials. The raw image clears the root password and starts an unauthenticated network shell. Never expose it to an untrusted network.

`root_camera.sh --inspect <extracted-directory>` runs only the local configuration checks. It requires a supported hardware version and some device-specific evidence, a nonempty regular `softmac` or `bpcmap.bin` file. This conservative check rejects unfamiliar layouts. It does not prove that the extraction is complete or that recovery will work. No device is contacted or file modified by inspection.

## Dropcam Pro v3

Before rebuilding an image, the host requires exactly one `mtd9` entry named `adc` in `/proc/mtd` (3 MiB with 128 KiB erase blocks) and measures usable capacity via `/sys/class/mtd/mtd9/bad_blocks` or BusyBox `nanddump --bb=skipbad` (used on older RAM kernels like Linux 2.6.38). The JFFS2 image is padded to the verified usable byte count so normal NAND bad blocks do not overflow `nandwrite`; missing, invalid, or severely degraded flash metadata blocks the operation. Usable capacity checks cannot guarantee that a later erase or write will succeed. It waits for the transfer to finish and rejects short or oversized dumps. Both transfer directions have a deadline.

The boot script reads `/mnt/dropcam/hwver`. The USB and Wi-Fi changes below run only on hardware version 3. Hardware versions 1 and 2 (Dropcam HD) run the original boot script commands.

On a normal boot, the stock firmware can claim the USB port for the “Nest Cam Setup” disk. When the Ethernet gadget driver is available, the startup hook configures `usb0` at `192.168.75.2/24` and rechecks it during startup. USB driver diagnostics are in `/tmp/usb-ether.log` on the camera.

The hook brings up `wlan0` before Wi-Fi association, checks for an existing supplicant, and requests reconnection if the interface goes down again. Droprcam’s installer adds its own supervisor. The raw hook remains compatible with older HD installers. On cameras already managed by Droprcam, rerun its matching installer to update startup settings. The toolkit refuses to overwrite a managed hook.

## Flash safety check

On every camera model the host checks the original and rebuilt sizes. It compares the original SHA-256 digest with the camera at capture, checks the backup and camera again before upload, and requires another match immediately before erase. The replacement has a separate SHA-256 check. Missing or different evidence stops the update. These comparisons detect changed contents. They cannot distinguish devices with byte-identical partitions.

Host listeners bind to the routed interface and its exact IPv4 address, and accept a single expected peer address. This limits exposure on multihomed hosts. It provides neither encryption nor peer authentication. Keep the link isolated.

The camera must provide `sha256sum`. Success requires acknowledgement of erase, write and sync. If the result is uncertain, keep power connected and verify the device state before any retry.

## Documentation Quick Links

*   For physical preparation and step-by-step jailbreaking instructions, see [HOWTO.md](HOWTO.md).
*   For questions regarding hardware support, RTSP, and offline behavior, see [wiki/FAQ.md](wiki/FAQ.md).
*   For interface problems, connection dropouts, or driver binding errors, see [wiki/Troubleshooting.md](wiki/Troubleshooting.md).
*   For details on the jailbreak mechanics and firmware layouts, see [wiki/Jailbreak-Mechanics.md](wiki/Jailbreak-Mechanics.md).

## Credits and Special Thanks

*   **evilwombat**: Author of [gopro-usb-tools](https://github.com/evilwombat/gopro-usb-tools), providing the critical bootloader capabilities, RAM bootstrap files, and USB memory loader interface.
*   **Kris Brosch (Include Security)**: For the pioneering hardware reverse-engineering research and documentation on the Dropcam's board layout, boot behavior, and serial command interface, which provided the foundational architecture knowledge for this project. Detailed in their [Include Security Blog Post](https://blog.includesecurity.com/2014/04/reversing-the-dropcam-part-2-rooting-your-dropcam/).
*   **[lispmeister](https://github.com/lispmeister)** — Contributed Dropcam Pro v3 support, including hardware-specific initialization, USB Ethernet recovery, Wi-Fi stability improvements, and flash safety checks.
*   **Gemini**: Doing so much of the work, and helping out. 
