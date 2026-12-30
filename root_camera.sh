#!/bin/bash
set -e

echo "============================================="
echo "  Dropcam A5s 'Coconut' USB Rooting Utility  "
echo "============================================="

umask 077
script_dir=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=flash-safety.sh
source "$script_dir/flash-safety.sh"
if (( $# )); then
    if [[ $# != 2 || $1 != --inspect ]]; then
        echo "Usage: $0 [--inspect extracted-directory]" >&2
        exit 2
    fi
    check_stock_tree "$2"
    echo "Offline configuration checks passed. Flash layout and usable capacity were not checked."
    exit 0
fi

# Determine path context
if [ -f "../gpboot.c" ]; then
    PARENT_DIR=".."
else
    PARENT_DIR="gopro-usb-tools"
fi

# 2. Boot the camera into RAM first to access the storage
echo ""
echo "=== Step 1: Boot Camera into RAM ==="
echo "Choose an option:"
echo "  1) Boot camera into RAM via USB bootloader (Default)"
echo "  2) Skip bootloader (Camera is already booted in RAM, connect directly)"
read -r -p "Select option [1/2]: " BOOT_OPTION

if [ "$BOOT_OPTION" != "2" ]; then
    while true; do
        echo "1. Connect your Dropcam via USB in Bootloader Mode."
        read -r -p "   Press Enter once connected to start booting..."
        echo "[+] Booting temporary Linux kernel into RAM..."
        
        BOOT_SUCCESS=0
        if [ -f "../gpboot.c" ]; then
            (cd .. && sudo ./gpboot --linux) && BOOT_SUCCESS=1 || BOOT_SUCCESS=0
        else
            (cd gopro-usb-tools && sudo ./gpboot --linux) && BOOT_SUCCESS=1 || BOOT_SUCCESS=0
        fi

        if [ $BOOT_SUCCESS -eq 1 ]; then
            echo "  [✓] Camera booted successfully!"
            break
        fi

        echo ""
        echo "[!] Error: Failed to boot camera (USB device not found or permission issue)."
        read -r -p "Would you like to try again? [y/n]: " TRY_AGAIN
        if [ "$TRY_AGAIN" != "y" ] && [ "$TRY_AGAIN" != "Y" ]; then
            echo "Exiting."
            exit 1
        fi
    done
else
    echo "[+] Skipping bootloader, attempting to connect directly..."
fi

# Require a verified, isolated USB route (offering safe setup if unconfigured).
# shellcheck source=host-usb.sh
source "$script_dir/host-usb.sh"
USB_IFACE=""
if ! USB_IFACE=$(ensure_usb_route "$RAM_CAMERA" 10.9.9.2 30); then
    echo "No verified direct USB route with host address 10.9.9.2/24. Stopping." >&2
    exit 1
fi

# Wait until the camera (10.9.9.1) is pingable
echo "[+] Waiting for camera at 10.9.9.1 to respond to ping..."
PING_RETRIES=20
PING_SUCCESS=0
for ((i=1; i<=PING_RETRIES; i++)); do
    if ping -c 1 -W 1 10.9.9.1 &> /dev/null; then
        echo "  [✓] Camera is online and pingable!"
        PING_SUCCESS=1
        break
    fi
    echo "  ... waiting for link (attempt $i/$PING_RETRIES)"
    sleep 2
done

if [ $PING_SUCCESS -eq 0 ]; then
    echo "[!] Error: Camera at 10.9.9.1 is unreachable."
    echo "    Please verify the network settings on interface $USB_IFACE."
    exit 1
fi

# 3. Verify the actual partition and require a completed transfer.
# shellcheck source=transfer.sh
source "$script_dir/transfer.sh"
run_dir=$(mktemp -d "$PARENT_DIR/.adc_stock.XXXXXXXX")
pending_dump=$run_dir/incomplete
stock=$run_dir/adc_stock.bin
WORKSPACE_DIR=$run_dir/adc_extracted
OUTPUT_DIR=$run_dir/output
trap 'stop_listener; if [[ -e $pending_dump ]]; then unlink "$pending_dump"; fi' EXIT
trap 'exit 1' INT TERM HUP

echo "[+] Checking camera partition..."
remote_checked "$RAM_CAMERA" 15 'test -c /dev/mtd9 || echo ambarella-nand > /sys/bus/platform/drivers/ambarella-nand/bind' >/dev/null
check_geometry
bad_blocks=$(( (PARTITION_BYTES - USABLE_BYTES) / ERASE_BYTES ))
usable_blocks=$(( USABLE_BYTES / ERASE_BYTES ))
echo "  [✓] Verified mtd9 (adc): $usable_blocks/24 usable erase blocks ($bad_blocks bad block(s), $USABLE_BYTES bytes)."
if ! receive_dump "$pending_dump"; then
    echo "[!] Configuration dump failed size, transfer or original checksum verification. Flash was not erased." >&2
    exit 1
fi

mv "$pending_dump" "$stock"
chmod 400 "$stock"
echo "Private original configuration saved at $stock"

# 4. Extract configuration partition template
echo "[+] Extracting stock configuration partition template..."
# Locate or set up jefferson JFFS2 extraction tool
JEFFERSON=$(command -v jefferson || true)
if [ -z "$JEFFERSON" ]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [ -x "$SCRIPT_DIR/venv/bin/jefferson" ]; then
        JEFFERSON="$SCRIPT_DIR/venv/bin/jefferson"
    elif [ -x "$HOME/.local/bin/jefferson" ]; then
        JEFFERSON="$HOME/.local/bin/jefferson"
    elif [ -n "$SUDO_USER" ] && [ -x "/home/$SUDO_USER/.local/bin/jefferson" ]; then
        JEFFERSON="/home/$SUDO_USER/.local/bin/jefferson"
    else
        echo "    Setting up Python virtual environment for jefferson..."
        python3 -m venv "$SCRIPT_DIR/venv"
        "$SCRIPT_DIR/venv/bin/pip" install jefferson
        JEFFERSON="$SCRIPT_DIR/venv/bin/jefferson"
    fi
fi
"$JEFFERSON" -d "$WORKSPACE_DIR" "$stock"

check_stock_tree --prompt-existing "$WORKSPACE_DIR"
echo "The raw image clears the root password and starts an unauthenticated network shell." >&2
read -r -p "Confirm an independent backup and an isolated network by typing CONFIRM: " answer
[[ $answer == CONFIRM ]] || exit 1
read -r -p "Enter your Wi-Fi SSID: " WIFI_SSID
read -r -s -p "Enter your Wi-Fi Password: " WIFI_PASS
echo

# 5. Create modified wpa_supplicant.conf
echo "[+] Configuring Wi-Fi profile..."
rm -f "$WORKSPACE_DIR/wpa_supplicant.conf" "$WORKSPACE_DIR/shadow" "$WORKSPACE_DIR/ie_auto.sh"
cat << EOF > "$WORKSPACE_DIR/wpa_supplicant.conf"
ctrl_interface=/var/run/wpa_supplicant
update_config=1

network={
	ssid="$WIFI_SSID"
	psk="$WIFI_PASS"
	key_mgmt=WPA-PSK
}
EOF

# 6. Create passwordless shadow file
echo "[+] Clearing root password..."
cat << EOF > "$WORKSPACE_DIR/shadow"
root::10933:0:99999:7:::
bin:*:10933:0:99999:7:::
daemon:*:10933:0:99999:7:::
adm:*:10933:0:99999:7:::
lp:*:10933:0:99999:7:::
sync:*:10933:0:99999:7:::
shutdown:*:10933:0:99999:7:::
halt:*:10933:0:99999:7:::
uucp:*:10933:0:99999:7:::
operator:*:10933:0:99999:7:::
nobody:*:10933:0:99999:7:::
default::10933:0:99999:7:::
EOF

# 7. Copy the ie_auto.sh bootloader hook script
echo "[+] Injecting integration engineering execution hook (ie_auto.sh)..."
cp ie_auto.sh "$WORKSPACE_DIR/ie_auto.sh"
chmod +x "$WORKSPACE_DIR/ie_auto.sh"

# 8. Compile the JFFS2 partition image
echo "[+] Compiling new JFFS2 image..."
mkdir -p "$OUTPUT_DIR"
mkfs.jffs2 -d "$WORKSPACE_DIR" -o "$OUTPUT_DIR/adc_new.bin" -e 0x20000 --pad="$USABLE_BYTES" -l
echo "  [✓] Image compiled successfully at: $OUTPUT_DIR/adc_new.bin"

# 9. Check both images and require positive acknowledgements before and after writing.
if [[ $(verified_usb_route "$RAM_CAMERA" 10.9.9.2) != "$USB_IFACE" ]]; then
    echo "USB route changed. Stopping before flash." >&2
    exit 1
fi
echo "[+] Verifying the transfer and updating the configuration partition..."
if ! install_image "$OUTPUT_DIR/adc_new.bin" "$stock"; then
    echo "[!] Update failed. Do not disconnect power." >&2
    exit 1
fi
echo "[✓] Flashing process complete!"
echo "    Please unplug the camera and plug it back in to boot normally."
echo "    The camera will be accessible on your local network at port 23 (Telnet)."

