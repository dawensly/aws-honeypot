# AWS Honeypot

A cloud SSH and Telnet honeypot on AWS. [Cowrie](https://github.com/cowrie/cowrie) runs on a single EC2 instance in an isolated VPC, answers on the default ports (22 and 23), and ships every event to CloudWatch Logs. Collected for about nine days (2026-11-22 to 2026-11-30), then analyzed with CloudWatch Logs Insights.

> **Status: complete.** Data collection is finished and the infrastructure is being torn down. The planned Lambda → DynamoDB pipeline was **skipped on purpose** (see [Deviations from the original plan](#deviations-from-the-original-plan)). The day-by-day story, including every mistake, is in [BUILD_LOG.md](./BUILD_LOG.md).

## Summary

- **~60,300 log records** (27.9 MB) captured in CloudWatch between Nov 22 and Nov 30.
- **588 file-download events** across 15 unique file hashes, one hash accounting for 523 of them.
- Most credential attempts were the same handful of guesses (`admin/admin`, `root/root...`), plus a surprising amount of **non-login protocol probes** (HTTP, SIP, PJL, Nmap, DAAP) landing in the username field.
- Total cost: $11 (roughly $0.37/day for a t3.micro plus a public IPv4 address).

## Key findings

All tables come from the CSVs in [`Results/`](./Results/). Source IPs are masked to the /24.

**Top credentials tried** (`results/top-credentials.csv`). Note that Cowrie lets `root` in with most passwords, so "attempts" include logins that succeeded.

|Credential|Attempts|
|---|---|
|`admin` / `admin`|1,222|
|`root` / `root3245gs5662d34111111111`|389|
|`rootssssss23424123123` / same|170|
|`root` / `jvbzd`|57|
|(empty) / (empty)|33|

Top usernames: `admin` 1,261 · `root` 1,217. Top passwords: `admin` 1,229 · `root3245gs5662d34111111111` 434 · (empty) 177 · `123456` 33.

**Many "usernames" are not usernames.** Raw protocol probes show up in the credential fields, for example `GET / HTTP/1.0`, `OPTIONS sip:nm SIP/2.0`, `\x1b%-12345X@PJL INFO ID` (printer language), `LO_SERVER_CLIENT_PAIR / Nmap`, and DAAP headers. Scanners spray every service's handshake at every port and Cowrie logs whatever arrives. These were probably mostly on Telnet, but I did not split the data by protocol, so that is an inference.

**File drops** (`session.file_download`, 588 events, 15 hashes):

|What|Events|Distinct IPs|Notes|
|---|---|---|---|
|SSH public key written to `authorized_keys` (hash `a8460f44…`)|523|334|361 targeted `/root/.ssh/authorized_keys`, 162 went to `/home/<guessed user>/.ssh/authorized_keys` (`test`, `vagrant`, `tomcat7`, `flink`, …). A persistence attempt: plant a key, log in later.|
|`/etc/hosts.deny`|18|16||
|`/home/.d`|9|9||
|`/root/t`|5|5||
|`/tmp/.eni_p*`, `/tmp/.emi` probes|~13|1|Single source, looks like a probe for writable locations|

The 523 key-planting events are the headline: one key, 334 different IPs, so many scanners share one toolkit or one operator.

**Source concentration.** One /24 (`77.239.124.xxx`) produced 33 of the 588 file-drop events. Full masked list in `results/file-drop-source-networks-masked.csv`.

**Dropped binaries.** 12 ELF files were captured. Architectures: ARM (3), AArch64 (1), i386 (1), x86-64 (3), MIPS little-endian (2), MIPS big-endian (1), one unclassified. The mix of ARM and MIPS is what IoT-targeting botnets look like. They were identified with `file` only. **They were never executed**, and no VirusTotal hash lookups were done.

**Not investigated.** Four hashes on disk (`66e89abd…`, `94f2e4d8…`, `6d1fe6ab…`, `e3b0c442…`) do not appear in the 15 `file_download` rows, and several hundred `redir_*` files were also on disk. Cowrie stores both downloads and `wget`/`curl` redirect captures there, but I did not work out the difference. `e3b0c442…` is the SHA-256 of an empty file.

## Architecture

```
 Internet scanners
        │  22 (SSH), 23 (Telnet)
        ▼
 ┌─────────────── Security group ───────────────┐
 │ in:  22, 23 ← 0.0.0.0/0   22022 ← my IP /32 │
 │ out: 443 only                                │
 └───────────────────────┬──────────────────────┘
                         ▼
 ┌─ EC2 t3.micro, dedicated VPC 10.0.0.0/16 ────────────────┐
 │  iptables nat PREROUTING: 22 → 2222, 23 → 2223           │
 │  Cowrie (user ubuntu, systemd) ──► var/log/cowrie/*.json │
 │  sshd (real admin) on 22022                              │
 │  CloudWatch agent ───────────────────────────────┐       │
 └──────────────────────────────────────────────────┼───────┘
                                                    ▼  HTTPS 443
                                  CloudWatch Logs: /honeypot/cowrie
                                                    │
                                                    ▼
                                  Logs Insights queries → CSV → results/
```

## Design decisions

|Decision|Why|
|---|---|
|**Dedicated VPC** (`10.0.0.0/16`, one public subnet, us-east-2)|The honeypot has no route to anything else in the account.|
|**iptables redirect** instead of authbind or setcap|Cowrie stays fully unprivileged on 2222/2223; rules are easy to toggle during testing. Side effect: Cowrie logs `dst_port` 2222/2223, not 22/23.|
|**Real sshd moved to 22022**, My IP /32 only|Frees port 22 for the honeypot. On Ubuntu 26 this has to be done in the `ssh.socket` unit, not `sshd_config`.|
|**Elastic IP**|A public IP that changes on stop/start would break the data over weeks.|
|**IMDSv2 required**|Harder to steal instance credentials if the box is compromised. Verified: `401` without a token, `200` with one.|
|**Outbound locked to 443**|Open outbound would let an attacker use the fake shell to reach other targets. Set only _after_ package installs.|
|**Instance role scoped to one log group**|Inline policy `cowrie-log-group-only` (see [`iam/`](https://claude.ai/chat/iam/)): three actions on one log group, nothing else. No SSM.|
|**Ports 22/23 opened last**|Only after the CloudWatch pipeline was verified with traffic from my own IP, so no early attacks were missed.|
|**STANDARD log class, 30-day retention**|IA class drops features and can't be changed later; never-expire is the default and would grow forever.|
|**AWS Budget ($20) excluding Credit and Refund**|The account runs on credits, which would otherwise keep the budget at ~$0 forever and it would never alert.|
|**Logs Insights instead of DynamoDB**|See below.|

## Accepted risks

- **Outbound 443 is open**, so the fake shell can fetch HTTPS files (`wget https://…`). Needed for the CloudWatch agent and Cowrie's own downloads; lockdown to 443 was the best compromise short of a VPC endpoint.
- **Cowrie runs as `ubuntu`**, a user with sudo. A Cowrie escape would be a privileged compromise. A dedicated no-sudo user would be better; I only noticed this late.
- **The CloudWatch agent runs as root** so it can read Cowrie's log under `/home/ubuntu`. It only reads one file, and the instance role can only write to one log group.
- **`downloads/` contains real malware.** Never open, run, copy off the box, or upload it.

## Repository layout

```
.
├── README.md
├── BUILD_LOG.md              day-by-day log with problems and fixes
├── Scripts/
│   ├── install_cowrie.sh
│   ├── enable_telnet.sh
│   ├── setup_cowrie_service.sh
│   ├── move_admin_ssh.sh
│   ├── setup_iptables.sh
│   ├── install_cloudwatch_agent.sh
│   └── check_honeypot.sh
├── IAM/
│   └── cowrie-log-group-only.json
└── Results/                  aggregated query output, IPs masked
```

**Never commit:** the `.pem` key, `downloads/` (malware), or any file containing full attacker IPs or your AWS account ID. Add a `.gitignore` before the first commit.

## Reproducing it

The scripts are the repeatable half. The AWS-console half is manual. **The scripts were written from my notes after the fact and have not been run end-to-end on a fresh instance**, so treat them as a starting point and read each one before running it.

### 1. AWS console (manual)

1. **Budget:** create a cost budget and confirm its scope _excludes_ the Credit and Refund charge types.
2. **VPC:** dedicated VPC with one public subnet and an internet gateway.
3. **Security group:** inbound **22022 from My IP only** at first. Do **not** open 22/23 yet. Leave outbound open for setup.
4. **EC2:** Ubuntu Server LTS, t3.micro, **IMDSv2 required**, in that VPC/subnet. Allocate and associate an **Elastic IP**.
5. **IAM:** role `EC2-CloudWatchAgent-Role` (trusted entity: EC2), inline policy from `iam/cowrie-log-group-only.json` with your region and account ID filled in. Attach it to the instance.
6. **CloudWatch:** pre-create log group `/honeypot/cowrie` (STANDARD class, 30-day retention) so `logs:CreateLogGroup` isn't needed.

### 2. On the instance, in this order

Keep your first SSH session open until a second one works on the new port.

|Step|Script|Run as|
|---|---|---|
|1|`move_admin_ssh.sh` (stage 1: listen on 22 _and_ 22022). Add 22022 to the security group first. Log in on 22022 from a second terminal.|root|
|2|`move_admin_ssh.sh --finalize` (drops port 22)|root|
|3|`install_cowrie.sh`|ubuntu|
|4|`cowrie stop`, because `install_cowrie.sh` ends with a manual `cowrie start` and a stray process will fight the service for port 2222|ubuntu|
|5|`enable_telnet.sh`|ubuntu|
|6|`setup_cowrie_service.sh`|root|
|7|`setup_iptables.sh`|root|
|8|`install_cloudwatch_agent.sh`|root|
|9|`check_honeypot.sh`, then test the redirect from your own machine against ports 22 and 23|root|
|10|`sudo apt update && sudo apt upgrade -y`|root|
|11|Console: open 22 and 23 to `0.0.0.0/0` (IPv4 only), set outbound to 443 only||
|12|`check_honeypot.sh --locked-down`|root|

### 3. Analysis

CloudWatch → Logs Insights → select `/honeypot/cowrie`, **set the time range first** (the default is only the last hour). Example, top credentials:

```
filter eventid = "cowrie.login.failed" or eventid = "cowrie.login.success"
| stats count(*) as attempts by username, password
| sort attempts desc
| limit 20
```

Download results with Actions → Download CSV. Use the JSON `timestamp` field, not CloudWatch's, which is the ingestion time and can be seconds (or, after an agent restart, hours) off.

## Deviations from the original plan

- **Lambda → DynamoDB pipeline skipped.** The plan was CloudWatch → Lambda → DynamoDB for long-term storage. I didn't get to it and by the end the CloudWatch data was already complete and queryable with Logs Insights, which answers every question I had. With a 30-day retention and a ~9-day run, nothing expired. DynamoDB would have added permissions, code to maintain, and cost, for no new insight. For a longer run, or analysis beyond 30 days, I'd build it.
- **Outbound lockdown** happened before going live, not "at the end", so the box was never exposed with open egress.
- **SSM/IAM permissions** from the first draft were removed. They aren't needed to ship logs and would be dangerous on a box meant to be attacked.
- **Install directory** is `~/honeypot`, not the `~/my-honeypot` of the first draft.

## Lessons learned

- **"Port answers" ≠ "service is healthy."** A stray hand-started `twistd` was serving traffic while the systemd unit sat idle. Always compare the PID on the port with the service's Main PID.
- **Systemd's minimal `PATH`** breaks launchers that call other tools by name. Read the journal, not just `status`; a check taken 30 ms after start proves nothing.
- **Ubuntu's `ssh.socket`** owns the listening port. And `BindIPv6Only=ipv6-only` means a bare `ListenStream=22022` binds IPv6 only: list `0.0.0.0:PORT` and `[::]:PORT`.
- **"Connection refused" vs. timeout** tells you which layer to look at (instance vs. security group).
- **Check the nat table counters** (`iptables -t nat -L PREROUTING -n -v`) when nothing shows up in the logs.
- **Scanners are mostly lazy.** A tiny list of credentials and one SSH key account for most traffic; the interesting part is what they try to _plant_.
- **Add the new IAM policy before removing the old one.**

## Cost

Estimate: ~$0.37/day (t3.micro + public IPv4). CloudWatch stayed within the 5 GB free tier (~28 MB of logs).

## Teardown

Terminate the instance → release the Elastic IP (it bills while unattached) → delete the log group once the write-up is done → delete the VPC → delete the IAM role → check the Billing page the next day. Checklist in [BUILD_LOG.md](./BUILD_LOG.md).