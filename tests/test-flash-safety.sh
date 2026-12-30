#!/bin/bash
# Every external transport and device command is replaced by a local fixture.
set -euo pipefail
cd "$(dirname "$0")/.."
source ./transfer.sh
source ./flash-safety.sh
work=$(mktemp -d)
trap 'stop_listener; rm -rf "$work"' EXIT
export TMPDIR="$work" PATH="$work:$PATH"
echo '#!/bin/sh
exec /bin/sleep 0.01' > "$work/sleep"
cat > "$work/telnet" <<'STUB'
#!/bin/sh
case "$CASE" in
  disconnect) exit 1 ;;
esac
while IFS= read -r line; do
    echo "$line"
    case "$line" in
      *"cat /sys/class/mtd/mtd9/bad_blocks"*) echo ADC_BAD_BLOCKS=0 ;;
      *"cat /proc/mtd"*) printf 'mtd9: %s 00020000 "adc"\r\n' "$SIZE" ;;
    esac
    case "$line" in
      *"|| echo FAIL_DONE_"*)
        marker=${line##*FAIL_}
        case "$CASE" in
          failed) echo "FAIL_$marker" ;;
          *) printf '%s\r\n' "$marker" ;;
        esac
        # An interactive shell stays connected until the caller closes it.
        continue ;;
    esac
done
STUB
chmod +x "$work/"{telnet,sleep}
reject() {
    if "$@" >/dev/null 2>&1; then echo "Unexpected success: $*" >&2; exit 1; fi
}
export SIZE=00300000 CASE=ok
check_geometry
for SIZE in bogus '' 0 00400000 00300000junk; do reject check_geometry; done
SIZE=00300000
for CASE in failed disconnect; do reject check_geometry; done
CASE=ok
[[ -z $(find "$work" -name in) ]]

# Test the real transfer and write decision using synthetic images. Substitute
# every remote path and destructive operation before running the shell code.
cd "$work"
export work
cat > ip <<'STUB'
#!/bin/sh
echo "10.9.9.1 dev usb0 src 10.9.9.2"
STUB
cat > socat <<'STUB'
#!/bin/sh
test "$1" = -u || exit 1
endpoint="TCP4-LISTEN:1234,bind=10.9.9.2,so-bindtodevice=usb0,range=10.9.9.1/32,reuseaddr"
if [ "$FAIL" = sender ]; then exit 1; fi
if [ "$2" = STDIN ] && [ "$3" = "$endpoint" ]; then cat >/dev/null; exit 0; fi
[ "$2" = "$endpoint" ] && [ "$3" = STDOUT ] || exit 1
case "$FAIL" in
  late) cat stock; /bin/sleep .05; echo x ;;
  short) echo short ;;
  wrong_content) cat stale ;;
  *) cat stock ;;
