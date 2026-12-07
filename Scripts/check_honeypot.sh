#!/bin/bash
# Containment and health checks. Run as root.
#   sudo ./check_honeypot.sh                 before going live
#   sudo ./check_honeypot.sh --locked-down   after outbound is set to 443 only
# Exit code = number of FAILs.
MODE="${1:-}"
FAILS=0
pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; FAILS=$((FAILS+1)); }
warn() { echo "WARN  $*"; }

[ "$(id -u)" -eq 0 ] || { echo "Run as root (sudo)."; exit 1; }

# Cowrie
if systemctl is-active --quiet cowrie; then
  pass "cowrie service active"
  MAIN=$(systemctl show -p MainPID --value cowrie)
  for P in 2222 2223; do
    L=$(ss -tlnp | grep ":$P " | grep -o 'pid=[0-9]*' | head -1 | cut -d= -f2)
    if [ -z "$L" ]; then fail "nothing listening on $P"
    elif [ "$L" = "$MAIN" ]; then pass "service owns port $P (PID $MAIN)"
    else fail "port $P held by PID $L, service Main PID is $MAIN"; fi
  done
  [ "$(ps -o user= -p "$MAIN" | tr -d ' ')" != "root" ] && pass "cowrie not running as root" || fail "cowrie running as root"
else
  fail "cowrie service not active"
fi

# Admin SSH moved, honeypot ports not held by sshd
ss -tlnp | grep -q ':22022 ' && pass "admin sshd on 22022" || fail "nothing on 22022"
ss -tlnp | grep -E ':(22|23) ' | grep -q . && fail "something is listening directly on 22/23" || pass "nothing listening directly on 22/23"

# iptables redirects, live and persisted
for pair in "22 2222" "23 2223"; do
  set -- $pair
  iptables -t nat -C PREROUTING -p tcp --dport "$1" -j REDIRECT --to-ports "$2" 2>/dev/null \
    && pass "redirect $1 -> $2 live" || fail "redirect $1 -> $2 missing"
  grep -q -- "--dport $1 .*REDIRECT --to-ports $2" /etc/iptables/rules.v4 2>/dev/null \
    && pass "redirect $1 -> $2 persisted" || fail "redirect $1 -> $2 not in /etc/iptables/rules.v4"
done

# Services enabled on boot
for s in cowrie amazon-cloudwatch-agent; do
  systemctl is-enabled --quiet "$s" && pass "$s enabled on boot" || fail "$s not enabled on boot"
done
systemctl is-active --quiet amazon-cloudwatch-agent && pass "cloudwatch agent active" || fail "cloudwatch agent not active"

# IMDSv2 enforced: no-token request must be 401
CODE=$(curl -s -o /dev/null -m 5 -w '%{http_code}' http://169.254.169.254/latest/meta-data/)
[ "$CODE" = "401" ] && pass "IMDSv2 enforced (401 without token)" || fail "IMDS returned $CODE without a token (expected 401)"

# sshd hardening
SSHD=$(sshd -T 2>/dev/null)
echo "$SSHD" | grep -qi '^passwordauthentication no' && pass "sshd password auth off" || fail "sshd password auth is on"
echo "$SSHD" | grep -qi '^permitrootlogin yes' && fail "sshd permits root login" || pass "sshd root login not 'yes'"

# Housekeeping
USE=$(df / --output=pcent | tail -1 | tr -dc '0-9')
[ "$USE" -lt 85 ] && pass "disk ${USE}% used" || fail "disk ${USE}% used"
[ -f /var/run/reboot-required ] && warn "reboot required"
UPD=$(apt list --upgradable 2>/dev/null | grep -vc '^Listing')
[ "$UPD" -gt 0 ] && warn "$UPD packages upgradable"

# Outbound lockdown
if [ "$MODE" = "--locked-down" ]; then
  curl -s -o /dev/null -m 8 https://aws.amazon.com && pass "outbound https works" || fail "outbound https blocked"
  curl -s -o /dev/null -m 8 http://example.com && fail "outbound http (80) still works" || pass "outbound http blocked"
fi

echo "$FAILS failure(s)"
exit "$FAILS"
