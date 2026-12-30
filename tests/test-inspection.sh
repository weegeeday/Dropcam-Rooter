#!/bin/bash
# Exercise offline inspection and a refused full install in an isolated tree.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tree=$work/extracted
mkdir "$tree"
reject() {
    if "$@" >/dev/null 2>&1; then echo "Unexpected success: $*" >&2; exit 1; fi
}
inspect() { bash ./root_camera.sh --inspect "$tree" </dev/null; }
reject inspect
for model in '' 0 4 33 '1 2' $'3\n1'; do
    echo "$model" > "$tree/hwver"
    reject inspect
done
echo 3 > "$tree/hwver"
reject inspect
touch "$tree/softmac"
reject inspect
echo calibration > "$tree/bpcmap.bin"
inspect >/dev/null
rm "$tree/bpcmap.bin"
echo identity > "$tree/softmac"
for model in 1 2 3; do
    echo "$model" > "$tree/hwver"
    inspect >/dev/null
done
for marker in ie_auto.sh ie_auto.sh.pre-droprcam shadow passwd authorized_keys .ssh \
              dropbear_host_key dropbear_ed25519_host_key droprcam usb-telnet dropbearmulti; do
    echo keep > "$tree/$marker"
    reject inspect
    grep -qx keep "$tree/$marker"
    rm "$tree/$marker"
done
for name in ie_auto.sh wpa_supplicant.conf shadow; do
    ln -s nowhere "$tree/$name"
    reject inspect
    rm "$tree/$name"
done
ln "$tree/hwver" "$tree/wpa_supplicant.conf"
reject inspect
rm "$tree/wpa_supplicant.conf"

# Prompted re-root mode allows overwriting existing files only on exact OVERWRITE,
# while still refusing offline --inspect, EOF, wrong confirmation, and symlinks.
(
    # shellcheck source=flash-safety.sh
    source ./flash-safety.sh
    echo '# existing hook' > "$tree/ie_auto.sh"
    reject check_stock_tree "$tree"
    reject check_stock_tree --prompt-existing "$tree" </dev/null
    reject check_stock_tree --prompt-existing "$tree" <<<yes
    check_stock_tree --prompt-existing "$tree" <<<OVERWRITE
    rm "$tree/ie_auto.sh"
    ln -s nowhere "$tree/ie_auto.sh"
    reject check_stock_tree --prompt-existing "$tree" <<<OVERWRITE
    rm "$tree/ie_auto.sh"
)

# Test the real host selectors against synthetic sysfs, never the host network.
cp root_camera.sh rooted_toolkit.sh flash-safety.sh "$work"
sed "s|/sys/class/net|$work/net|g" host-usb.sh > "$work/host-usb.sh"
cd "$work"
for iface in enp3s0 usb0 enx001122334455; do
    mkdir -p "net/$iface/device"
    bus=usb
    if [[ $iface == enp3s0 ]]; then bus=pci; fi
    ln -s "$bus" "net/$iface/device/subsystem"
    ln -s cdc_ether "net/$iface/device/driver"
done
cat > ip <<'STUB'
#!/bin/bash
case "$*" in
    *"route get"*) echo "$CAM dev $DEV src $HOST" ;;
    *"route show default"*) echo "$DEFAULT_ROUTE" ;;
    *"addr show"*)
        echo "2: $DEV inet $ADDRESS scope global $DEV"
        if [[ $DUPLICATE == yes ]]; then echo "3: enp3s0 inet $ADDRESS scope global enp3s0"; fi ;;
    *) touch forbidden; exit 1 ;;
esac
STUB
for command in sudo nmcli telnet nc socat mkfs.jffs2; do
    printf '#!/bin/sh\ntouch forbidden\nexit 1\n' > "$command"
    chmod +x "$command"
