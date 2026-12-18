#!/bin/bash
set -e

echo "============================================="
echo "  Dropcam A5s 'Coconut' Rooted Toolkit       "
echo "============================================="

# 1. Choose connection method
echo "How is the camera connected?"
echo "  1) Over USB cable (Static IP: 192.168.75.2)"
echo "  2) Over Wi-Fi (Custom IP)"
read -r -p "Select option [1/2]: " CONN_OPTION

if [ "$CONN_OPTION" = "1" ]; then
    CAMERA_IP="192.168.75.2"
    # shellcheck source=host-usb.sh
    source "$(dirname "$0")/host-usb.sh"
    # shellcheck disable=SC2034 # Pin the transfer listener to this verified device.
    if ! USB_IFACE=$(verified_usb_route "$CAMERA_IP" 192.168.75.1); then
        echo "No verified direct USB route with host address 192.168.75.1/24. Stopping." >&2
        exit 1
    fi
else
    read -r -p "Enter camera's Wi-Fi IP address (e.g. 192.168.1.130): " CAMERA_IP
fi

# 2. Verify connection via ping
echo "[+] Verifying connection to camera at $CAMERA_IP..."
if ! ping -c 1 -W 2 "$CAMERA_IP" &> /dev/null; then
    echo "[!] Error: Camera at $CAMERA_IP is unreachable."
    echo "    Please check physical connections or IP configurations."
    exit 1
fi
echo "  [✓] Camera is online!"

# 3. Toolkit menu
echo ""
echo "=== Actions ==="
echo "  1) Open interactive shell (Telnet/SSH)"
echo "  2) Edit Wi-Fi credentials"
echo "  3) Update boot script (ie_auto.sh)"
read -r -p "Choose action [1/3]: " ACTION_OPTION

if [ "$ACTION_OPTION" = "1" ]; then
    echo "[+] Attempting SSH connection first..."
    if ssh -o ConnectTimeout=3 -o StrictHostKeyChecking=no root@"$CAMERA_IP" 2>/dev/null; then
        echo "[✓] SSH session closed."
    else
        echo "[!] SSH failed or not configured yet. Falling back to Telnet..."
        telnet "$CAMERA_IP" || true
    fi
elif [ "$ACTION_OPTION" = "2" ]; then
    read -r -p "Enter new Wi-Fi SSID: " NEW_SSID
    read -r -s -p "Enter new Wi-Fi Password: " NEW_PASS
    echo

    echo "[+] Writing new Wi-Fi profile to camera..."
    # Generate remote commands
    (
      sleep 2
      echo "cat << 'EOF' > /mnt/dropcam/wpa_supplicant.conf"
      echo "ctrl_interface=/var/run/wpa_supplicant"
      echo "update_config=1"
      echo ""
      echo "network={"
      echo "	ssid=\"$NEW_SSID\""
      echo "	psk=\"$NEW_PASS\""
      echo "	key_mgmt=WPA-PSK"
      echo "}"
      echo "EOF"
      sleep 2
      echo "echo '=== Configuration saved! ==='"
      echo "exit"
    ) | telnet "$CAMERA_IP" || true

    echo "[✓] Wi-Fi credentials updated successfully!"
    echo "    Reboot the camera to connect to the new network."
elif [ "$ACTION_OPTION" = "3" ]; then
    if [ ! -f "ie_auto.sh" ]; then
        echo "[!] Error: 'ie_auto.sh' not found in current directory."
        exit 1
    fi
    
    # Determine host IP based on connection method
    if [ "$CONN_OPTION" = "1" ]; then
        HOST_IP="192.168.75.1"
    else
        # Find host IP associated with the routing interface to the camera
        HOST_IP=$(ip route get "$CAMERA_IP" | grep -oP 'src \K\S+')
    fi

    # shellcheck source=transfer.sh
    source "$(dirname "$0")/transfer.sh"
    trap stop_listener EXIT
    trap 'exit 1' INT TERM HUP
    if ! update_unmanaged_hook "$CAMERA_IP" "$HOST_IP" ie_auto.sh; then
        echo "[!] Cannot safely replace this hook. For managed cameras use the Droprcam installer." >&2
        exit 1
    fi
    echo "[✓] Boot script updated successfully!"
else
    echo "[!] Invalid action selected."
fi
