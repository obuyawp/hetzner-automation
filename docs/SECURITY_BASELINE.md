# Server security baseline

Every server provisioned by this pipeline follows the same access model. First applied by hand to `oneacrefind-db-prod` on 2026-12-16, then codified in `scripts/ops/secure_access.sh`.

## The model

| Area | Rule | Enforced by |
|---|---|---|
| SSH | Reachable only from NetBird (`100.115.0.0/16`). Public IP gets `Connection reset by peer`. | TCP wrappers: `sshd: <allowed>` in `/etc/hosts.allow`, `sshd: ALL` in `/etc/hosts.deny` |
| Root | No SSH login as root. Use the admin user (sudo). | `/etc/ssh/sshd_config.d/01-hardening.conf` with `PermitRootLogin no` |

"NetBird only" means any peer the NetBird policy lets reach the server, not specific people. To limit it further, use a NetBird group and policy for the people who need it.

## How it is applied

`run_post_provision.sh` runs these in order, after NetBird is enrolled:

1. `install_netbird.sh`
2. `secure_access.sh` (`RUN_SECURE_ACCESS`, default **true**): disables root SSH login, then restricts SSH to NetBird.

Jenkins parameters: `RUN_SECURE_ACCESS` (default on) and `SSH_EXTRA_ALLOWED` (optional extra IPs/CIDRs allowed to SSH).

`secure_access.sh` refuses to run (exit 1, server stays reachable) when:
- NetBird is not installed or `wt0` has no IPv4 address,
- there is no non-root user in the `sudo` group,
- `sshd` is not built with libwrap (the wrappers would do nothing).

It is idempotent and backs up `hosts.allow` and `hosts.deny` as `.bak-<date>`.

## Not done in cloud-init on purpose

`templates/cloud-init-admin-user.yaml.tftpl` is unchanged. `hcloud_server.nodes` has no `ignore_changes` on `user_data`, so editing the template would make Terraform replace every existing server. The baseline is applied after boot by `secure_access.sh` instead.

## Consequences to know about

- **Jenkins can no longer SSH to a secured server** (the post-provision stage connects to the public IP on port 22). A forced re-run without `POST_PROVISION_TARGETS` will wait about 5 minutes on each secured server and then fail. Always set `POST_PROVISION_TARGETS` to the servers you mean, or give Jenkins NetBird access / add its IP to `SSH_EXTRA_ALLOWED`.
- Order matters on a new server: NetBird must enroll in the same run, or already be enrolled. Do not set `RUN_SECURE_ACCESS` without NetBird.
- If you lock yourself out, use the Hetzner Console. Undo: restore `/etc/hosts.deny.bak-<date>` and delete `/etc/ssh/sshd_config.d/01-hardening.conf`, then reload SSH.
- SSH password login for non-root users is still on (cloud-init default `ssh_pwauth: true`). Reaching SSH already requires NetBird.
- The Hetzner Cloud Firewall is not managed in Terraform. Other open ports (for example Zabbix agent 10050) are not covered by this baseline.
- The CIS hardening script is separate (`RUN_HARDENING`, default off). Run it only from a NetBird session after the agents work.

## Manual procedure (existing server)

Do this from a NetBird-connected machine, with one SSH session kept open:

```bash
ssh obuya@<netbird-ip>
sudo bash secure_access.sh        # or paste the script from scripts/ops/
# from a NEW session: ssh obuya@<netbird-ip> must work; ssh obuya@<public-ip> must be refused
```

## Where this is applied today

| Server | NetBird-only SSH | Root SSH off |
|---|---|---|
| `oneacrefind-db-prod` | yes (manual, 2026-12-16) | yes |
| `Networks-general-prod` | yes (port 2223, manual 2026-11-18) | not checked |