done
printf '#!/bin/sh\nexit 0\n' > ping
cp ping sleep
chmod +x ip ping sleep
export PATH="$work:$PATH" DEV=enp3s0 HOST=10.9.9.2 CAM=10.9.9.1 ADDRESS=10.9.9.2/24
export DEFAULT_ROUTE="" DUPLICATE=no DROPCAM_USB_IFACE=""
# shellcheck source=host-usb.sh
source ./host-usb.sh
route_ok() { verified_usb_route "$CAM" "$HOST"; }
reject route_ok
reject bash ./root_camera.sh <<<2
DEV=enx001122334455
[[ $(route_ok) == "$DEV" ]]
DROPCAM_USB_IFACE=usb0 reject route_ok
DEFAULT_ROUTE=default reject route_ok
DUPLICATE=yes reject route_ok
ADDRESS=10.9.9.20/24 reject route_ok
ADDRESS=10.9.9.2/16 reject route_ok
CAM=192.168.75.2 HOST=192.168.75.1 ADDRESS=192.168.75.10/24 reject bash ./rooted_toolkit.sh <<<1

# Only the read side exists in this fixture. A managed tree must stop the
# full installer before credentials, image construction or any write.
mkdir gopro-usb-tools
echo original > gopro-usb-tools/adc_stock.bin
cat > transfer.sh <<'STUB'
stop_listener() { :; }
remote_checked() { echo 'mtd9: 00300000 00020000 "adc"'; echo ADC_BAD_BLOCKS=0; }
STUB
cat >> flash-safety.sh <<'STUB'
receive_dump() { echo retained > "$1"; }
install_image() { touch forbidden; exit 1; }
STUB
cat > jefferson <<'STUB'
#!/bin/sh
mkdir "$2"
echo 3 > "$2/hwver"
echo '# /root/droprcam' > "$2/ie_auto.sh"
STUB
chmod +x jefferson
for _ in 1 2; do
    if bash root_camera.sh <<<2 >result 2>&1; then exit 1; fi
    grep -q 'Existing access or startup configuration' result
done
runs=(gopro-usb-tools/.adc_stock.*)
[[ ${#runs[@]} == 2 && ! -e forbidden ]]
grep -qx original gopro-usb-tools/adc_stock.bin
for run in "${runs[@]}"; do
    grep -qx retained "$run/adc_stock.bin"
    [[ $(stat -c %a "$run") == 700 && $(stat -c %a "$run/adc_stock.bin") == 400 ]]
    grep -qx '# /root/droprcam' "$run/adc_extracted/ie_auto.sh"
    [[ ! -e $run/adc_extracted/shadow && ! -e $run/adc_extracted/wpa_supplicant.conf ]]
done

# Test safe auto-configuration of unconfigured, isolated USB Ethernet gadgets.
mkdir -p "$work/autoconf/net/enp3s0/device" "$work/autoconf/net/usb0/device" "$work/autoconf/net/enx001122334455/device"
ln -s pci "$work/autoconf/net/enp3s0/device/subsystem"
ln -s cdc_ether "$work/autoconf/net/enp3s0/device/driver"
for iface in usb0 enx001122334455; do
    ln -s usb "$work/autoconf/net/$iface/device/subsystem"
    ln -s cdc_subset "$work/autoconf/net/$iface/device/driver"
done
sed "s|/sys/class/net|$work/autoconf/net|g" "$OLDPWD/host-usb.sh" > "$work/autoconf/host-usb.sh"
mkdir -p "$work/autoconf/bin"
cat > "$work/autoconf/bin/sudo" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$AUTOCONF_LOG"
"$@"
STUB
cat > "$work/autoconf/bin/nmcli" <<'STUB'
#!/bin/bash
exit 0
STUB
cat > "$work/autoconf/bin/ip" <<'STUB'
#!/bin/bash
case "$*" in
    *"route get"*)
        if [[ -f "$AUTOCONF_STATE/ip" ]]; then
            read -r dev addr < "$AUTOCONF_STATE/ip"
            echo "$CAM dev $dev src ${addr%/*}"
        else
            echo "$CAM via 192.168.1.1 dev enp3s0 src 192.168.1.10"
        fi ;;
    *"route show default"*)
        echo "${DEFAULT_ROUTE:-}" ;;
    *"addr show"*)
        echo "2: enp3s0 inet 192.168.1.10/24 scope global enp3s0"
        if [[ -n ${LINK_LOCAL_USB:-} ]]; then
            echo "3: usb0 inet 169.254.10.20/16 scope link usb0"
        fi
        if [[ -n ${GLOBAL_ENX:-} ]]; then
            echo "4: enx001122334455 inet $GLOBAL_ENX scope global enx001122334455"
        fi
        if [[ -f "$AUTOCONF_STATE/ip" ]]; then
            read -r dev addr < "$AUTOCONF_STATE/ip"
            echo "5: $dev inet $addr scope global $dev"
        fi ;;
    "link set "*" up")
        exit 0 ;;
    "addr replace "*" dev "*)
        printf '%s %s\n' "$5" "$3" > "$AUTOCONF_STATE/ip" ;;
    *) exit 1 ;;
