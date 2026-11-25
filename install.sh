#!/bin/sh
# One-time setup for the Omnezia bar widget.
#
# It installs three root-owned pieces:
#   /usr/local/bin/omnezia-tunnel      the guarded tunnel helper (awg-quick up/down)
#   /etc/systemd/system/omnezia-tunnel@.service   a template unit that runs it
#   /etc/polkit-1/rules.d/10-omnezia.rules        lets the local user start/stop
#                                                 those units without a password
#   /etc/omnezia/owner               which account owns the tunnel configs
#
# Afterwards the widget runs `systemctl start omnezia-tunnel@<id>.service`
# unprivileged, polkit answers YES for those unit names only, and the helper
# reads configs from the recorded owner's ~/.config/omnezia/conf. No passwordless
# sudoers entry is involved.
#
# Run this once from a terminal (it asks for the password). Uninstalling is
# removing the four files it writes plus a daemon-reload.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
helper_path="/usr/local/bin/omnezia-tunnel"
unit_path="/etc/systemd/system/omnezia-tunnel@.service"
rules_path="/etc/polkit-1/rules.d/10-omnezia.rules"
owner_path="/etc/omnezia/owner"

if command -v sudo >/dev/null 2>&1; then
  root="sudo"
elif command -v pkexec >/dev/null 2>&1; then
  root="pkexec"
else
  echo "Neither sudo nor pkexec is available; root access is required." >&2
  exit 1
fi

if ! command -v awg-quick >/dev/null 2>&1 || ! command -v amneziawg-go >/dev/null 2>&1; then
  echo "AmneziaWG is not installed. Install the AUR packages first:" >&2
  echo "  paru -S amneziawg-go amneziawg-tools systemd-resolvconf" >&2
  exit 1
fi

if ! groups | tr ' ' '\n' | grep -qx wheel; then
  echo "This user is not in wheel. Either add it (sudo usermod -aG wheel $USER, then re-login)" >&2
  echo "or relax the group check in helper/10-omnezia.rules before installing." >&2
  exit 1
fi

uid="$(id -u)"
conf_root="${XDG_CONFIG_HOME:-$HOME/.config}/omnezia/conf"

echo "Installing the tunnel unit, helper, polkit rule and owner record (asked once)."
$root install -Dm 755 "$here/helper/omnezia-tunnel" "$helper_path"
$root install -Dm 644 "$here/helper/omnezia-tunnel@.service" "$unit_path"
$root install -Dm 640 "$here/helper/10-omnezia.rules" "$rules_path"
$root chown root:polkitd "$rules_path"

# The helper refuses configs outside this directory, owned by this uid. The
# widget reads the record to tell "not installed" from "no connections".
$root mkdir -p /etc/omnezia
printf 'OMNEZIA_UID=%s\nOMNEZIA_CONF_DIR=%s\n' "$uid" "$conf_root" | $root tee "$owner_path" >/dev/null
$root chmod 644 "$owner_path"

$root systemctl daemon-reload

echo
echo "Done. polkitd watches rules.d, so no shell restart is needed."
echo "Verify with a real tunnel id (no password should be asked):"
echo "  systemctl start omnezia-tunnel@omnezia0"
echo "  systemctl stop  omnezia-tunnel@omnezia0"
