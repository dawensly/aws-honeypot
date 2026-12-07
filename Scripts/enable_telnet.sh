#!/bin/bash
# Enable Telnet in Cowrie's config (listens on 2223). Run as the Cowrie user, not root.
# Restart afterwards: sudo systemctl restart cowrie
set -euo pipefail
COWRIE_DIR="${COWRIE_DIR:-$HOME/honeypot}"
CFG="$COWRIE_DIR/etc/cowrie.cfg"

mkdir -p "$COWRIE_DIR/etc"
[ -f "$CFG" ] || touch "$CFG"

if grep -q '^\[telnet\]' "$CFG"; then
  # Inside the [telnet] section: replace 'enabled', or insert it right after the header.
  if sed -n '/^\[telnet\]/,/^\[/p' "$CFG" | grep -q '^enabled'; then
    sed -i '/^\[telnet\]/,/^\[/ s/^enabled.*/enabled = true/' "$CFG"
  else
    sed -i '/^\[telnet\]/a enabled = true' "$CFG"
  fi
else
  printf '\n[telnet]\nenabled = true\n' >> "$CFG"
fi

echo "--- [telnet] section ---"
sed -n '/^\[telnet\]/,/^\[/p' "$CFG"
