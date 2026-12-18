#!/bin/bash
# The image builder only supports the stock 3 MiB partition and 128 KiB blocks.
readonly PARTITION_BYTES=3145728
readonly RAM_CAMERA=10.9.9.1

# The padded image needs all 24 erase blocks. Reject duplicate indexes,
# duplicate labels, partial rows and unknown capacity.
supported_partition() {
    awk '
        $1 ~ /^mtd9(:|$)/ {
            rows++
            if ($1 == "mtd9:" && NF == 4 && $2 ~ /^00300000$/ &&
                $3 ~ /^00020000$/ && $4 == "\"adc\"") valid++
        }
        $1 ~ /^mtd[0-9]+:/ && $4 == "\"adc\"" { labels++ }
        /^ADC_BAD_BLOCKS=/ { counters++ }
        /^ADC_BAD_BLOCKS=0$/ { clean++ }
        END { exit !(rows == 1 && valid == 1 && labels == 1 && counters == 1 && clean == 1) }
    '
}

check_geometry() {
    local output
    # The camera shell must evaluate the counter, never the host.
    # shellcheck disable=SC2016
    if output=$(remote_checked "$RAM_CAMERA" 10 'cat /proc/mtd &&
        bad=$(cat /sys/class/mtd/mtd9/bad_blocks) && test "$bad" = 0 && echo "ADC_BAD_BLOCKS=$bad"') &&
       supported_partition <<<"$output"; then
        return 0
    fi
    echo "Expected one mtd9 adc partition and 24 usable blocks. Missing or unsafe flash metadata." >&2
    return 1
}

check_stock_tree() {
    local tree=$1 file
    if [[ ! -d $tree || -L $tree || -L $tree/hwver || ! -f $tree/hwver ]] ||
       ! awk 'NR == 1 && /^[123]\r?$/ { ok=1 } END { exit !(ok && NR == 1) }' "$tree/hwver"; then
        echo "Missing or unsupported hardware identity. Refusing to modify configuration." >&2
        return 1
    fi
    # Treat any existing hook or account override as user-managed, even
    # when it doesn't contain a known Droprcam command.
    for file in ie_auto.sh ie_auto.sh.pre-droprcam shadow passwd authorized_keys .ssh \
                dropbear_host_key dropbear_ed25519_host_key droprcam usb-telnet dropbearmulti; do
        if [[ -e $tree/$file || -L $tree/$file ]]; then
            echo "Existing access or startup configuration ($file). Refusing to replace it." >&2
            return 1
        fi
    done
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
    local file=$1 stock=$2 sum remote original
    [[ $(wc -c <"$stock") == "$PARTITION_BYTES" &&
       $(wc -c <"$file") == "$PARTITION_BYTES" ]] || return 1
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
    # Verify again in the same shell as the write. A lost acknowledgement
    # after this point makes the outcome unknown. Do not retry automatically.
    if ! remote_checked "$RAM_CAMERA" 120 "test \"\$(wc -c < '$remote')\" -eq $PARTITION_BYTES &&
        echo '$sum  $remote' | sha256sum -c - &&
        echo '$ORIGINAL_SHA256  /dev/mtd9' | sha256sum -c - &&
        /usr/sbin/flash_eraseall /dev/mtd9 &&
        /usr/sbin/nandwrite -p /dev/mtd9 '$remote' && sync" >/dev/null; then
        echo "Flash state unknown. Keep power connected. Verify recovery before retrying." >&2
        return 1
    fi
}
