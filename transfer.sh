#!/bin/bash
# Bash helpers shared by the Rooter and the boot-hook updater.
# A command is successful only when its own final marker is received.
# Never retry a write, even if the acknowledgement is lost.
remote_checked() (
    local host=$1 seconds=$2 command=$3 dir child="" token
    dir=$(mktemp -d) || exit 1
    token="DONE_${BASHPID}_${RANDOM}"
    trap 'if [[ -n $child ]]; then kill -KILL "$child" 2>/dev/null || :; wait "$child" 2>/dev/null || :; fi; rm -rf "$dir"' EXIT
    trap 'exit 1' INT TERM HUP
    mkfifo "$dir/in" || exit 1
    stdbuf -oL telnet "$host" <"$dir/in" >"$dir/out" 2>&1 &
    child=$!
    exec 5>"$dir/in"
    # A peer can disconnect between the status check and the write.
    trap '' PIPE
    sleep 2
    printf '( %s ) && echo %s || echo FAIL_%s\n' "$command" "$token" "$token" >&5 || exit 1
    local until_time=$((SECONDS + seconds))
    while ((SECONDS < until_time)); do
        if grep -Fqx -e "$token" -e "$token"$'\r' "$dir/out"; then
            tr -d '\r' <"$dir/out"
            exit 0
        fi
        if grep -Fqx -e "FAIL_$token" -e "FAIL_$token"$'\r' "$dir/out"; then
            break
        fi
        kill -0 "$child" 2>/dev/null || break
        sleep 0.25
    done
    echo "Camera command failed or did not acknowledge completion." >&2
    exit 1
)

stop_listener() {
    if [[ -n ${NC_PID:-} ]]; then
        kill "$NC_PID" 2>/dev/null || :
        wait "$NC_PID" 2>/dev/null || :
        NC_PID=""
    fi
}

wait_listener() {
    local rc=0
    wait "$NC_PID" || rc=$?
    NC_PID=""
    return "$rc"
}

# Restrict every host listener to the exact route, local address and one
# IPv4 peer. Never fall back to a wildcard socket if a check fails.
restricted_endpoint() {
    local peer=$1 address=$2 route dev
    local ipv4='^([0-9]{1,3}\.){3}[0-9]{1,3}$'
    [[ $peer =~ $ipv4 && $address =~ $ipv4 && $address != 0.0.0.0 &&
       $peer != 0.0.0.0 && $peer != "$address" ]] || return 1
    command -v socat >/dev/null || { echo "Missing required socat" >&2; return 1; }
    route=$(ip -4 -o route get to "$peer") || return 1
    dev=$(awk -v dst="$peer" -v src="$address" '
        NR == 1 && $1 == dst && $2 == "dev" {
            for (i=4;i<NF;i++) if ($i=="src" && $(i+1)==src) print $3
        }' <<<"$route") || return 1
    [[ $dev =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ && $dev == "${USB_IFACE:-$dev}" ]] || return 1
    printf 'TCP4-LISTEN:1234,bind=%s,so-bindtodevice=%s,range=%s/32,reuseaddr\n' "$address" "$dev" "$peer"
}

# Use a private, fresh destination. An earlier file of the same size must
# never stand in for a transfer that failed or did not run.
send_checked() {
    local host=$1 source_ip=$2 file=$3 destination=$4 sum
    local endpoint
    sum=$(sha256sum <"$file") || return 1
    sum=${sum%% *}
    [[ $sum =~ ^[a-f0-9]{64}$ ]] || return 1
    endpoint=$(restricted_endpoint "$host" "$source_ip") || return 1
    timeout -k 2 65 socat -u STDIN "$endpoint" <"$file" &
    NC_PID=$!
    if ! remote_checked "$host" 65 "umask 077; set -C; nc $source_ip 1234 > '$destination' && echo '$sum  $destination' | sha256sum -c -" >/dev/null; then
        stop_listener
        return 1
    fi
    wait_listener
}

update_unmanaged_hook() {
    local host=$1 source_ip=$2 file=$3 staged guard
    # Refuse uncertain reads as well as managed installs. Recheck before rename.
    # Expand those variables only on the camera.
    # shellcheck disable=SC2016
    guard='hook=/mnt/dropcam/ie_auto.sh
        test -s "$hook" && test ! -e /root/droprcam &&
        test ! -e /mnt/dropcam/ie_auto.sh.pre-droprcam || exit 1
        grep -Eq "droprcam|dropbearmulti|usb-telnet" "$hook"
        test "$?" -eq 1'
    remote_checked "$host" 10 "$guard" >/dev/null || return 1
    staged="/mnt/dropcam/.ie_auto.$BASHPID.$RANDOM"
    send_checked "$host" "$source_ip" "$file" "$staged" || return 1
    remote_checked "$host" 15 "$guard && sh -n '$staged' && chmod 755 '$staged' && mv -f '$staged' \"\$hook\" && sync" >/dev/null
}
