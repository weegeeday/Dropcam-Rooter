# FAQ (Frequently Asked Questions)

Here are answers to the most common questions regarding firmware modifications and offline operations.

---

## 1. Do I need to compile a custom Linux kernel?
Compatibility depends on the temporary kernel and RAM environment. The safety checks require the supported partition layout, a reliable bad-block count, and SHA-256 verification. Availability of the counter on the target RAM kernel remains unverified. Missing evidence stops the operation.

## 2. Does this exploit require any soldering?
No. The Ambarella A5s boot ROM natively supports entering a USB Command mode (DFU mode) when a physical button is held down at power-on. This allows the host PC to upload binaries directly to the RAM, bypassing any flash memory write blocks.

## 3. Can I use the camera locally for video streaming (RTSP)?
Yes. Now that you have root shell access, you can run a comaptible rtsp streamer. (Il be working on some software to have the full capabilities of the dropcam in home assistant later on.)  You can configure `ie_auto.sh` to start a local RTSP server to stream video directly into home automation hubs (e.g. Home Assistant, Frigate) completely offline. There's a shell script to auto config the camera and start a rtsp stream.

## 4. What happens if I make a mistake in `ie_auto.sh`?
A corrupt hook may prevent normal startup. Recovery is not guaranteed. The full installer refuses any existing hook or account override, including a broken one. Keep an independently verified backup and a device-specific recovery plan. Do not rely on reinstalling over an existing configuration.

## 5. How do I permanently change the root password?
Log into the camera via Telnet (`telnet 192.168.75.2` or your Wi-Fi IP) and run the `passwd` command. The updated password hashes will be saved to `/mnt/dropcam/shadow`.

## 6. How do I change the Wi-Fi network credentials?
Run the `rooted_toolkit.sh` script on your host PC, select option 2 (Edit Wi-Fi credentials), type the new SSID and Password, and the script will automatically overwrite `/mnt/dropcam/wpa_supplicant.conf` on the camera over the network.

## 7. How can i get the LED on the front working? 
Run `cat /etc/dropcam.conf`. You'il get your GPIO pins and tons of data on the config of the hardware, but youil need to run `cat /mnt/dropcam/hwver` to find our what revision of hardware you have, to match what pins mentioned in the conf.
