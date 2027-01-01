# Developing on a shared Raspberry Pi 5

**Check who is using the board first.** Wait for their handoff before
opening the serial port or KVM, contacting the board or rebooting. Even
a Garden ping confirms a trial boot. Ask which image and store are
running, which checkout is paired, and which state to leave on exit.

If `tryboot.txt` or `config.txt` names `garden-b/`, check the
[upgrade handoff](running.md#trying-a-new-pi-foundation) before
rebooting or replacing files. The two profiles diverge after staging.
Starting A can invalidate a pending review of B.

## Connect from an existing Mac checkout

Garden and Raspberry Pi OS run at different times on the same board.
Use the existing pairing for Garden. SSH reaches Raspberry Pi OS.

| What you need | Connection | First check |
|---|---|---|
| Garden cells, input, logs, screen, timings, restart | Paired Ethernet | `python3 host/pi5/debug.py ping` returns `true` |
| Early boot, kernel logs, local review progress | Debug Probe UART | Look for Bedrock and `debug: paired link ready` on a paired boot |
| A USB keyboard, including local review keys | Openterface Mini-KVM | The probe log lists the USB input devices |
| Pi OS shell, boot files and recovery | SSH over the LAN, typically Wi-Fi | `ssh -o BatchMode=yes -o ConnectTimeout=5 rpi5.local 'hostname; uname -r'` |

### Find the pairing without printing the secret

The client reads `_build/kms/debug.key` from its **working directory**.
A fresh worktree usually has no key. List paired worktrees from the
Garden repository, then change to the one used to build this board's image.

```sh
git worktree list --porcelain | sed -n 's/^worktree //p' |
  while IFS= read -r dir; do
    if test -f "$dir/_build/kms/debug.key"; then printf '%s\n' "$dir"; fi
  done
```

Use that checkout for control only. Keep builds and edits in your own
worktree. To run your branch's client, use its absolute script path
while in the paired directory. Avoid printing, copying or committing the
key. Running `pair` in a second checkout generates an unrelated secret.
If no pairing is available, identify the original build directory or
follow [first-time pairing](running.md#paired-pi-5-development-image)
when preparing a new image.

### Identify the direct cable

The Pi's Ethernet port goes straight to the Mac's USB-C Ethernet
adapter. Internet Sharing, a DHCP server and a router are unnecessary.
The Pi's link-local address is part of the pairing. The Mac can acquire
a new link-local address on every reconnect.

```sh
python3 -c 'import ssl, sys; print(sys.version.split()[0], getattr(ssl, "HAS_PSK", False))'
networksetup -listallhardwareports
ifconfig | awk '/^[a-z]/ { nic=$1 } /inet 169\.254\./ { print nic, $2 }'
```

Use Python 3.13 or later with PSK support (`True`). Match the hardware
port to a device with a 169.254 address. On the original bench the
Belkin USB-C LAN adapter was `en7`. If several interfaces qualify,
set `export PI5_INTERFACE=en7` with the current device name. Unset
`PI5_INTERFACE` to restore automatic selection.

After handoff, try the ping in the paired checkout. When it succeeds,
inspect the system before sending input.

```sh
python3 host/pi5/debug.py ping
python3 host/pi5/debug.py stats
python3 host/pi5/debug.py cells
python3 host/pi5/debug.py tree
```

* **No link-local address, no route to host or timeout.** Check the cable and interface
  selection. After boot the adapter can take tens of seconds to get an
  address. Retry the ping within three minutes of bridge startup to keep
  a one-shot trial alive. A standalone boot can confirm through KMS.
* **SSH works.** You are in Pi OS. Check the trial selection below.
* **Home is visible but ping fails.** Check UART for the paired-link
  message. Ordinary builds have no Ethernet bridge. For TLS errors,
  check Python and the checkout that supplied the booted key.
* **Neither responds.** Use UART to distinguish early boot, an unpaired
  image and a stalled system. A missing Wi-Fi route or mDNS failure can
  also hide Pi OS. Check HDMI with the KVM before cycling power.

## Debug Probe and KVM

```mermaid
flowchart LR
  Mac -->|USB data| Probe[Debug Probe]
  Probe ---|U to UART| Pi[Pi 5]
  Mac -->|USB to Host| KVM[Openterface]
  KVM -->|Target USB keyboard| Pi
  Pi -->|micro HDMI to Input| KVM
  Mac <-->|Ethernet via USB adapter| Pi
  Pi -->|DSI| Panel[Touch Display 2]
```

Power the Pi down before wiring. Use the Pi's own USB-C supply.

* **[Debug Probe](https://www.raspberrypi.com/documentation/microcontrollers/debug-probe.html).**
  Run the three-pin to three-pin cable from **U** to **UART** between
  the Pi 5's micro-HDMI ports. Leave **D** empty. Connect the probe to
  a Mac USB data port that stays powered through Pi reboots.
* **[Openterface Mini-KVM](https://docs.openterface.com/products/minikvm/how-to-connect/).**
  Connect **Host** to the Mac, **Target** to a Pi USB-A port with a
  data cable, and Pi micro-HDMI to **Input**. Connect before boot so
  Garden finds the keyboard. The switchable USB port is separate.
  Open the Openterface app on the Mac, select the device, and grant
  camera access for HDMI capture. Release keyboard capture when done.

On macOS both devices can appear as `cu.usbmodem*`. Match each serial
node to its USB parent. The suffix can change when moving USB ports.

```sh
ioreg -p IOService -l -w0 | awk '
  /<class IOUSBHostDevice,/ { dev=$0; sub(/^.*\+-o /,"",dev); sub(/  <class.*/,"",dev) }
  /"IOCalloutDevice".*usb/ { print dev, $NF }
'
```

Use the row named **Debug Probe (CMSIS-DAP)** for the console. A
generic **USB Serial** row may belong to the KVM. Check for an existing
reader with `lsof` before opening the probe. Substitute the actual path.

```sh
probe=/dev/cu.usbmodem2102
lsof "$probe"
screen "$probe" 115200
```

Read at 115200 8N1 with flow control off. Open before boot to see early
output. A quiet console after startup is normal. Exit with Ctrl-A,
then `k`, then `y` to release the port. Detaching leaves the reader
running. Garden sends logs here and provides no login shell.

**Garden renders on DSI.** A black HDMI capture can coexist with a
working desktop and KVM keyboard. Use `shot` for the rendered picture
and the physical display for local review. The KVM presents a real
USB keyboard to the Pi, so its function keys can change boot state.
On an editable image, touch both bottom corners on the built-in panel
or press F12 to open review. Tap Close or press F12 to leave. Verify the proposed
commit and build on the board before using the
[prepare, select or restart controls](running.md#edit-and-restart-the-pi-desktop-locally).
Ethernet input is refused during review.

For [touch-only recovery](running.md#touch-only-recovery), wait with
your hands off the glass. As soon as the Garden logo appears, press
both top corners of the picture together. Lift when the menu opens,
then tap a row. This menu is separate from the local build review.

## Exercise Garden over Ethernet

The [client](../host/pi5/debug.py) binds the selected Mac address
and opens one TLS 1.2 connection per command to the Pi's link-local
IPv4 address on TCP 47155. The paired secret authenticates both ends.
The [bridge](../host/pi5/debug.c) serializes requests. The gateway
handles inspection and input. The renderer supplies pixels and counters.
See the [agent protocol](m6.md#paired-pi-5) for framing and limits.
There is no remote shell, file upload or arbitrary command execution.

For example, locate a control in `tree`, tap inside its visible
rectangle, then inspect the resulting frame. Use the cell number
from `cells` for logs. Replace the example coordinates and cell ID.

```sh
python3 host/pi5/debug.py log 0
python3 host/pi5/debug.py tap 120 163
python3 host/pi5/debug.py drag 630 56 658 70
python3 host/pi5/debug.py key 1
python3 host/pi5/debug.py shot "_build/pi-$(date +%s).png"
```

Coordinates are landscape pixels from the top left. Key numbers are
Linux evdev codes (1 is Escape). Screenshots require a fresh filename.
Collect screenshots separately from timed runs because they force a
readback. See [commands and timings](running.md#paired-pi-5-development-image).

## Change boot modes deliberately

On a configured standalone board, a cold start loads the saved Garden
image. Check `garden/garden.txt` in the boot partition. With
`store=/sd/garden-dev/store` it boots the desktop selected on the Pi.
The separate one-shot image may use that same store. Do not replace
its profile or mix builds with a different Bedrock or compiler.
Switching images ends the running session. A RAM store loses its changes.

For [shared foundation trials](running.md#sharing-edits-between-two-pi-foundations),
both images use `store=/sd/garden-shared/store`. Check the `desktop=` digest
against the UART line `bedrock: shared desktop`. Use `host/pi5/shared.py`
to select either image or disarm a trial. For a
[permanent shared installation](running.md#make-a-shared-foundation-permanent),
read the `[boot_arg1=0]` section of `config.txt` for the default.
If that section loads `garden-selector`, check
`python3 host/pi5/shared.py cold status` from Pi OS for the next choice.
[Cold rollback](running.md#keep-a-fallback-across-power-loss) keeps
the retained image selected after an interrupted preferred boot.
A failed warm boot can run the other image. Check the actual UART
selection before testing. The original development
profiles do not receive edits made on this copy.

1. To return to Pi OS from paired Garden, run
   `python3 host/pi5/debug.py reboot`. If control is unavailable on
   the standalone setup, briefly press and release the Pi's board
   power button. Wait for SSH to return.
2. From Pi OS, inspect the existing trial before starting it.

   ```sh
   ssh rpi5.local 'cd /boot/firmware && cat tryboot.txt garden.txt'
   ```

   Check that the selected files are the intended trial. Look for
   `pi5debug=1` for paired control and `store=/sd/garden-dev/store`
   for the installed development profile. Preserve its recovery marker
   `set_reboot_arg1=71`. On a shared installation, use the generated
   `tryboot.txt` and the selected bank's `trial.txt`. The marker can
   be 72 and an unarmed tryboot starts Pi OS.
3. To run that trial, start UART capture, then use
   `ssh rpi5.local "sudo -n reboot '0 tryboot'"`. Wait for the cable
   and ping from the paired checkout. An ordinary reboot from Pi OS
   selects the saved image on a standalone board.

Reusing the trial boots the files on the card. Building locally does
not update them. For deployment, follow the matching recipe for a
[one-shot image](running.md#one-shot-installation), [persistent store](running.md#persistent-pi-5-store)
or [editable desktop](running.md#edit-and-restart-the-pi-desktop-locally).
Keep the existing paired key, seed and services matched to the image.
Preserve the working `garden/`, `/garden.store`, `/garden-dev` and
[Pi OS recovery configuration](running.md#standalone-pi-5-and-recovery).

At handoff, close your UART reader, release KVM capture and tell the
next operator which boot, store, paired checkout and app are active.
