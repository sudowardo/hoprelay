---
name: HopRelay
colors:
  bg: "#000000"
  sel: "#0E0E10"
  line: "#1D1D20"
  off: "#2A2A2E"
  fg: "#FFFFFF"
  mid: "#8B8B92"
  dim: "#55555B"
  green: "#34D17A"
  purple: "#A970FF"
  blue: "#4AA8FF"
  yellow: "#FFD43B"
  orange: "#FF9F2E"
  pink: "#FF4F9A"
  switch-off: "#26262A"
  switch-knob-off: "#6A6A70"
  bar-track: "#232326"
typography:
  sans: Geist
  mono: Geist Mono
  icons: lucide
---

# HopRelay Design

Dark, minimal, typographic desktop UI for `gui/` (Slint 1.19 + Rust). Visual captures of the real app live in `docs/images/`.

## Principles

1. **Content decides the form.** Choose the layout that matches what a screen actually represents instead of repeating one pattern everywhere.
2. **One signature, used only where true.** HopRelay's signature is the **rail** — a vertical dotted line linking icons along a path. It appears on Relay (the live network path) and Setup (an ordered sequence, drawn still), and never on Laptop (independent readings).
3. **Quiet until something is wrong.** A healthy item takes one line. Extra lines, warnings, and attention colors are reserved for items that need attention.
4. **Type and black do the layout.** Pure `#000000` background with no cards, panel borders, or drop shadows. Hierarchy comes from size, weight, spacing, hairlines (`#1D1D20`), and three text tones (`#FFFFFF`, `#8B8B92`, `#55555B`).
5. **Color is a legend.** Every color carries one meaning; never use color purely for decoration.
6. **Motion means live.** Dotted links animate only while the connection is active and the window is visible (never while hidden in the tray).

## Color Legend

| Color | Hex | Meaning |
|---|---|---|
| Green | `#34D17A` | Laptop link works; a setup step is complete. |
| Purple | `#A970FF` | VPN and network. |
| Blue | `#4AA8FF` | Services and anything the user switched on. |
| Yellow | `#FFD43B` | Needs attention soon, still working (e.g. restart pending). |
| Orange | `#FF9F2E` | Waiting, degraded, or pending (e.g. laptop off, on battery, inline Authenticator code prompt). |
| Pink | `#FF4F9A` | Broken, unreachable, or destructive confirmation. |

## Typography & Components

- **Geist** for UI copy; **Geist Mono** only for addresses, hostnames, ports, commands, and keycaps. Sentence case everywhere (no all-caps labels).
- **Scale:** headline `42px` (weight `400`, `-1px` tracking), subject state `20px`, row name `15px` (`500`), body/labels `13px`, secondary/tags `12–12.5px`, keycaps `10.5px` mono (`1px` border, `4px` radius).
- **Switches** take their row's active color (blue when running, orange when awaiting MFA).
- **Dotted bars** (`2px` tall) live only inside Laptop gauges and the on-battery indicator — never repeated on every row.
- **Destructive actions** (`Shut down` on Laptop, `Reset` on Setup) use a visible button with no single-key shortcut and confirm in place (turning into the pink action button plus `Cancel`, with `Esc` to cancel — no modal dialogs).

## Tabs

| Tab | Content kind | Form |
|---|---|---|
| **Relay** (`1`) | Network path + services used through it | Rail for This PC -> Laptop -> VPN; services and Browser hang off a shared trunk below VPN as branches with switches (never chained in series). Headless 2-hop services expand an inline Authenticator code input beneath their row. |
| **Laptop** (`2`) | Gauges + independent readings | Top strip of four gauges (temperature, processor, memory, disk); below, a 2x2 grid of subject blocks (Power, Windows, Network, HopRelay). Plugged-in battery shows only a plug icon; battery level bar appears only on battery. |
| **Setup** (`3`) | Ordered sequence | Still rail with done, current, and pending steps: Key, Laptop, Laptop bundle, Services, Local domains, Reset. |

## Headlines & States

| Screen / Situation | Headline | Visual treatment |
|---|---|---|
| Relay — all good | `Online` | Colored links moving; switches control each branch. |
| Relay — laptop off | `Laptop off` | Orange dots leave This PC; laptop dim with calm next step. |
| Relay — host key untrusted | `Key not accepted` | Laptop link pink with inline fingerprint scan/trust controls. |
| Relay — VPN dropped | `VPN down` | VPN icon becomes warning; trunk still; services dim. |
| Relay — on battery | `On battery` | Laptop row shows dotted battery bar and remaining time. |
| Relay — service unreachable | `Online` | Only that service turns pink with inline reason tag. |
| Laptop — healthy / issues | `Healthy` / problem name / `N things to check` | Headline stays white; attention color stays on the affected gauge or block. |

## Where New Features Go

1. Tells whether the relay works right now -> **Relay**, on the link it belongs to.
2. Used through the relay -> a service row on **Relay**.
3. Laptop reading that does not break the relay -> **Laptop** gauge or subject block.
4. Configured once or rarely -> a **Setup** step.

## Writing & Slint Implementation Notes

- Keep copy in plain English (`Browser`, not `SOCKS tunnel`; `Delay from this PC`, not `RTT`).
- Use only RFC 5737 (`192.0.2.x`), `127.0.0.0/8`, and `example.com` in mockups, demo data, and docs.
- Declarative UI lives in `gui/ui/` (`theme.slint`, `components.slint`, `tab_relay.slint`, `tab_laptop.slint`, `tab_setup.slint`, `app.slint`); embed Geist, Geist Mono, and Lucide fonts via `theme.slint`.
- Closing the window hides to the tray icon; quitting happens only from the tray menu.
- Number keys (`1`/`2`/`3`) switch tabs, arrows move selection, and the footer lists the active row's keycaps. Pause single-key shortcuts while any input form or inline OTP prompt is open.
