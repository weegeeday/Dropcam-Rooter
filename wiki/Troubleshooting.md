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

The scripts require a preconfigured direct route via an isolated USB gadget. They do not disable NetworkManager. A LAN route, a default gateway on the gadget, or an unexpected host address will fail the check.

---

## 5. Wi-Fi has "NO-CARRIER" state or fails to connect
If the camera boots up but fails to connect to the Wi-Fi AP:
1. Verify that your router supports the 2.4GHz band (some older Atheros chips have poor support for modern 5GHz beamforming configurations).
2. Check if the SSID has special characters or trailing spaces.
3. Make sure the `-W` flag has been stripped successfully in your active `/mnt/dropcam/ie_auto.sh` boot script.
