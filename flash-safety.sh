#!/bin/bash
# The image builder only supports the stock 3 MiB partition and 128 KiB blocks.
readonly PARTITION_BYTES=3145728
readonly ERASE_BYTES=131072
readonly MIN_USABLE_BLOCKS=4
readonly RAM_CAMERA=10.9.9.1
USABLE_BYTES=0

# Verify mtd9 geometry and compute usable capacity in bytes (excluding bad
# blocks). Reject duplicate indexes, duplicate labels, partial rows, unknown
# capacity, unaligned sizes, or fewer than MIN_USABLE_BLOCKS usable blocks.
supported_partition() {
    awk -v total="$PARTITION_BYTES" -v erase="$ERASE_BYTES" -v min_blocks="$MIN_USABLE_BLOCKS" '
        $1 ~ /^mtd9(:|$)/ {
            rows++
            if ($1 == "mtd9:" && NF == 4 && $2 ~ /^00300000$/ &&
                $3 ~ /^00020000$/ && $4 == "\"adc\"") valid++
        }
        $1 ~ /^mtd[0-9]+:/ && $4 == "\"adc\"" { labels++ }
        /^ADC_BAD_BLOCKS=/ {
            counters++
            if ($0 ~ /^ADC_BAD_BLOCKS=[0-9]+$/) {
                bad = substr($0, 16) + 0
                usable = total - (bad * erase)
                valid_metric++
            }
        }
        /^ADC_USABLE_BYTES=/ {
            counters++
            if ($0 ~ /^ADC_USABLE_BYTES=[0-9]+$/) {
                usable = substr($0, 18) + 0
                valid_metric++
            }
        }
        END {
            if (rows == 1 && valid == 1 && labels == 1 &&
                counters == 1 && valid_metric == 1 &&
                usable >= min_blocks * erase && usable <= total &&
                usable % erase == 0) {
                print usable
                exit 0
            }
            exit 1
        }
    '
}

