# Build Logs

Day-by-day record of building the [AWS Honeypot](README.md): what I did, what broke, and what I learned. Entries are in chronological order. Items marked `[fill in]` are things I still need to look up or remember.

### 2026-11-01: Cost guardrail, VPC, instance, and moving real SSH to 22022

#### Pre-launch: billing alert

**~4:37 PM** -- **Goal:** Have a billing alert in place before creating anything.

- **What I did:** Checked the existing AWS Budget, a $20 monthly cost budget.
- **Decision and why:** The budget's scope excludes the charge types **Credit** and **Refund**. The account has about $119 in credits, and if they were counted, the budget would stay near $0 and never alert.

#### Launching the EC2 instance

**4:50 PM** -- **Goal:** Launch an EC2 instance with IMDSv2 required and an Elastic IP, inside an isolated network.

- **What I did:** Created a dedicated VPC (`cowrie-honeypot-vpc`) for the honeypot with a public subnet.
- **Result:**

|Setting|Value|
|---|---|
|VPC CIDR|10.0.0.0/16|
|Public subnet CIDR|10.0.0.0/20|

- **Tags:**

|Key|Value|
|---|---|
|Project|threat-intelligence|
|Environment|isolated|
|Name|cowrie-honeypot-vpc|
|SecurityLevel|untrusted|

- **Decision and why:** A dedicated VPC means the honeypot has no route to anything else in the account (README, design decisions).

**5:09 PM** -- **Goal:** Create a security group for the honeypot.

- **What I did:** Created a dedicated security group in the VPC. Inbound rules: TCP 22 (SSH) and TCP 22022 (custom), both from My IP only. Outbound rules left at the default (all traffic) for now.
- **Decision and why:** Port 22 stays limited to my IP during testing. It is only opened to 0.0.0.0/0 after the CloudWatch pipeline is verified, so the first attacks aren't missed. Outbound gets locked down to 443 at the end of setup.

**5:29 PM** -- **Goal:** Launch the instance in the honeypot VPC.

| Setting       | Value                 |
| ------------- | --------------------- |
| AMI           | Ubuntu Server 26 LTS  |
| Instance type | t3.micro (x86_64)     |

