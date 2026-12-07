#!/bin/bash
# Install the CloudWatch agent and ship Cowrie's JSON log. Run as root.
# Prerequisites (AWS console):
#   - IAM role with the policy in iam/cowrie-log-group-only.json attached to this instance
#   - log group /honeypot/cowrie created (STANDARD class), or give the role logs:CreateLogGroup
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "Run as root (sudo)."; exit 1; }

USER_NAME="${COWRIE_USER:-${SUDO_USER:-ubuntu}}"
HOME_DIR=$(getent passwd "$USER_NAME" | cut -d: -f6)
COWRIE_DIR="${COWRIE_DIR:-$HOME_DIR/honeypot}"

case "$(dpkg --print-architecture)" in
  amd64) ARCH=amd64 ;;
  arm64) ARCH=arm64 ;;
  *) echo "Unsupported architecture"; exit 1 ;;
esac

cd "$(mktemp -d)"
apt-get update -y
wget "https://amazoncloudwatch-agent.s3.amazonaws.com/ubuntu/$ARCH/latest/amazon-cloudwatch-agent.deb"
dpkg -i -E ./amazon-cloudwatch-agent.deb

# run_as_user root: the log lives under the Cowrie user's home, which the cwagent user can't read.
cat > /opt/aws/amazon-cloudwatch-agent/bin/config.json <<JSON
{
  "agent": {
    "run_as_user": "root"
  },
  "logs": {
    "logs_collected": {
      "files": {
        "collect_list": [
          {
            "file_path": "$COWRIE_DIR/var/log/cowrie/cowrie.json",
            "log_group_class": "STANDARD",
            "log_group_name": "/honeypot/cowrie",
            "log_stream_name": "{instance_id}",
            "retention_in_days": 30
          }
        ]
      }
    }
  }
}
JSON

/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config -m ec2 -s -c file:/opt/aws/amazon-cloudwatch-agent/bin/config.json

systemctl enable amazon-cloudwatch-agent
echo "Check the log group in the console. If nothing arrives: /opt/aws/amazon-cloudwatch-agent/logs/amazon-cloudwatch-agent.log"
