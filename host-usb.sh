#!/bin/bash
# Host-side checks only. Linux can rename a USB gadget to e.g. enx... .
usb_gadget() {
    local dev=/sys/class/net/$1/device bus driver
    [[ $1 =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || return 1
    bus=$(readlink -f "$dev/subsystem") || return 1
    driver=$(readlink -f "$dev/driver") || return 1
    [[ ${bus##*/} == usb ]] || return 1
    case ${driver##*/} in
        cdc_ether|cdc_subset|cdc_ncm|rndis_host) return 0 ;;
        *) return 1 ;;
    esac
}

usb_isolated() {
    local family routes
    for family in -4 -6; do
        routes=$(ip "$family" route show default dev "$1") || return 1
        [[ -z $routes ]] || return 1
    done
}

# Require a direct route and exactly one owner of the expected host address.
# A default route through an ordinary LAN adapter cannot qualify.
verified_usb_route() {
    local camera=$1 host=$2 route iface addresses
    route=$(ip -4 -o route get to "$camera") || return 1
    iface=$(awk -v dst="$camera" -v src="$host" '
        NR == 1 && $1 == dst && $2 == "dev" {
            for (i=4;i<NF;i++) if ($i=="src" && $(i+1)==src) print $3
        }' <<<"$route") || return 1
    [[ -n $iface && ${DROPCAM_USB_IFACE:-$iface} == "$iface" ]] || return 1
    usb_gadget "$iface" && usb_isolated "$iface" || return 1
    addresses=$(ip -4 -o addr show) || return 1
    awk -v dev="$iface" -v addr="$host" '
        $3 == "inet" {
            split($4, ip, "/")
            if (ip[1] == addr) owners++
            if ($2 == dev && $4 == addr "/24") exact++
            if ($2 == dev && $4 != addr "/24" && /scope global/) other++
        }
        END {exit !(owners == 1 && exact == 1 && !other)}' <<<"$addresses" || return 1
    printf '%s\n' "$iface"
}

# List unconfigured, isolated USB Ethernet gadget candidates when the target
# host address is not already owned by another interface.
unconfigured_usb_gadgets() {
    local host=$1 addresses path iface
    addresses=$(ip -4 -o addr show) || return 1
    if awk -v addr="$host" '$3 == "inet" { split($4, ip, "/"); if (ip[1] == addr) found=1 } END { exit !found }' <<<"$addresses"; then
        return 2
    fi
    for path in /sys/class/net/*; do
        [[ -e $path ]] || continue
        iface=${path##*/}
        [[ ${DROPCAM_USB_IFACE:-$iface} == "$iface" ]] || continue
        if ! usb_gadget "$iface" || ! usb_isolated "$iface"; then
            continue
        fi
        # Never touch interfaces that already carry a global IPv4 address (e.g. USB LAN docks).
        if awk -v dev="$iface" '$2 == dev && $3 == "inet" && /scope global/ { found=1 } END { exit !found }' <<<"$addresses"; then
            continue
        fi
        printf '%s\n' "$iface"
    done
}

configure_usb_gadget() {
    local iface=$1 camera=$2 host=$3 reply verified i
    echo "[+] Detected unconfigured USB Ethernet gadget: $iface" >&2
    if ! read -r -p "Configure $host/24 on $iface (unmanages in NetworkManager, requires sudo)? [Y/n]: " reply; then
        return 1
    fi
    if [[ -n $reply && $reply != [yY] && $reply != [yY][eE][sS] ]]; then
        return 1
    fi
    if command -v nmcli >/dev/null 2>&1; then
        echo "[+] Disabling NetworkManager control on $iface..." >&2
        sudo nmcli device set "$iface" managed no >&2 || true
    fi
    echo "[+] Configuring host IP $host/24 on $iface..." >&2
    sudo ip link set "$iface" up >&2 || return 1
    sudo ip addr replace "$host/24" dev "$iface" >&2 || return 1
    for i in 1 2 3 4 5; do
        if verified=$(verified_usb_route "$camera" "$host"); then
            printf '%s\n' "$verified"
            return 0
        fi
        if ((i < 5)); then
            sleep 1
        fi
    done
    return 1
}

# Wait for an existing verified USB route, or offer to configure a single
# unconfigured, isolated USB Ethernet gadget and verify the resulting route.
ensure_usb_route() {
    local camera=$1 host=$2 wait_seconds=${3:-1}
    local iface output i seen=0 rc
    local -a candidates=()
    for ((i = 0; i < wait_seconds; i++)); do
        if iface=$(verified_usb_route "$camera" "$host"); then
            printf '%s\n' "$iface"
            return 0
        fi
        if output=$(unconfigured_usb_gadgets "$host"); then
            rc=0
        else
            rc=$?
        fi
        candidates=()
        if [[ -n $output ]]; then
            mapfile -t candidates <<<"$output"
        fi
        if ((rc == 2)); then
            seen=0
        elif ((${#candidates[@]} >= 1)); then
            seen=$((seen + 1))
            if ((seen >= 2 || wait_seconds <= 2)); then
                break
            fi
        else
            seen=0
        fi
        if ((i + 1 < wait_seconds)); then
            sleep 1
        fi
    done

    if iface=$(verified_usb_route "$camera" "$host"); then
        printf '%s\n' "$iface"
        return 0
    fi

    if output=$(unconfigured_usb_gadgets "$host"); then
        rc=0
    else
        rc=$?
    fi
    candidates=()
    if [[ -n $output ]]; then
        mapfile -t candidates <<<"$output"
    fi
    if ((rc == 2)); then
        echo "[!] Host address $host is already assigned on another interface." >&2
        return 1
    fi
    if ((${#candidates[@]} > 1)); then
        echo "[!] Multiple unconfigured USB gadget interfaces found: ${candidates[*]}." >&2
        echo "    Set DROPCAM_USB_IFACE=<interface> to select one and retry." >&2
        return 1
    fi
    if ((${#candidates[@]} == 1)); then
        configure_usb_gadget "${candidates[0]}" "$camera" "$host"
        return $?
    fi
    return 1
}
