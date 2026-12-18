#!/bin/bash
# Exercise the boot hook with a private filesystem fixture and no camera.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/stubs"
for cmd in tr cat grep uname; do
    ln -s "$(command -v "$cmd")" "$work/stubs/$cmd"
done
for cmd in modprobe ifconfig iw wpa_supplicant udhcpc pidof wpa_cli telnetd dropbear dropbearkey mount cp chmod droprcam; do
    cat > "$work/stubs/$cmd" <<'STUB'
#!/bin/sh
printf '%s %s\n' "${0##*/}" "$*" >> "$LOG"
STUB
    chmod +x "$work/stubs/$cmd"
done
cat >> "$work/stubs/pidof" <<'STUB'
test "$EXISTING" = yes
STUB
cat >> "$work/stubs/ifconfig" <<'STUB'
case "$*" in
  usb0) printf '%s\n' "$STATE" ;;
  "usb0 "*) test "$ASSIGN" = ok ;;
  wlan0) echo DOWN ;;
esac
STUB
export EXISTING=no STATE="" ASSIGN=ok
printf '#!/bin/sh\nexit 0\n' > "$work/stubs/sleep"
chmod +x "$work/stubs/sleep"

# Run background tasks synchronously, with one iteration per supervisor.
# Rewrite /tmp before interpolating the fixture paths, which can be in /tmp.
sed -e "s#/tmp/#$work/tmp/#g" -e "s#/mnt/dropcam#$work/config#g" \
    -e "s#/dev/watchdog#$work/watchdog#g" -e "s#/sys/class/net#$work/sys#g" \
    -e "s#/root/droprcam#$work/stubs/droprcam#g" \
    -e 's|/usr/sbin/telnetd|telnetd|;s|/sbin/dropbear |dropbear |;s|/bin/dropbearkey|dropbearkey|' \
    "$repo/ie_auto.sh" > "$work/async.sh"
sed 's/ \&$//;s/while true; do/for once in 1; do/;s/-lt 12/-lt 1/' "$work/async.sh" > "$work/hook.sh"
mkdir -p "$work/config" "$work/tmp" "$work/sys/wlan0" "$work/sys/usb0"

run_hook() {
    rm -f "$work/config/hwver" "$work/watchdog"
    if [[ -n $1 ]]; then printf '%s\n' "$1" > "$work/config/hwver"; fi
    : > "$work/log"
    LOG="$work/log" timeout 5 env PATH="$work/stubs" /bin/sh "$work/hook.sh"
    grep -qx 0 "$work/watchdog"
    grep -E '^(modprobe|ifconfig|iw|wpa_supplicant|udhcpc|pidof|wpa_cli|droprcam) ' "$work/log" > "$work/network"
}

# The upstream HD sequence is fixed here so shallow checkouts work too.
cat > "$work/hd" <<EOF
modprobe g_ether
ifconfig usb0 192.168.75.2 up
iw dev wlan0 set power_save off
wpa_supplicant -iwlan0 -c$work/config/wpa_supplicant.conf -Dnl80211 -B
udhcpc -i wlan0 -b -R
EOF
for version in 1 2 "" 4; do
    run_hook "$version"
    diff -u "$work/hd" "$work/network"
    echo "hwver ${version:-missing} keeps the HD boot sequence"
done
run_hook 3
grep -Fxq 'ifconfig wlan0 up' "$work/network"
grep -Fxq 'ifconfig usb0 192.168.75.2 netmask 255.255.255.0 up' "$work/network"
grep -q '^wpa_supplicant ' "$work/network"
grep -q '^wpa_cli .*reconnect' "$work/network"
# The upstream HD installer uses this search to decide whether to add its loop.
! grep -q droprcam "$repo/ie_auto.sh" || exit 1
EXISTING=yes
ok="inet addr:192.168.75.2 Bcast:192.168.75.255 Mask:255.255.255.0 UP BROADCAST"
for STATE in "$ok" "${ok/.2 /.3 }" "${ok/UP/DOWN}" "${ok/255.255.255.0/255.255.0.0}"; do
    run_hook 3
    if grep -q '^wpa_supplicant ' "$work/network"; then exit 1; fi
    expected=2
    if [[ $STATE == "$ok" ]]; then expected=1; fi
    [[ $(grep -c '^ifconfig usb0 192' "$work/log") == "$expected" ]]
done
: > "$work/tmp/usb-ether.log"
ASSIGN=fail
run_hook 3
grep -q 'configuration failed' "$work/tmp/usb-ether.log"
if grep -q '^configured' "$work/tmp/usb-ether.log"; then exit 1; fi

# Retain real backgrounding and delay usb0 until the second poll.
# Each background loop exits at its first long sleep in this fixture.
rmdir "$work/sys/usb0"
cat > "$work/stubs/sleep" <<'STUB'
#!/bin/sh
case "$1" in
  1) /bin/mkdir -p "$FIXTURE/sys/usb0" ;;
  *) /bin/sleep 0.3; echo finished >> "$LOG" ;;
esac
STUB
sed -i 's/while true; do/for once in 1; do/;s/-lt 12/-lt 1/' "$work/async.sh"
: > "$work/log"
FIXTURE="$work" LOG="$work/log" ASSIGN=ok timeout 2 env PATH="$work/stubs" /bin/sh "$work/async.sh"
if grep -q finished "$work/log"; then exit 1; fi
sleep 0.6
grep -q finished "$work/log"
grep -q '^ifconfig usb0 192' "$work/log"
echo "Pro networking, delayed USB and background startup passed"