esac
STUB
cp "$work/sleep" "$work/autoconf/bin/sleep"
chmod +x "$work/autoconf/bin/"{sudo,nmcli,ip,sleep}
(
    export PATH="$work/autoconf/bin:$PATH"
    export AUTOCONF_STATE="$work/autoconf/state"
    export AUTOCONF_LOG="$work/autoconf/actions.log"
    export CAM=10.9.9.1 LINK_LOCAL_USB=yes GLOBAL_ENX="" DEFAULT_ROUTE="" DROPCAM_USB_IFACE=""
    mkdir -p "$AUTOCONF_STATE"
    # shellcheck source=host-usb.sh
    source "$work/autoconf/host-usb.sh"
    # Multiple unconfigured USB gadgets must refuse to guess without DROPCAM_USB_IFACE.
    : > "$AUTOCONF_LOG"
    reject ensure_usb_route 10.9.9.1 10.9.9.2 1 <<<y
    [[ ! -s $AUTOCONF_LOG ]]
    # Declining the prompt or EOF must leave host networking untouched.
    GLOBAL_ENX=192.168.50.10/24
    reject ensure_usb_route 10.9.9.1 10.9.9.2 1 <<<n
    reject ensure_usb_route 10.9.9.1 10.9.9.2 1 </dev/null
    [[ ! -s $AUTOCONF_LOG ]]
    # Host address conflict on another interface must refuse auto-configuration.
    GLOBAL_ENX=10.9.9.2/24
    reject ensure_usb_route 10.9.9.1 10.9.9.2 1 <<<y
    [[ ! -s $AUTOCONF_LOG ]]
    # Confirming with a single unconfigured isolated USB gadget (even with link-local) succeeds.
    GLOBAL_ENX=192.168.50.10/24
    [[ $(ensure_usb_route 10.9.9.1 10.9.9.2 1 <<<y) == usb0 ]]
    grep -Fxq 'nmcli device set usb0 managed no' "$AUTOCONF_LOG"
    grep -Fxq 'ip link set usb0 up' "$AUTOCONF_LOG"
    grep -Fxq 'ip addr replace 10.9.9.2/24 dev usb0' "$AUTOCONF_LOG"
    # Already-configured route must succeed with zero host modifications.
    : > "$AUTOCONF_LOG"
    [[ $(ensure_usb_route 10.9.9.1 10.9.9.2 1 </dev/null) == usb0 ]]
    [[ ! -s $AUTOCONF_LOG ]]
    # DROPCAM_USB_IFACE disambiguates when multiple unconfigured USB gadgets exist.
    rm -f "$AUTOCONF_STATE/ip"
    GLOBAL_ENX="" DROPCAM_USB_IFACE=enx001122334455
    : > "$AUTOCONF_LOG"
    [[ $(ensure_usb_route 10.9.9.1 10.9.9.2 1 <<<y) == enx001122334455 ]]
    grep -Fxq 'ip addr replace 10.9.9.2/24 dev enx001122334455' "$AUTOCONF_LOG"
)
echo "Offline configuration, managed reinstall and host network checks passed"