esac
STUB
chmod +x socat ip
export FAIL
truncate -s "$PARTITION_BYTES" stock
cp stock image
remote_checked() {
    local cmd=$3
    case "$cmd" in
        'cat /proc/mtd'*)
            [[ $cmd == *'/sys/class/mtd/mtd9/bad_blocks'* ]] || return 1
            case "$FAIL" in
                missing) echo "mtd9: $SIZE 00020000" ;;
                malformed) echo "mtd9: $SIZE 00020000 adc" ;;
                wrong) echo "mtd9: $SIZE 00020000 \"other\"" ;;
                duplicate) printf 'mtd9: %s 00020000 "adc"\n' "$SIZE" "$SIZE" ;;
                ambiguous) printf 'mtd9: %s 00020000 "adc"\nmtd8: 00300000 00020000 "adc"\n' "$SIZE" ;;
                *) printf 'mtd9: %s 00020000 "adc"\n' "$SIZE" ;;
            esac
            case "$FAIL" in
                bad) echo ADC_BAD_BLOCKS=1 ;;
                too_many_bad) echo ADC_BAD_BLOCKS=21 ;;
                usable_23) echo ADC_USABLE_BYTES=3014656 ;;
                usable_unaligned) echo ADC_USABLE_BYTES=3014655 ;;
                usable_oversized) echo ADC_USABLE_BYTES=3276800 ;;
                usable_small) echo ADC_USABLE_BYTES=393216 ;;
                unknown) : ;;
                invalid) echo ADC_BAD_BLOCKS=unknown ;;
                conflict) printf 'ADC_BAD_BLOCKS=0\nADC_BAD_BLOCKS=1\n' ;;
                *) echo ADC_BAD_BLOCKS=0 ;;
            esac ;;
        'echo '*'/dev/mtd9'*)
            [[ $FAIL != unreadable ]] || return 1
            cmd=${cmd//\/dev\/mtd9/fixture}
            [[ $cmd != *'/dev/'* ]] || return 1
            bash -c "$cmd" ;;
        'nc '*)
            [[ $FAIL != remote ]] ;;
        *'set -C'*)
            [[ $FAIL != remote ]] || return 1
            cmd=${cmd//\/tmp\//"$work/"}
            cmd=${cmd//\/mnt\/dropcam\//"$work/"}
            cmd=${cmd//nc 10.9.9.2 1234/cat image}
            if [[ $FAIL == stale ]]; then cmd=${cmd//cat image/cat stale}; fi
            bash -c "$cmd" ;;
        *flash_eraseall*)
            if [[ $FAIL == last_change ]]; then cp stale fixture; fi
            cmd=${cmd//\/tmp\//"$work/"}
            cmd=${cmd//\/usr\/sbin\/flash_eraseall/erase}
            cmd=${cmd//\/usr\/sbin\/nandwrite/write_image}
            cmd=${cmd//\/dev\/mtd9/fixture}
            cmd=${cmd//\&\& sync/\&\& finish_write}
            [[ $cmd != *'/dev/'* && $cmd != *'/usr/sbin/'* ]] || return 1
            (eval "$cmd") ;;
        *'hook='*)
            cmd=${cmd//\/mnt\/dropcam\//"$work/"}
            cmd=${cmd//\/root\//"$work/"}
            cmd=${cmd//\&\& sync/\&\& true}
            bash -c "$cmd" ;;
        *) return 1 ;;
    esac
}
erase() { echo erase >> actions; [[ $FAIL != erase ]]; }
write_image() { echo write >> actions; [[ $FAIL != write ]]; }
finish_write() { echo sync >> actions; [[ $FAIL != sync ]]; }
cp image stale
printf X | dd of=stale conv=notrunc status=none
cp stock fixture
FAIL=""
receive_dump dump
for FAIL in short late remote sender wrong_content unreadable; do
    reject receive_dump dump
    [[ -z $ORIGINAL_SHA256 ]]
done
FAIL=""
receive_dump dump
: > actions
reject install_image image stale
[[ ! -s actions ]]
cp stale fixture
reject install_image image stock
[[ ! -s actions ]]
cp stock fixture
for FAIL in missing malformed wrong duplicate ambiguous bad too_many_bad \
            usable_unaligned usable_oversized usable_small unknown invalid conflict \
            stale remote sender unreadable last_change erase write sync; do
    USABLE_BYTES=0
    : > actions
    reject install_image image stock
    case "$FAIL" in
        erase) [[ $(cat actions) == erase ]] ;;
        write) [[ $(paste -sd, actions) == erase,write ]] ;;
        sync) [[ $(paste -sd, actions) == erase,write,sync ]] ;;
        *) [[ ! -s actions ]] ;;
    esac
    cp stock fixture
done
USABLE_BYTES=0
FAIL=""
: > actions
install_image image stock
[[ $(paste -sd, actions) == erase,write,sync ]]
# Verify nanddump-derived usable capacity with 1 bad block (23 usable blocks):
# a 24-block image is rejected, while a 23-block image flashes cleanly.
USABLE_BYTES=0
FAIL=usable_23
: > actions
reject install_image image stock
[[ ! -s actions ]]
truncate -s 3014656 image
: > actions
install_image image stock
[[ $(paste -sd, actions) == erase,write,sync ]]
[[ $USABLE_BYTES == 3014656 ]]
FAIL=""
USABLE_BYTES=0
for size in 0 3145727 3145729; do
    truncate -s "$size" image
    reject install_image image stock
done
# Prove that the test transport can publish a valid unmanaged hook and
# that syntax errors and managed hooks preserve the previous boot behavior.
echo '# old' > ie_auto.sh
echo 'echo updated' > image
update_unmanaged_hook 10.9.9.1 10.9.9.2 image
[[ $(sh ./ie_auto.sh) == updated ]]
echo 'if broken' > image
reject update_unmanaged_hook 10.9.9.1 10.9.9.2 image
[[ $(sh ./ie_auto.sh) == updated ]]
echo 'echo unmanaged' > image
for model in HD Pro; do
    echo "echo $model" > ie_auto.sh
    case "$model" in
      HD) echo '# /root/droprcam' >> ie_auto.sh ;;
      Pro) echo '# usb-telnet dropbearmulti' >> ie_auto.sh ;;
    esac
    reject update_unmanaged_hook 10.9.9.1 10.9.9.2 image
    [[ $(sh ./ie_auto.sh) == "$model" ]]
done
for marker in /root/droprcam usb-telnet dropbearmulti; do
    echo "$marker" > ie_auto.sh
    reject update_unmanaged_hook 10.9.9.1 10.9.9.2 image
    grep -Fxq "$marker" ie_auto.sh
done
echo "Transfer, flash safety and managed-hook checks passed"
