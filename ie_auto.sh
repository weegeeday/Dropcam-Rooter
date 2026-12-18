#!/bin/sh

# Hardware version: 1 and 2 are the Dropcam HD, 3 is the Dropcam Pro v3.
HWVER=1
if [ -f /mnt/dropcam/hwver ]; then
  HWVER=$(tr -d "[:space:]" < /mnt/dropcam/hwver)
fi

# Start telnetd on standard port with shell login
/usr/sbin/telnetd -l /bin/sh &

# Generate SSH host key if it doesn't exist, then start dropbear
if [ ! -f /mnt/dropcam/dropbear_host_key ]; then
  /bin/dropbearkey -t rsa -f /mnt/dropcam/dropbear_host_key
fi
/sbin/dropbear -B -r /mnt/dropcam/dropbear_host_key

# Pro v3 (hwver 3) only: USB Ethernet setup that survives the stock
# firmware's switch to the mass-storage gadget. Every other hwver,
# including the Dropcam HD (1 and 2), keeps the upstream commands below.
if [ "$HWVER" = "3" ]; then
  # The RAM kernel used while flashing has g_ether built in, so usb0 already
  # exists there. The stock kernel brings up the mass-storage gadget instead
  # ("Nest Cam Setup"), and bootstrap.sh may load that gadget again after this
  # hook returns. Free the USB device controller, bind g_ether, and keep
  # 192.168.75.2 on usb0.
  setup_usb_ether() {
    kver=$(uname -r)
    ko=""
    for f in \
      "/lib/modules/$kver/kernel/drivers/usb/gadget/g_ether.ko" \
      "/lib/modules/$kver/extra/g_ether.ko" \
      "/lib/modules/$kver/g_ether.ko"
    do
      if [ -f "$f" ]; then
        ko=$f
        break
      fi
    done
    if [ -z "$ko" ] && command -v find >/dev/null 2>&1; then
      ko=$(find "/lib/modules/$kver" -name 'g_ether.ko' 2>/dev/null | head -n 1)
    fi

    if [ ! -e /sys/class/net/usb0 ]; then
      echo "gadget modules:" >>/tmp/usb-ether.log
      ls "/lib/modules/$kver/kernel/drivers/usb/gadget" >>/tmp/usb-ether.log 2>&1
      if [ -n "$ko" ]; then
        # Only drop the setup disk when g_ether.ko is actually present.
        rmmod g_file_storage 2>/dev/null
        rmmod g_mass_storage 2>/dev/null
        insmod "$ko" >>/tmp/usb-ether.log 2>&1 || modprobe g_ether >>/tmp/usb-ether.log 2>&1
      elif ! modprobe g_ether >>/tmp/usb-ether.log 2>&1; then
        echo "g_ether not available" >>/tmp/usb-ether.log
        return 1
      fi
    fi

    i=0
    while [ ! -e /sys/class/net/usb0 ]; do
      i=$((i + 1))
      if [ "$i" -ge 10 ]; then
        echo "usb0 did not appear" >>/tmp/usb-ether.log
        return 1
      fi
      sleep 1
    done

    if ! ifconfig usb0 192.168.75.2 netmask 255.255.255.0 up; then
      echo "usb0 configuration failed" >>/tmp/usb-ether.log
      return 1
    fi
    echo "configured 192.168.75.2" >>/tmp/usb-ether.log
  }

  usb_ether_ready() {
    state=$(ifconfig usb0 2>/dev/null) || return 1
    printf '%s\n' "$state" | grep -Eq 'inet (addr:)?192[.]168[.]75[.]2[[:space:]]' &&
      printf '%s\n' "$state" | grep -Eq '(Mask:|netmask +)255[.]255[.]255[.]0([[:space:]]|$)' &&
      printf '%s\n' "$state" | grep -Eq '(^|[<,[:space:]])UP([,>[:space:]]|$)'
  }

  setup_usb_ether

  # bootstrap.sh loads mass storage after this hook returns. Re-apply the
  # address for about a minute so that later step cannot keep the port.
  (
    n=0
    while [ "$n" -lt 12 ]; do
      n=$((n + 1))
      sleep 5
      if ! usb_ether_ready; then
        setup_usb_ether
      fi
    done
  ) &
else
# Enable USB Ethernet interface for local diagnostics over USB cable
modprobe g_ether
ifconfig usb0 192.168.75.2 up
fi

# Create a dummy connect script that sleeps forever to avoid CPU load
cat << 'EOF' > /tmp/dummy_connect
#!/bin/sh
while true; do
  sleep 3600
done
EOF
chmod +x /tmp/dummy_connect

# Bind-mount the dummy script over the stock Nest connect client
mount -o bind /tmp/dummy_connect /usr/bin/connect

# Locate and wrap wpa_supplicant to strip the blocking -W flag dynamically on boot
if [ -f /sbin/wpa_supplicant ]; then
  WPA_PATH="/sbin/wpa_supplicant"
elif [ -f /usr/sbin/wpa_supplicant ]; then
  WPA_PATH="/usr/sbin/wpa_supplicant"
else
  WPA_PATH="/usr/bin/wpa_supplicant"
fi

cp "$WPA_PATH" /tmp/wpa_supplicant_real
cat << 'EOF' > /tmp/wpa_supplicant_wrapper
#!/bin/sh
ARGS=""
for arg in "$@"; do
  if [ "$arg" != "-W" ]; then
    ARGS="$ARGS \"$arg\""
  fi
done
eval "/tmp/wpa_supplicant_real $ARGS"
EOF
chmod +x /tmp/wpa_supplicant_wrapper

# Bind-mount our wrapper over the system binary path
mount -o bind /tmp/wpa_supplicant_wrapper "$WPA_PATH"

# Run all blocking operations and loops in the background so bootstrap.sh doesn't hang
(
  # Wait for the wlan0 interface to appear
  while [ ! -e /sys/class/net/wlan0 ]; do
    sleep 0.5
  done

  if [ "$HWVER" = "3" ]; then
    # The ath6kl interface can sit IFF_DOWN (wpa_state=INTERFACE_DISABLED).
    # wpa_supplicant will not associate until it is brought up.
    ifconfig wlan0 up
  fi

  # Disable Wi-Fi power saving mode
  iw dev wlan0 set power_save off

  if [ "$HWVER" = "3" ]; then
    # bootstrap.sh starts wpa_supplicant after this hook returns. Start one
    # here only if that has not happened yet.
    if ! pidof wpa_supplicant >/dev/null 2>&1 && ! pidof wpa_supplicant_real >/dev/null 2>&1; then
      wpa_supplicant -iwlan0 -c/mnt/dropcam/wpa_supplicant.conf -Dnl80211 -B
    fi
  else
    # Start wpa_supplicant manually since we neutered connect and a5s_boot.sh
    wpa_supplicant -iwlan0 -c/mnt/dropcam/wpa_supplicant.conf -Dnl80211 -B
  fi

  # Request IP via DHCP once wpa_supplicant connects
  udhcpc -i wlan0 -b -R

  # Feed watchdog in a loop to keep the device alive
  while true; do
    echo '0' > /dev/watchdog
    if [ "$HWVER" = "3" ]; then
      # If the radio is disabled again, bring it back and ask the
      # supplicant to reconnect.
      if ! ifconfig wlan0 2>/dev/null | grep -q 'UP '; then
        ifconfig wlan0 up
        iw dev wlan0 set power_save off
        wpa_cli -i wlan0 -p /var/run/wpa_supplicant reconnect >/dev/null 2>&1
      fi
    fi
    sleep 10
  done
) &
