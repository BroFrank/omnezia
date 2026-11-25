# Omnezia

A small AmneziaWG VPN client for the Omarchy bar.

- Paste or read a `vpn://` access key, keep several connections, rename them, mark one primary, delete (asks first).
- Left click the icon opens the panel. **Right click toggles the primary tunnel** without opening anything.
- The panel shows the server, live speed, ping and the traffic moved during the current session.

## Requirements

- Arch Linux with Hyprland/Omarchy.
- `amneziawg-go` (userspace AmneziaWG, AUR) and `amneziawg-tools` (`awg`, `awg-quick`, AUR).
- `systemd-resolvconf`, because `awg-quick` hands the tunnel's DNS to `resolvconf`; without it the start step fails and the tunnel is torn down.

```sh
paru -S amneziawg-go amneziawg-tools systemd-resolvconf
```

## Setup

1. Install the plugin: copy this directory to
   `~/.config/omarchy/plugins/brofrank.omnezia` (a plain copy — a symlinked plugin
   dir warns that the module path is outside the config folder and its inner files
   are not watched), and place the widget in `~/.config/omarchy/shell.json`
   (`centerBegin`, `centerEnd`, or `right` — never the bare `center` list).
   `omarchy-shell shell rescanPlugins` picks it up.
2. Run the privilege setup once, from a terminal (it asks for your password once):

```sh
./install.sh
```

That installs four root-owned pieces:

- `/usr/local/bin/omnezia-tunnel` — runs `awg-quick up|down` for one config, guarded so
  it only accepts a tunnel name, a config directory recorded in `/etc/omnezia/owner`,
  and files owned by that uid with no world-readable bit;
- `/etc/systemd/system/omnezia-tunnel@.service` — a template unit wrapping the helper;
- `/etc/polkit-1/rules.d/10-omnezia.rules` — answers `manage-units` with `RESULT_YES`
  for `omnezia-tunnel@…` start/stop jobs from an active local session in `wheel`;
- `/etc/omnezia/owner` — which account owns the tunnel configs.

The widget then runs `systemctl start omnezia-tunnel@<id>.service` unprivileged and
polkit says yes, so turning the VPN on and off costs no password and no passwordless
sudoers entry is created. Uninstalling is deleting those four files and reloading
systemd (`sudo systemctl daemon-reload`).

Everything the widget *reads* needs no privilege: interface presence comes from
`ip -o link show`, counters from `/sys/class/net/<iface>/statistics/`, and ping
is a normal `ping`.

## Keys

`vpn://` + base64url of one of:

- a plain WireGuard/AmneziaWG INI config (third-party exports);
- a zlib-compressed Amnezia JSON key — the config is taken from
  `containers[].awg.lastConfig`, or rebuilt from the raw fields on older keys;
- a gateway key (`000000ff…`) — **not supported**: it holds an API credential,
  not a tunnel, and fetching the config needs the Amnezia client. It is reported
  as such instead of guessed at.

AWG detection follows the config fields: any of `Jc/Jmin/Jmax`, `S1–S4`, `H1–H4`,
`I1–I5`, `HeaderProtectionKey`, `ContentPaddingAddition`, `RejectAfterTime`,
`RekeyTimeout`, `RekeyAfterTime`, `KeepaliveTimeout`, `MaxHandshakeAttempts`, or
`RandomTrailers`/`DisableCookies` set marks AmneziaWG; the 3.x fields mark AWG 3.1.

## Storage

```
~/.config/omnezia/connections.json   # display data only, no keys
~/.config/omnezia/conf/<id>.conf     # the key itself, 0600, dir 0700
```

The interface name is `<id>`, which is also the config basename — that is what
`awg-quick` requires (name = file name, `[a-zA-Z0-9_=+.-]{1,15}`).

## Panel

| Action | Mouse | Keyboard |
| --- | --- | --- |
| Open / close | left click icon | — |
| Toggle primary tunnel | right click icon, hero switch | `t`, Enter on the header |
| Toggle one connection | click its row | Enter on the row |
| Rename | pencil in the row | `r` on the row, Enter commits |
| Make primary | star in the row | — |
| Delete | ✕ in the row, then confirm | `Delete` on the row, Enter confirms |
| Read key from clipboard | button | `c` |
| Focus the key field | click it | `/` |

## Icon

`assets/omnezia.svg` is a simplified rendition of the supplied artwork. The
original excalidraw paths turn into an unreadable blob at the bar's 22px slot,
so the ring, the five inner strokes, and the five rays were redrawn as clean
geometry. It ships white and is tinted through `layer.color`, so it follows the
theme wherever the widget draws it.
