# Print Downstairs

A menu-bar app for macOS. Print from your normal print dialog even when the
printer is on a different Wi-Fi network: the app holds the print queue, hops
over to the printer's network, lets the jobs print, and hops back.

## How it works

The trick is that the print queue is **held**, not failed.

1. The CUPS queue for the printer is kept paused (`cupsdisable`) while you are on
   your home network. You print normally from any app (Safari, Pages, Preview).
   The job lands in the queue and waits instead of erroring out.
2. When you start a run, the app joins the printer's Wi-Fi network, waits for a
   DHCP address, releases the queue (`cupsenable`), and polls until every job has
   printed.
3. It pauses the queue again and rejoins your home network, then logs how long
   you were off your own network.

None of this needs sudo. Being in the `_lpadmin` / `_lpoperator` groups is enough,
and every admin user on macOS is.

To tell which network you're on, the app looks at the **MAC address of the
default gateway**, not the network name. macOS 15 hides network names from
command-line tools unless the app has Location permission, and the gateway MAC
needs no permission. It also still tells two networks apart when both routers
use 192.168.1.0/24.

## Setup

Click the printer icon in the menu bar and set three things:

- **Home network** — the Wi-Fi network you are normally on
- **Shop network** — the Wi-Fi network the printer is on
- **Printer** — the CUPS printer queue

Then use **Print now** to send the waiting jobs, or turn on **Print
automatically when a job appears** to let it run on its own. Leave automatic
off at first, so you can watch a cycle before trusting it.

If macOS already knows the printer's network, the saved password is used. If
joining fails, use **Set shop Wi-Fi password…** to store one in your login
keychain. Passwords are never kept in plain settings.

The menu also has **Run diagnostics**, **Open timing log** and a Location
access status line.

## Timing

The timing log is at `~/Library/Logs/PrintDownstairs.log`. Look for the
`NETWORK AWAY` line, which shows how long the switch took:

```
── cycle start · 1 job(s) waiting
   on PrinterNetwork as 192.168.0.44 — 6.3s
   queue drained — 11.8s
   out 6.3s | print 11.8s | back 7.1s
── NETWORK AWAY 25.2s · total 25.4s
```

## Build

Needs macOS 13 or newer and the Xcode Command Line Tools (`swiftc`).

```bash
./build.sh && open build/PrintDownstairs.app
```

To launch it at login: System Settings → General → Login Items → add the app.

macOS only lets an app switch Wi-Fi networks if it has Location permission.
That permission only sticks for a properly signed app, so `build.sh` signs with
your Apple Development or Developer ID certificate if it finds one. Without
one it signs ad hoc, and Location access may not persist.

## Known limits

- **AP/client isolation** on the printer's network blocks traffic from your Mac
  to the printer even when you're joined correctly. Software can't get around
  it; it shows up as a timeout waiting for the queue to drain.
- The keychain password is passed to `/usr/bin/security` as an argument, so it
  is briefly visible in `ps`. Fine for personal use, but it should be fixed
  before sharing the app widely.
- Quitting the app un-pauses the queue, so you are never left with a silently
  paused printer.

## Licence

MIT — see [LICENSE](LICENSE).
