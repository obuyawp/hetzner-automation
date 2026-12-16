# Hetzner Provisioning and Operations

## 1. One-file inventory updates

Update servers in `terraform.tfvars`:

```hcl
servers = {
  dataiku_primary = {
    name       = "prod-dataiku-server"
    profile    = "ccx23"
    location   = "hel1"
    volume_gb  = 100
    labels = {
      app = "dataiku"
    }
  }
}
```

- `profile` must exist in `server_profiles.auto.tfvars.json`.
- `name` supports custom names.
- `servers` map key (`dataiku_primary`) is the stable Terraform identity.

### Quick profile table (admin view)

Instead of opening the long JSON directly, render a table:

```bash
./scripts/list_server_profiles.sh
```

Optional Markdown output (for tickets/docs):

```bash
./scripts/list_server_profiles.sh --markdown
```

## 2. Provisioning outputs for inventory

After `terraform apply`, run:

```bash
terraform output -json inventory_servers
```

Jenkins no longer publishes this anywhere; run the command by hand when you need the inventory.

## 3. Operations scripts

Scripts are in `scripts/ops/`:

- `create_admin_user.sh`
- `configure_zabbix.sh`
- `install_netbird.sh`
- `install_wazuh.sh`
- `install_tenable.sh`
- `secure_access.sh`
- `run_hardening.sh`
- `run_post_provision.sh`
- `CIS_Ubuntu_Hardening_Benchmarks.sh` (paste your full hardening script here)

You can run all enabled operations:

```bash
sudo RUN_WAZUH=true RUN_TENABLE=true ./scripts/ops/run_post_provision.sh
```

Run only hardening:

```bash
sudo ./scripts/ops/run_hardening.sh
```

## 4. Required secrets

Set secrets in Jenkins credentials or secure env injection:

- `TF_VAR_hcloud_token`
- `NETBIRD_SETUP_KEY`
- `TENABLE_KEY`
- `server_admin_login` (type: Username with password)

## 5. Jenkins credential IDs for post-provision stage

The pipeline stage `Post-Provision Configure Servers` expects:

- `server_admin_login` (type: Username with password)
- `NETBIRD_SETUP_KEY` (type: Secret text)
- `TENABLE_KEY` (type: Secret text)

The Terraform plan/apply stages also use `server_admin_login` to generate a hashed password and bootstrap the admin user via cloud-init.

## 6. Pipeline flow

1. Terraform plan
2. Terraform apply
3. Post-provision over SSH (optional via Jenkins boolean parameters)

## 6a. Re-running post-provision on an existing server

The Post-Provision stage is skipped when Terraform reports "No changes detected", so a plain re-run does nothing for a server that already exists. To re-run them (for example after fixing an expired token):

- Start the job with **`FORCE_POST_PROVISION = true`** and the `RUN_*` flags you want.
- It runs on **all** servers in Terraform state by default. Set `POST_PROVISION_TARGETS` (comma-separated public IPs, e.g. `5.222.123.77`) to limit it. Always set it when older servers are NetBird-only (SSH on 2223), because the stage connects on port 22 and fails after 30 retries.
- Steps run in this order and the script stops at the first failure (`set -e`): Zabbix, NetBird, Wazuh, Tenable, hardening.
- `RUN_HARDENING` defaults to false. Turn it on only after the other agents are confirmed working.

## 6b. Access baseline (NetBird-only SSH, no root login)

`RUN_SECURE_ACCESS` (default true) runs `secure_access.sh` after NetBird: it disables root SSH login and restricts SSH to NetBird. Jenkins can no longer SSH to the server afterwards, so set `POST_PROVISION_TARGETS` on later runs. Full details, consequences and undo steps: [SECURITY_BASELINE.md](SECURITY_BASELINE.md).

## 7. Hetzner project and shared state

- The Hetzner **project is chosen only by the API token** in the Jenkins credential `hcloud_token`. Nothing in the repo selects a project.
- `hcloud_token` belongs to the **ITO-TRAINING** project. Every server this pipeline creates lands there.
- State lives in HCP Terraform: org `obuya-infra`, workspace `hetzner-automation`.
- The shared private network `dev-automation-network` (id `12013423`, `10.0.1.0/24`) is in ITO-TRAINING and is reused by every server. It survives removing all servers.
- The `environment` variable (`dev`) labels every resource and names that network. It does not control the project.
- Branch `dev` is the working branch. `main` is an old layout (`server_list`, no ops scripts or profile catalog); do not use it as a reference.
- To deploy into a different Hetzner project you need its own API token, its own Jenkins credential and its own HCP workspace. Swapping the token inside the existing workspace would make Terraform look for network `12013423` in the new project and lose track of the ITO-TRAINING one.

## 7a. Pinned tooling (HashiCorp incident HCSEC-2026-64)

