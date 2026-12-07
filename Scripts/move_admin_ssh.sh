#!/bin/bash
# Move the real sshd to port 22022 (Ubuntu 26 uses systemd socket activation).
# Run as root. Two stages so you never lock yourself out:
#   sudo ./move_admin_ssh.sh             stage 1: listen on 22 AND 22022
#   (open 22022 in the security group, log in on 22022 from a SECOND terminal)
#   sudo ./move_admin_ssh.sh --finalize  stage 2: listen on 22022 only
# BindIPv6Only=ipv6-only on the stock unit means a bare port binds IPv6 only,
# so each address is listed explicitly.
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "Run as root (sudo)."; exit 1; }

DIR=/etc/systemd/system/ssh.socket.d
mkdir -p "$DIR"

{
  echo "[Socket]"
  echo "ListenStream="
  if [ "${1:-}" != "--finalize" ]; then
    echo "ListenStream=0.0.0.0:22"
    echo "ListenStream=[::]:22"
  fi
  echo "ListenStream=0.0.0.0:22022"
  echo "ListenStream=[::]:22022"
} > "$DIR/override.conf"

systemctl daemon-reload
systemctl restart ssh.socket
echo "--- listeners ---"
ss -tlnp | grep -E ':22\b|:22022' || true
if [ "${1:-}" != "--finalize" ]; then
  echo "Stage 1 done. Keep this session open, test 'ssh -p 22022' from a second terminal, then run with --finalize."
fi
