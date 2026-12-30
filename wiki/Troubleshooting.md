# Troubleshooting Guide

This page covers common errors encountered during the installation and management phases, along with their resolutions.

---

## 1. Error: "Could not find the camera USB device"
This error is output by the `gpboot` utility when it cannot communicate with the Ambarella USB bootloader interface.
*   **Resolution:**
    1. Verify that the Micro-USB cable is connected directly to a high-power USB port on your PC (avoid unpowered hubs).
    2. Check `dmesg` or `lsusb` to see if the device is enumerating.
    3. Ensure you are holding down the physical bootloader button on the back of the camera *while* plugging in the cable.

---

## 2. Host address conflict

A USB gadget can reappear with a different interface name. The scripts reject duplicate host addresses and mismatched network prefixes. They leave all existing interfaces untouched. Verify the adapter identity and network configuration before proceeding.

## 3. Existing extraction directory

Each run now uses a fresh, private directory. A pre-existing extraction path is unexpected. Stop and inspect it. Retain the original configuration backup securely.

## 4. USB route unavailable

The scripts require a verified direct route via an isolated USB Ethernet gadget. If a single unconfigured, isolated USB gadget is detected, the scripts offer to unmanage it in NetworkManager and assign the expected host address (`10.9.9.2/24` during rooting, `192.168.75.1/24` in the toolkit). A LAN route, a default gateway on the gadget, an unexpected global IPv4 address, or multiple unconfigured USB gadgets will stop the auto-configuration check; set `DROPCAM_USB_IFACE=<interface>` if more than one USB gadget is attached.

---

## 5. Wi-Fi has "NO-CARRIER" state or fails to connect
If the camera boots up but fails to connect to the Wi-Fi AP:
1. Verify that your router supports the 2.4GHz band (some older Atheros chips have poor support for modern 5GHz beamforming configurations).
2. Check if the SSID has special characters or trailing spaces.
3. Make sure the `-W` flag has been stripped successfully in your active `/mnt/dropcam/ie_auto.sh` boot script.
