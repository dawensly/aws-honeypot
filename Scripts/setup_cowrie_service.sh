#!/bin/bash
# Run Cowrie under systemd. Run as root. Run `cowrie stop` first (install_cowrie.sh ends with a manual start).
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "Run as root (sudo)."; exit 1; }

USER_NAME="${COWRIE_USER:-${SUDO_USER:-ubuntu}}"
HOME_DIR=$(getent passwd "$USER_NAME" | cut -d: -f6)
COWRIE_DIR="${COWRIE_DIR:-$HOME_DIR/honeypot}"
VENV="$COWRIE_DIR/cowrie-env"
[ -x "$VENV/bin/twistd" ] || { echo "No twistd at $VENV/bin. Run install_cowrie.sh first."; exit 1; }

if pgrep -x twistd >/dev/null && ! systemctl is-active --quiet cowrie; then
  echo "A twistd process is already running outside systemd. Run 'cowrie stop' (as $USER_NAME) first."
  exit 1
fi

cat > /etc/systemd/system/cowrie.service <<UNIT
[Unit]
Description=Cowrie honeypot
After=network.target

[Service]
Type=simple
User=$USER_NAME
WorkingDirectory=$COWRIE_DIR
Environment="PATH=$VENV/bin:/usr/local/bin:/usr/bin:/bin"
ExecStart=$VENV/bin/twistd --nodaemon --umask=0022 --pidfile= --logger cowrie.python.logfile.logger cowrie
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable --now cowrie
sleep 5
systemctl status cowrie --no-pager | head -8

MAIN=$(systemctl show -p MainPID --value cowrie)
LISTEN=$(ss -tlnp | grep ':2222 ' | grep -o 'pid=[0-9]*' | head -1 | cut -d= -f2 || true)
echo "Main PID: $MAIN   PID on 2222: ${LISTEN:-none}"
if [ "$MAIN" = "${LISTEN:-}" ]; then echo "OK: the service owns the port."; else echo "WARNING: PIDs differ, something else holds 2222."; exit 1; fi