- Jenkins runs on Kubernetes (agent pods have no Docker). Terraform runs as a container in the pod spec at the top of the `Jenkinsfile`, pinned by tag and digest (`hashicorp/terraform:1.16.0@sha256:...`). Never use `:latest`.
- Required Jenkins plugins: Kubernetes, Git, Credentials Binding. Slack is currently disabled (the `slackSend` calls are commented out in the `Jenkinsfile`); approvals happen in Jenkins at `<build url>/input` and the plan is printed in the console. To re-enable: install the Slack Notification plugin, configure the token, and uncomment the `slackSend` blocks and `SLACK_CHANNEL`. `cleanWs` is not used, so Workspace Cleanup is not needed.
- `.terraform.lock.hcl` pins the `hetznercloud/hcloud` provider to 1.66.0 with checksums for linux amd64/arm64 and macOS arm64. Commit it; do not delete it.
- Upgrading Terraform or the provider is a deliberate change: pick the new version, update the digest or run `terraform providers lock`, and test with a plan that you reject.
- HCP Terraform was suspended 2026-12-09 and restored 2026-12-15 after unauthorized access. HashiCorp reports that published releases and container images were verified as authentic, and that auto-apply was switched off on all workspaces. After the incident: rotate the `hcp-terraform-token` credential, check the HCP audit trail (extended retention ends 2026-12-28), and check for a direct notice from HashiCorp.

## 8. Profile catalog notes

- `server_profiles.auto.tfvars.json` drives both validation and the Slack cost estimate, so keep prices current.
- The `cpx` entries were refreshed from the Hetzner Console (`cpx02`, `cpx12`, `cpx22`, `cpx32`, `cpx42`, `cpx52`, `cpx62`). The `cx`, `cax` and `ccx` entries have not been refreshed and may be out of date.
- Availability varies by location. In `hel1` the Intel `cx` types (`cx23`, `cx33`, ...) were not offered; only `cpx` types were. Check the Console create-server screen before choosing a profile.

## 9. Worked example: Networks-general-prod

```hcl
servers = {
  networks_general_prod = {
    name      = "Networks-general-prod"
    profile   = "cpx12"      # 1 vCPU, 2 GB, 40 GB, EUR 9.49/mo
    location  = "hel1"
    volume_gb = 0
    labels = {
      team         = "networks"
      requested_by = "zach"
    }
  }
}
```

- `networks_general_prod` is the stable Terraform key. `name` is what Hetzner shows. Do not rename the key after creation or the server is destroyed and recreated.
- It is created in ITO-TRAINING and carries the label `environment = dev`, even though the name says prod.

## 10. Troubleshooting

- `Error: error during placement (resource_unavailable)`: Hetzner has no capacity for that server type in that location. Nothing is created. Choose a different profile or location (any of `hel1`, `fsn1`, `nbg1` works with the existing `eu-central` network).
- Jenkins is run manually with "Build with Parameters". Pushing to `dev` does not start a build, even though the Jenkinsfile declares `githubPush()`. Nothing is planned or applied until someone starts the job.
- Jenkins prints the admin password hash and username in the console log (shell trace). The plain password is masked, the hash is not. Treat the build log as sensitive.

## 11. Known issues and planned follow-ups

### Decision: drop private networking (not done yet)
Nothing in this repo uses the private network (post-provision connects over the public IP, NetBird handles access). Decision: remove private networking in a later change. Current behaviour until then:

- Every plan shows `~ update in-place` on each server: Terraform detaches and re-attaches the private network because the IP is not pinned (`private_ip` unset). It takes about 15-30 seconds, changes the MAC, and has so far kept the same IP (`10.0.1.1` for Networks-general-prod). It is safe to approve. Reject only if a server shows destroy or replace.
- The `private_ip` field in the inventory output is always `null` (`network[0]` indexes a set in `main.tf`). Do not rely on it.
- To stop the churn without removing networking, set `private_ip = "<current ip>"` on the server entry.

### When dropping private networking
1. Remove the `dynamic "network"` block from `hcloud_server.nodes` and the `depends_on` on the subnet, and remove `private_ip` from the `servers` variable. This detaches existing servers (one in-place change each).
2. Only after no server is attached, remove `hcloud_network.automation` and `hcloud_network_subnet.automation_subnet` plus the `network_cidr`, `subnet_cidr` and `network_zone` variables. This destroys network `12013423` in ITO-TRAINING. Confirm nothing else in that project uses it first.
3. Remove `private_ip` from the inventory output.

### Other open items
- The Zabbix script falls back to `zabbix-agent` 5.0.17 because `zabbix-agent2` is not in the Ubuntu repo. Confirm this version is acceptable.
- Done: `POST_PROVISION_TARGETS` limits post-provision to specific IPs.
