---
name: hoprelay-design
description: How HopRelay's desktop app (gui/) applies the ar-dark-minimal-ui design language, and what Alex has approved. Use before designing, mocking up or implementing any screen, state or new feature in the GUI.
---

# HopRelay: how the design language applies

Read the global skill `ar-dark-minimal-ui` first: it is the language, and this file only says how HopRelay uses it. `reference.html`, next to this file, is the approved visual reference; open it in a browser before changing anything visual. The Slint app in `gui/` implements it; `docs/images/` holds captures of the real app.

## Approval status

| Part | Status |
|---|---|
| The language, the rail with icons, the down states | Approved by Alex. |
| Setup tab | Approved. |
| Relay tab: links in series, services as branches with switches | Approved. A version that chained the services in series was rejected: it looked like hops between them. |
| Laptop off state; Shut down as a visible button confirmed in place | Approved. A single-key shortcut for shutting down was rejected. |
| Laptop tab: gauge strip on top, 2 by 2 subject blocks below | Approved. A direct redraw of a layout Alex brought was rejected: he wanted it adapted, not copied. Rejected before: a dotted bar on every row (overused), titled groups of plain text rows (lifeless), one row per single reading (values that belong together were split). |

## Subject

HopRelay relays connections: this PC, then the laptop, then the VPN, then the services behind it.

## Signature: the rail

A column of icons joined by a dotted line. Dots travel along a link while it is alive. A link that is down stops and goes dark, its icon becomes a warning, and everything after it dims.

It is true on the Relay tab (the path) and on the Setup tab (a sequence, drawn still, with done marks). It is not true on the Laptop tab, which is a set of readings.

## Assigned colors

| Color | Meaning |
|---|---|
| Green | The laptop link works; a step is done. |
| Purple | VPN and network. |
| Blue | Services and anything the user switched on. |

## Tabs

| Tab | Content kind | Form |
|---|---|---|
| Relay | A path, plus things used through it | Rail for this PC, laptop and VPN; services branch off one trunk below the VPN, each with a switch. A branch moves only while its service is switched on. |
| Laptop | Gauges and independent readings | A strip of four gauges (temperature, processor, memory, disk); below, four subject blocks (power, Windows, network, HopRelay). Uptime and pending restart belong to Windows, battery health to power. |
| Setup | A sequence | Still rail with done, current and pending steps. Bundle is a step; Reset sits at the end. |

## States

| Situation | Headline | Rail |
|---|---|---|
| All good | Online | All links colored and moving. |
| Laptop off (the everyday start: Alex shuts it down when done) | Laptop off | Orange dots leave this PC; laptop dim, with what to do: turn it on and connect the VPN. Calm, not an error. |
| Key rejected | Key not accepted | Laptop link pink, says to run the bundle. |
| VPN dropped | VPN down | VPN icon becomes a warning, line below is still, services dim. |
| Unplugged | On battery | Laptop shows level and time left with a dotted bar. |
| Service unreachable | Online | Only that service turns pink, with the reason as its tag. |

Laptop tab headlines: "Healthy" when nothing needs attention; the problem's name when there is one ("Restart pending", "On battery", "Running hot"); "N things to check" when there are several.

While plugged in, the battery is only a plug icon; the level appears as a gauge only on battery.

## Actions

The Laptop tab has a Shut down button beside the headline, with no shortcut, confirmed in place. Reset on the Setup tab follows the same rule. The VPN drops when the laptop sleeps and it is on Wi-Fi, so there is no schedule and no wake from the PC.

Closing the window hides the app to the notification area; quitting is only from the tray icon's menu.

## Where a new feature goes

1. It tells whether the relay works right now: Relay tab, on the link it belongs to.
2. It is used through the relay: a service row on the Relay tab.
3. It is a reading about the laptop that does not break the relay: a row on the Laptop tab.
4. It is done once or rarely: a Setup step.

## Writing

English in the app. "Browser", not "SOCKS tunnel"; "Delay from this PC", not "RTT". In mockups and docs use only RFC 5737 addresses, `127.0.0.1` and `example.com`; the repo's hygiene test fails on real ones.

## Slint notes

- Pure black visuals with no panel strokes or shadows; layout lives in declarative `.slint` files under `gui/ui/` (`theme.slint`, `components.slint`, `tab_relay.slint`, `tab_laptop.slint`, `tab_setup.slint`, `app.slint`).
- The rail, switches, keycaps, dotted bars, and dark minimal scrollbar (`HopScrollArea`) are custom Slint components. Advance the animation phase only while a link is alive and the window is visible (never while hidden in the tray).
- Embed Geist, Geist Mono and Lucide via `.slint` font imports; check the binary size afterwards.
- Number keys switch tabs, arrows move the selection, and the footer shows the keys that work on the selected row.
