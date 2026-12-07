#!/bin/bash
# Redirect 22 -> 2222 and 23 -> 2223 and persist the rules. Run as root.
# Do this only AFTER real sshd is on 22022 (otherwise you lock yourself out).
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "Run as root (sudo)."; exit 1; }

if ss -tlnp | grep -qE 'sshd.*:22\b|:22 .*sshd'; then
  echo "sshd is still listening on port 22. Run move_admin_ssh.sh --finalize first."
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive
apt-get install -y iptables-persistent

add_rule() {  # $1=from $2=to
  iptables -t nat -C PREROUTING -p tcp --dport "$1" -j REDIRECT --to-ports "$2" 2>/dev/null \
    || iptables -t nat -A PREROUTING -p tcp --dport "$1" -j REDIRECT --to-ports "$2"
}
add_rule 22 2222
add_rule 23 2223

netfilter-persistent save
echo "--- live rules ---"
iptables -t nat -L PREROUTING -n
echo "--- saved in /etc/iptables/rules.v4 ---"
grep REDIRECT /etc/iptables/rules.v4