- **Decision and why:** x86_64 means the CloudWatch agent package to use later is **amd64**.
- **IMDSv2:** Set to required at launch. **Verification pending.** From the instance, `curl -s -o /dev/null -w "%{http_code}\n" http://169.254.169.254/latest/meta-data/` should print `401` if IMDSv2 is enforced (`200` means it isn't).

**5:34 PM** -- Allocated an Elastic IP and associated it with the instance, so the address doesn't change on stop/start.

**5:45 PM** -- **Goal:** First login from my own machine.

```bash
ssh -i .\key.pem ubuntu@<elastic-ip>
```

- **Result:** Login succeeded on port 22. SSH saved the host key to `known_hosts` on first connection, which is expected.
- **Problem:** The first attempt failed with `hostname contains invalid characters`. 

#### Moving real SSH off port 22

**6:14 PM** -- **Goal:** Move the real sshd to port 22022, so port 22 can be used by Cowrie later.

- **What I found:** Ubuntu starts SSH through `ssh.socket` (systemd socket activation), so editing `sshd_config` alone does not move the port. systemd owns the listening port.
- **First attempt:** Added a bare `ListenStream=22022` to the socket override (`sudo systemctl edit ssh.socket`).
- **Problem:** From a second terminal, SSH on 22022 returned `connection refused`. `ss -tlnp` showed the port listening on `[::]` (IPv6) only. Cause: the stock unit sets `BindIPv6Only=ipv6-only`, so a bare port number binds to IPv6 only.
- **Fix:** Listed each address explicitly in the override:

```ini
[Socket]
ListenStream=
ListenStream=0.0.0.0:22
ListenStream=[::]:22
ListenStream=0.0.0.0:22022
ListenStream=[::]:22022
```

```bash
sudo systemctl daemon-reload
sudo systemctl restart ssh.socket
sudo ss -tlnp | grep -E ':22\b|:22022'
```

- **Result:** Login from the second terminal on 22022 succeeded. I kept the original session open until it did, as a way back in.
- **Lesson:** "Connection refused" (reached the instance, nothing listening) is different from a timeout (blocked by the security group). That tells you which layer to look at.

**6:25 PM** -- Removed the port 22 lines from the override and restarted `ssh.socket`.

- **Result:** `ss -tlnp` shows sshd listening only on `0.0.0.0:22022` and `[::]:22022`, nothing on port 22. Port 22 is now free for the Cowrie redirect.

**6:31 PM** -- Checked the security group inbound rules before leaving the instance running overnight.

- **Result:** Both rules (22 and 22022) are sourced from a single `/32` (my IP). No `0.0.0.0/0` inbound. Outbound is still the default all-traffic rule, which is expected until the end of setup.

#### End of day status

- **Done:** VPC, security group, instance, Elastic IP, first login, real SSH moved to 22022.
- **Still to do:** IMDSv2 verification, `apt update && apt upgrade`, Cowrie install, Telnet config, iptables redirects + persistence, CloudWatch pipeline, opening 22/23 to 0.0.0.0/0, outbound lockdown to 443.

---

### 2026-11-11: Cowrie install, systemd service, and verification

#### Install and Telnet

**5:20 PM** -- **Goal:** Install Cowrie in a venv and confirm it runs.

- **What I did:** Created `~/honeypot` and a venv (`cowrie-env`, Python 3.14), installed Cowrie with pip, ran `cowrie init`, and enabled Telnet in `etc/cowrie.cfg`.
- **Result:** Cowrie runs and accepts logins on 2222. Telnet listener on 2223 confirmed on 2026-11-22 (see that entry).
- **Deviation from plan:** The install directory is `~/honeypot`, not `~/my-honeypot` as first written. The doc and the CloudWatch config path were updated to match.

#### Making Cowrie a systemd service

**5:35 PM** -- **Goal:** Run Cowrie as a service that starts on boot instead of by hand.

- **What I did:** Wrote `/etc/systemd/system/cowrie.service` pointing `ExecStart` at the venv's `cowrie start`, then ran `daemon-reload`, `restart`, and `enable --now`.
- **Problem 1:** `systemctl` reported `control process exited with error code`. The journal showed `FileNotFoundError` at `os.execvp` inside the `cowrie` launcher script.
- **Cause:** The launcher script builds a `twistd ...` command and runs it by name. When I run it from my shell, the venv's `bin/` is on `PATH`. Systemd starts services with a minimal `PATH`, so `twistd` was not found.
- **Fix:** Added `Environment="PATH=..."` with the venv's `bin/` first, and `WorkingDirectory=/home/ubuntu/honeypot`.
- **Problem 2:** After that, the status looked healthy (`active (running)`), but the screenshot was taken 32 ms after start. The journal later showed `cowrie: error: unrecognized arguments: -n`. I had added `-n` (no daemonize) from memory, and this version of the launcher does not accept it. Systemd retried until it hit `Start request repeated too quickly`.
- **Fix:** Skipped the launcher and called `twistd --nodaemon ...` directly in `ExecStart` (final unit file is in the README).
- **Lesson:** A status check taken right after start proves nothing. Wait a few seconds and look again, and read the journal, not just `status`.

#### The duplicate-process trap

**6:00 PM** -- **Problem:** Cowrie answered on 2222 and logged my test commands, yet `ss` showed the listener as `twistd` PID **61642** while the service's Main PID was **63704**. An older `twistd`, started by hand during earlier testing, was still holding port 2222. My test logins had gone to that process, not the service.

- **Fix:** `sudo kill 61642`, then `sudo systemctl restart cowrie`. Afterwards the `ss` listener PID (63861) matched the service Main PID (63861).
- **Lesson:** "Port answers" and "service is healthy" are different things. After any change, check that the PID on the port matches `systemctl status` Main PID.

#### Verification

- **Local login test:** `ssh -p 2222 root@localhost` returned the fake Debian banner and a `root@svr04:~#` prompt. Cowrie accepted `root` with an arbitrary password, which is its default.
- **Logging test:** Ran `whoami`, `ls`, and `exit`. `var/log/cowrie/cowrie.json` recorded each command (`cowrie.command.input`), the TTY log closing (`cowrie.log.closed`), and the session closing (`cowrie.session.closed`). Repeated against the systemd-managed process after the fix, with fresh timestamps after the restart.
- **Reboot test:** After `sudo reboot`, `twistd` was listening on 2222 and the service was `active (running)` with a low boot-time PID (617) matching the listener, with no manual start. The service survives reboots.
- **Note:** `src_ip` in these events is `127.0.0.1` because the tests came from the instance itself. Real attacker IPs will appear once ports are exposed.

#### iptables redirect

**6:12 PM** -- **Goal:** Redirect ports 22 and 23 to Cowrie (2222 and 2223).

- **What I did:** Added the two PREROUTING REDIRECT rules from the README and tested them. How I tested and the result:
- **Check:** `sudo iptables -t nat -L PREROUTING -n` shows `REDIRECT tcp dpt:22 redir ports 2222` and `REDIRECT tcp dpt:23 redir ports 2223`. The destination column reads `0.0.0.0/0`, which is normal (the rules match on port, not destination address).
- **Persistence:** not yet confirmed. Check `/etc/iptables/rules.v4` for the two REDIRECT lines, and re-run the list command after a reboot.

#### CloudWatch agent

**6:30 PM** -- **Goal:** Ship `cowrie.json` to CloudWatch Logs.

- **IAM role:** Created `EC2-CloudWatchAgent-Role` (trusted entity AWS service, use case EC2) with `CloudWatchAgentServerPolicy`, and attached it to the instance via Actions, Security, Modify IAM role.
- **Problem:** I started in the Create **user** wizard ("Specify user details"), which has no use-case step. Roles are under IAM, Roles, Create role. Users are for people and access keys, not for instance credentials.
- **Install:** SSH'd to the real admin port (`ssh -i key.pem -p 22022 ubuntu@<elastic-ip>`; landing in the fake `svr04` shell means I hit port 22 by mistake), installed the amd64 package, and ran the config wizard. Wizard answers and the saved config are in the README.
- **Lesson:** Most wizard prompts default to "yes", but the answer I wanted was usually "no" (StatsD, CollectD, host metrics, X-Ray, journald). Read each prompt instead of pressing Enter.
- **Started agent** with the step 8 command. Events from the existing log file (including my earlier test sessions) appeared in the log group right away.
- **Filtering:** The log group's search box takes a JSON filter pattern, e.g. `{ $.eventid = "cowrie.command.input" }`.
- **Narrowing the policy:** Added the inline policy `cowrie-log-group-only`, then removed the managed policy. I deleted the managed policy before the new one existed, so the agent briefly had no permissions. No data was lost, since the agent tracks its position in the file. Better order next time: add the new policy first, then remove the old one.
- **Result:** After restarting the agent, a new `whoami` run in Cowrie appeared in CloudWatch. The narrowed policy works.

#### End of day status

- **Done:** Cowrie installed, Telnet enabled in config, systemd service created and enabled, local login and logging verified, reboot-tested, iptables redirects (22 -> 2222, 23 -> 2223) added and tested, CloudWatch agent configured and verified, IAM policy narrowed to the single log group.
- **Still to do:** confirm the iptables rules persist across a reboot (`/etc/iptables/rules.v4`), confirm the CloudWatch agent is enabled on boot (`systemctl is-enabled amazon-cloudwatch-agent`), Telnet listener check (2223), IMDSv2 verification, `apt update && apt upgrade` (before the outbound lockdown, since some mirrors use port 80), then open 22/23 to 0.0.0.0/0 and restrict outbound to 443 (last, in that order). Plus the open placeholders in the 2026-11-01 log (budget thresholds, `hostname contains invalid characters` cause).

---

### 2026-11-22: Going live

#### Opening the ports

**5:30 PM** -- **Goal:** Expose the honeypot to the internet now that the CloudWatch pipeline is verified (steps 6 and 7 of the deployment order).

- **What I did:** Ran `sudo apt update && sudo apt upgrade -y` first, since mirrors on port 80 stop working once outbound is locked down. Then opened inbound 22 and 23 to `0.0.0.0/0` in the security group, and changed the outbound rules from all traffic to HTTPS (443) only. Admin SSH stays on 22022 from my IP only.

#### First traffic

**~10 min after opening** -- No activity visible yet, so I checked each layer instead of just waiting.

- `sudo iptables -t nat -L PREROUTING -n -v` showed packets on both redirect rules: 2 on the port 22 rule (100 bytes) and 4 on the port 23 rule (160 bytes). In the nat table only the first packet of each connection is matched against these rules, so each count is roughly one new connection attempt. The 7 packets on the chain policy line are traffic that matched neither rule, probably my own admin SSH on 22022.
- `grep session.connect .../cowrie.json | tail` showed the first real visitor: `src_ip` `27.102.116.xxx` (last octet masked; not mine, not localhost), `dst_ip` `10.0.8.161`, `dst_port` 2222 (the redirect's translated port, as expected). The session lasted 194 ms, a connect and immediate disconnect with no login attempt, typical of an automated port scan. The two `127.0.0.1` lines were my own tests.
- **Telnet:** the port 23 rule counted 4 hits but no `"protocol":"telnet"` connections appeared in the log yet. `ss` showed `twistd` listening on `0.0.0.0:2223`, so Telnet was on. Likely explanation: half-open scans (a SYN is counted by the redirect, but the scanner drops before the handshake completes, so Cowrie never sees a connection).
- **CloudWatch:** searching the log group for that source IP returned both the `cowrie.session.connect` and `cowrie.session.closed` events. The full pipeline works with real traffic: scanner, security group, iptables redirect, Cowrie, `cowrie.json`, CloudWatch agent, log group.
- **Timestamp lesson, again:** the `session.closed` event has a real time of 23:37:17.903 in the JSON, but CloudWatch stamped it 23:37:22.222 because of the agent's batching. Use the JSON `timestamp` for the data pipeline.
- **Lesson:** the nat table counters are a good first check when nothing shows in the log, since they tell you whether traffic is reaching the redirect at all.

#### End of day status

- **Done:** honeypot live on 22 and 23, real traffic logged end to end, outbound locked to 443, system updated, Telnet listener confirmed.
- **Still to do:** confirm the iptables rules persist across a reboot (`/etc/iptables/rules.v4`), and check `/var/run/reboot-required` since a reboot may be pending after the upgrade (if the rules are not persisted, a reboot drops the redirects and port 22 goes dark), confirm `systemctl is-enabled amazon-cloudwatch-agent`, IMDSv2 verification, the open placeholders in the 2026-11-01 log (budget thresholds, `hostname contains invalid characters` cause), watch CloudWatch ingestion volume against the 5 GB free tier after a day or two of traffic, then build the Lambda and DynamoDB pipeline (keyed on session ID and the JSON timestamp). *Later skipped, see 2026-12-01.*

#### Pre-flight checks before going live *(added from my notes, 2026-11-22)*

- **Done before opening the ports:** PID on 2222/2223 matched the service Main PID (612) and was not running as root; confirmed nothing else was listening on 22/23; enforced and verified **IMDSv2** (`401` without a token, `200` with one); checked the outbound lockdown and CloudWatch connectivity over 443 only.
- **Decision:** I kept outbound on 443 even though the fake shell can fetch HTTPS files. The CloudWatch agent needs it. Accepted risk, documented in the README.
- **Folder mix-up:** I had two `AWS_Honeypot` folders (key in one, repo in the other, no `.gitignore`). Sorted this out before anything goes in a repo. The `.pem` key stays outside the repo.

#### Updated end-of-day status *(added later)*

- **Resolved afterwards:** iptables persistence survived a reboot (rules present, via `iptables-persistent`); IMDSv2 verified; first real traffic observed (see above).
- **Left open:** budget alert thresholds, cause of `hostname contains invalid characters` (both `[fill in]` above).

---

### 2026-11-30: Wrap-up and pulling the data out

**5:00 PM** -- **Goal:** Wrap up the project. I had not built the Lambda pipeline (Thanksgiving break), so I went with what CloudWatch already holds.

- **What I did:** Checked the log group: about 60,330 records (27.9 MB) from Nov 22 to Nov 30.
- **Decision and why:** Query the data directly in CloudWatch Logs Insights rather than backfill DynamoDB. Details in the 2026-12-01 entry.

**5:15 PM** -- **Goal:** See what the attackers actually dropped on the box.

- **What I did:** Looked at Cowrie's `downloads/` directory and ran `sha256sum`, `file`, and `grep` over it, without opening or executing anything.
- **Result:** 19 hash-named files plus several hundred `redir_*` files. The `file` output showed ELF droppers for several architectures (ARM, AArch64, i386, x86-64, MIPS) and a small text file. The most-seen hash is an OpenSSH RSA public key.
- **Lesson:** `downloads/` holds **real malware**. Never run, open, or copy it, and never commit it to the repo. Hashes and `file` output only.
- **Not investigated:** four on-disk hashes (`66e89abd…`, `94f2e4d8…`, `6d1fe6ab…`, `e3b0c442…`) that aren't in the `file_download` events.

**5:30 PM** -- **Goal:** Aggregate the data with Logs Insights.

- **Problems:** The query results only showed the `SOURCE` line at first, because the default time range is the last 1 hour. I also couldn't find the export button: it's under **Actions → Download CSV**, not next to Run.
- **Fix:** Set the range to cover Nov 22-30, then ran filter/stats/sort queries (top credentials, passwords, usernames, file-drop targets, destination files, source networks, hashes).
- **Privacy:** A query result with full source IPs would need blurring in the video. I masked IPs to the /24 in the query itself (`parse` + `stats`), so the published tables don't carry full addresses. The version with full IPs is **not** in the repo.
- **Caveat:** Cowrie lets `root` in with most passwords, so "attempts" include successful logins. I didn't record which eventid filter I used for the credential queries.

**5:42 PM** -- Exported the CSVs, copied them to `Results/`.

---

### 2026-12-01: Decision to skip the pipeline, and teardown

**Goal:** Decide whether to still build Lambda → DynamoDB, and finish the project tonight.

- **Decision:** Skipped. The data I need is already out of CloudWatch as CSV, 30-day retention hasn't run out, and the pipeline would add code, permissions and cost without new answers. Documented as a deviation in the README.
- **What I did:** Restructured the README, moved this log into its own file, and wrote scripts for the repeatable setup steps (`Scripts/`). The scripts were **written from my notes after the fact, not run end-to-end on a fresh instance**.

**Teardown checklist**

- [ ] Set 22 and 23 back to My IP (freeze collection), if not already done
- [ ] Hash lookups on VirusTotal (hash only)
- [ ] Record `playlog` footage for the video
- [ ] Terminate the instance
- [ ] Release the Elastic IP (it bills while unattached)
- [ ] Keep the log group for a few days for writing, then delete it
- [ ] Delete the VPC
- [ ] Delete IAM role `EC2-CloudWatchAgent-Role`
- [ ] Check Billing the next day
- [ ] Add `.gitignore` (key, `downloads/`, anything with full IPs) **before** copying results into the repo
- [ ] Keep the budget and the S3/CloudFront site