check_geometry() {
    local output usable
    # The camera shell must evaluate usable flash capacity, never the host.
    # Linux 3.17+ exposes /sys/class/mtd/mtd9/bad_blocks; older RAM kernels
    # (such as Linux 2.6.38 in gopro-usb-tools) use BusyBox nanddump --bb=skipbad.
    # shellcheck disable=SC2016
    if output=$(remote_checked "$RAM_CAMERA" 20 'cat /proc/mtd &&
        if [ -r /sys/class/mtd/mtd9/bad_blocks ]; then
            bad=$(cat /sys/class/mtd/mtd9/bad_blocks) && echo "ADC_BAD_BLOCKS=$bad"
        elif [ -x /usr/sbin/nanddump ]; then
            tmp=/tmp/adc_check.$$
            /usr/sbin/nanddump --bb=skipbad -f "$tmp" /dev/mtd9 >/dev/null 2>&1
            rc=$?
            if [ "$rc" -eq 0 ]; then usable=$(wc -c < "$tmp"); fi
            rm -f "$tmp"
            [ "$rc" -eq 0 ] && echo "ADC_USABLE_BYTES=$usable"
        else
            false
        fi') &&
       usable=$(supported_partition <<<"$output"); then
        USABLE_BYTES=$usable
        return 0
    fi
    USABLE_BYTES=0
    echo "Expected one mtd9 adc partition with at least $MIN_USABLE_BLOCKS usable blocks. Missing or unsafe flash metadata." >&2
    return 1
}

check_stock_tree() {
    local prompt_existing=no
    if [[ ${1:-} == --prompt-existing ]]; then
        prompt_existing=yes
        shift
    fi
    local tree=$1 file answer managed=no
    local -a existing=()
    if [[ ! -d $tree || -L $tree || -L $tree/hwver || ! -f $tree/hwver ]] ||
       ! awk 'NR == 1 && /^[123]\r?$/ { ok=1 } END { exit !(ok && NR == 1) }' "$tree/hwver"; then
        echo "Missing or unsupported hardware identity. Refusing to modify configuration." >&2
        return 1
    fi
    # Detect existing startup hooks, account overrides, access keys, or Droprcam files.
    for file in ie_auto.sh ie_auto.sh.pre-droprcam shadow passwd authorized_keys .ssh \
                dropbear_host_key dropbear_ed25519_host_key droprcam usb-telnet dropbearmulti; do
        if [[ -L $tree/$file ]]; then
            echo "Existing access or startup configuration ($file is a symlink). Refusing to replace it." >&2
            return 1
        fi
        if [[ -e $tree/$file ]]; then
            existing+=("$file")
            case "$file" in
                ie_auto.sh.pre-droprcam|droprcam|usb-telnet|dropbearmulti) managed=yes ;;
            esac
        fi
    done
    if [[ -f $tree/ie_auto.sh ]] && grep -Eq 'droprcam|dropbearmulti|usb-telnet' "$tree/ie_auto.sh"; then
        managed=yes
    fi
    if ((${#existing[@]} > 0)); then
        echo "Existing access or startup configuration (${existing[*]})." >&2
        if [[ $prompt_existing != yes ]]; then
            echo "Refusing to replace it." >&2
            return 1
        fi
        if [[ $managed == yes ]]; then
            echo "[!] Warning: This camera appears to be managed by Droprcam." >&2
            echo "    Re-rooting will overwrite ie_auto.sh, shadow, and wpa_supplicant.conf (removing Droprcam startup hooks)." >&2
        else
            echo "[!] Warning: This camera appears to have been rooted before." >&2
            echo "    Continuing will overwrite ie_auto.sh, shadow, and wpa_supplicant.conf." >&2
        fi
        if ! read -r -p "Type OVERWRITE to continue re-rooting (or anything else to abort): " answer ||
           [[ $answer != OVERWRITE ]]; then
            echo "Refusing to replace it." >&2
            return 1
        fi
    fi
    # A model number alone gives no evidence that per-camera configuration
    # survived extraction. Refuse an unfamiliar layout instead of guessing.
    local evidence=no
    for file in softmac bpcmap.bin; do
        if [[ -L $tree/$file ]]; then return 1; fi
        if [[ -f $tree/$file && -s $tree/$file ]]; then evidence=yes; fi
    done
    if [[ $evidence != yes ]]; then
        echo "No device configuration or calibration evidence. Refusing incomplete extraction." >&2
        return 1
    fi
    file=$tree/wpa_supplicant.conf
    if [[ -L $file || ( -e $file && ( ! -f $file || $(stat -c %h "$file") != 1 ) ) ]]; then
        echo "Unsafe Wi-Fi configuration path. Stopping." >&2
        return 1
    fi
}

# Pin the first verified digest for this run, even if the backup file
# changes later. A failed transfer must invalidate an earlier successful one.
ORIGINAL_SHA256=""

verify_original() {
    local digest=$1
    [[ $digest =~ ^[a-f0-9]{64}$ ]] || return 1
    remote_checked "$RAM_CAMERA" 30 "echo '$digest  /dev/mtd9' | sha256sum -c -" >/dev/null
}

receive_dump() {
    local file=$1 endpoint digest
    ORIGINAL_SHA256=""
    endpoint=$(restricted_endpoint "$RAM_CAMERA" 10.9.9.2) || return 1
    timeout -k 2 65 socat -u "$endpoint" STDOUT >"$file" &
    # Used by wait_listener and stop_listener in transfer.sh.
    # shellcheck disable=SC2034
    NC_PID=$!
    if ! remote_checked "$RAM_CAMERA" 65 'nc 10.9.9.2 1234 < /dev/mtd9' >/dev/null; then
        stop_listener
        return 1
    fi
    wait_listener || return 1
    [[ $(wc -c <"$file") == "$PARTITION_BYTES" ]] || return 1
    digest=$(sha256sum <"$file") || return 1
    digest=${digest%% *}
    verify_original "$digest" || return 1
    ORIGINAL_SHA256=$digest
}

install_image() {
    local file=$1 stock=$2 sum remote original image_bytes
    image_bytes=$(wc -c <"$file") || return 1
    [[ $(wc -c <"$stock") == "$PARTITION_BYTES" &&
       $image_bytes -gt 0 &&
       $image_bytes -le $PARTITION_BYTES &&
       $((image_bytes % ERASE_BYTES)) -eq 0 ]] || return 1
    if [[ $USABLE_BYTES -gt 0 && $image_bytes -gt $USABLE_BYTES ]]; then
        echo "Image size ($image_bytes bytes) exceeds usable flash capacity ($USABLE_BYTES bytes). Refusing update." >&2
        return 1
    fi
    original=$(sha256sum <"$stock") || return 1
    if [[ ${original%% *} != "$ORIGINAL_SHA256" ]] || ! verify_original "$ORIGINAL_SHA256"; then
        echo "Original backup or target mismatch. Refusing update." >&2
        return 1
    fi
    sum=$(sha256sum <"$file") || return 1
    sum=${sum%% *}
    [[ $sum =~ ^[a-f0-9]{64}$ ]] || return 1
    remote="/tmp/adc_new.$BASHPID.$RANDOM.bin"
    send_checked "$RAM_CAMERA" 10.9.9.2 "$file" "$remote" || return 1
    check_geometry || return 1
    if [[ $image_bytes -gt $USABLE_BYTES ]]; then
        echo "Image size ($image_bytes bytes) exceeds usable flash capacity ($USABLE_BYTES bytes). Refusing update." >&2
        return 1
    fi
    # Verify again in the same shell as the write. A lost acknowledgement
    # after this point makes the outcome unknown. Do not retry automatically.
    if ! remote_checked "$RAM_CAMERA" 120 "test \"\$(wc -c < '$remote')\" -eq $image_bytes &&
        echo '$sum  $remote' | sha256sum -c - &&
        echo '$ORIGINAL_SHA256  /dev/mtd9' | sha256sum -c - &&
        /usr/sbin/flash_eraseall /dev/mtd9 &&
        /usr/sbin/nandwrite -p /dev/mtd9 '$remote' && sync" >/dev/null; then
        echo "Flash state unknown. Keep power connected. Verify recovery before retrying." >&2
        return 1
    fi
}
