# DevOps project: build documentation

Dec 29, 2026 · @Eli

## Overview

Acme Corp is a simulated company network on a single Proxmox host, built to practise IT, DevOps and security work. It runs Active Directory, segmented VLANs, infrastructure as code (OpenTofu and Ansible), self-hosted Git and CI (Gitea), and security monitoring (Wazuh).

The on-premises lab is working. The AWS extension is deployed, but backups to it are not yet automated.

Secrets, tokens, passwords, the personal email and the home network address are replaced with `<PLACEHOLDERS>`.

## Architecture and tooling

The lab sits behind an OPNsense firewall on an isolated Proxmox bridge (`vmbr1`, VLAN aware, no physical port). `vmbr0` connects to the home network.

| Host | Address | Type | Role |
| --- | --- | --- | --- |
| fw01 | 10.10.10.1 | VM, OPNsense | Firewall, routing, DHCP |
| dc01 | 10.10.10.10 | VM, Windows Server | AD domain `corp.acme.local`, DNS |
| ops01 | 10.10.10.20 | LXC, Ubuntu 22.04 | OpenTofu 1.13.13, Ansible |
| app01 (ID 201) | 10.10.10.30 | VM, Ubuntu 24.04 | Gitea, Actions runner, Nginx Proxy Manager |
| mon01 | 10.10.10.40 | LXC | Tailscale subnet router, Prometheus, Grafana |
| siem01 (ID 202) | 10.10.10.50 | VM, Ubuntu, 4 GB RAM | Wazuh 5.0 |
| ws01 | 10.10.20.x (VLAN 20) | VM, Linux Mint | Employee workstation |

![Diagram: One firewall separates the lab from the home network (lab network layout)](images/chart-4dfdfecd9497223e.png)

+ Home network (vmbr0) · Main PC, Pi-hole
+ AWS (deployed) (dashed) · VPC, S3 backups, budget alert
+ fw01: OPNsense (highlighted) · routing, DHCP, isolation rules
+ Servers, 10.10.10.0/24
  + dc01 (.10) · Active Directory, DNS
  + ops01 (.20) · OpenTofu, Ansible
  + app01 (.30) · Gitea, CI runner, proxy
  + mon01 (.40) · Tailscale, Grafana
  + siem01 (.50) · Wazuh SIEM
+ VLAN 20 endpoints · 10.10.20.0/24 · ws01 · Linux Mint
+ Home network (vmbr0) → fw01: OPNsense
+ fw01: OPNsense → Servers, 10.10.10.0/24
+ fw01: OPNsense → VLAN 20 endpoints

**Access from the main PC:** Tailscale on mon01 advertises `10.10.0.0/16`. The home Pi-hole resolves the internal names.

## Build steps

### 1. Network and firewall

1. Create `vmbr1` in Proxmox with no IP, gateway or bridge ports, and tick VLAN aware.
2. Create fw01 with VirtIO NICs: `net0` on `vmbr0` (WAN, `vtnet0`) and `net1` on `vmbr1` (LAN, `vtnet1`). Leave VLAN tags blank.
3. Install OPNsense to disk, then eject the ISO. Set LAN to `10.10.10.1/24` with DHCP.
4. Untick **Block private networks** on WAN.
5. Add VLAN 20 (Endpoints, `10.10.20.1/24`) and give it a DHCP range with Dnsmasq or Kea.
6. Create alias `RFC1918_Private` (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`).
7. Add inbound rules in this order:

| Interface | Order of rules |
| --- | --- |
| LAN | Allow DNS to firewall; allow to Endpoints; allow ops01 to `<PROXMOX_IP>:8006`; block RFC1918; allow any |
| Endpoints | Allow DNS to firewall; allow to LAN; block RFC1918; allow any |

8. On mon01, install Tailscale, enable IP forwarding, run `tailscale up --advertise-routes=10.10.0.0/16`, and approve the route in the admin console.

### 2. Identity and workstation

1. Install Windows Server Standard (Desktop Experience). Load the `vioscsi` driver from the VirtIO ISO during setup, then run `virtio-win-guest-tools.exe`.
2. Set `10.10.10.10`, rename to `dc01`, add AD DS and DNS, and create the forest `corp.acme.local`.
3. Forward DNS to `10.10.10.1`, and set DHCP option 6 to `10.10.10.10`.
4. Create OUs (Servers, Workstations, Employees, IT\_Admins) and a test user.
5. Join ws01 (Linux Mint) with `realmd` and `sssd`, after applying the `.local` DNS fix below.

```bash
sudo apt install -y realmd sssd sssd-tools libnss-sss libpam-sss adcli samba-common-bin oddjob oddjob-mkhomedir packagekit
sudo realm join -U Administrator corp.acme.local
sudo pam-auth-update --enable mkhomedir
```

### 3. Infrastructure as code

1. In Proxmox, create user `terraform@pve` (role PVEAdmin) and API token `iac`.
2. Build the Ubuntu 24.04 cloud-init template on the Proxmox host:

```bash
wget https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img
qm create 9000 --name ubuntu-2404-template --memory 1024 --cores 1 --net0 virtio,bridge=vmbr1
qm importdisk 9000 noble-server-cloudimg-amd64.img local-lvm
qm set 9000 --scsihw virtio-scsi-single --scsi0 local-lvm:vm-9000-disk-0
qm set 9000 --ide2 local-lvm:cloudinit --boot order=scsi0
qm set 9000 --serial0 socket --vga serial0 --agent enabled=1
qm set 9000 --ciuser opsadmin --ipconfig0 ip=dhcp
qm template 9000
```

3. On ops01, install OpenTofu and Ansible, and create an SSH key.

```bash
curl -fsSL https://get.opentofu.org/install-opentofu.sh -o install-opentofu.sh
chmod +x install-opentofu.sh && ./install-opentofu.sh --install-method deb
ssh-keygen -t ed25519
```

4. Keep the provider requirement (`bpg/proxmox ~> 0.70`) in `versions.tf`, committed to Git. Keep credentials in `providers.tf`, ignored by Git:

```hcl
provider "proxmox" {
  endpoint  = "https://<PROXMOX_IP>:8006/"
  api_token = "terraform@pve!iac=<PROXMOX_API_TOKEN>"
  insecure  = true
}
```

5. Define app01 and siem01 in `main.tf` as clones of 9000, with static IPs, the SSH public key and `agent { enabled = false }`. Run `tofu apply`.
6. Run Ansible `baseline.yml` to update app01 and install Docker and the guest agent.

### 4. Git, CI and internal names

1. On app01, run Gitea and Nginx Proxy Manager with Docker Compose. Publish Gitea port 3000 and set `ROOT_URL=http://git.corp.acme.local`.
2. Add the `git` DNS record on dc01 and in Pi-hole, then a proxy host to `gitea:3000`.
3. Push the `acme-iac` repo. `.gitignore` excludes `.terraform/`, `*.tfstate*` and `providers.tf`.
4. Add `gitea/act_runner` with a `<RUNNER_REGISTRATION_TOKEN>`.
5. The workflow `.gitea/workflows/validate.yml` has two jobs:
   - `validate-terraform`: install OpenTofu, then `fmt -check`, `init -backend=false` and `validate`.
   - `validate-ansible`: syntax-check `baseline.yml`.

Each job clones with the automatic token, so no secret is stored in the file:

```bash
git clone "http://oauth2:${{ secrets.GITHUB_TOKEN }}@10.10.10.30:3000/$GITHUB_REPOSITORY.git" .
```

### 5. Monitoring and SIEM

1. Install Prometheus and Grafana natively on mon01. Run `monitoring.yml` to install `prometheus-node-exporter` on ops01, app01 and mon01 (port 9100).
2. In Grafana, add Prometheus (`http://localhost:9090`) and import dashboard 1860. Change the default password at first login.
3. Install the Wazuh all-in-one on siem01 (see the official quickstart).
4. Enrol dc01 with the MSI and Linux hosts with `wazuh-agent.yml`, adding `10.10.10.50 siem01` to `/etc/hosts`. Pass the token at run time:

```bash
ansible-playbook -i inventory.ini wazuh-agent.yml -e "wazuh_enrollment_token=<WAZUH_ENROLLMENT_TOKEN>"
```

### 6. AWS extension (deployed)

The stack in `~/acme-iac/aws` targets `ap-southeast-2`. It defines a VPC (`172.16.0.0/16`), a private subnet, an encrypted S3 bucket with 14-day expiry, a backup-only IAM user and a US$1 budget alert. It has no NAT gateway, VPN or EC2, so expected cost is near zero.

## Problems and fixes

| Problem | Cause | Fix |
| --- | --- | --- |
| Container got a 192.168.x.x address, then 10.10.x.x | `vmbr1` or OPNsense LAN setup | Check bridge ports are blank and LAN DHCP is on |
| No ISC DHCPv4 menu | Newer OPNsense release | Use Dnsmasq or Kea |
| `curl` and DNS failed in container | Resolver pointed at home router, which is blocked | Set nameserver to `10.10.10.1` |
| Windows installer showed no disk | No VirtIO storage driver | Load `vioscsi` |
| `realm discover` failed on Mint | `.local` treated as multicast DNS | `systemd-resolved` drop-in (below) |
| Proxmox `apt update` errors | Enterprise repos without subscription, DNS failure | Enable the no-subscription repo and set host DNS |
| OpenTofu install ran HTML | Shortened download URL | Use the full `get.opentofu.org` script URL |
| `tofu apply` timed out | Firewall blocked ops01 to Proxmox | Add the port 8006 pass rule above the block |
| Apply hung on “Still creating” | No guest agent in template | `agent { enabled = false }`, then import VM 201 |
| Ansible `six.moves` error | Old Ansible against Python 3.12 | Upgrade from `ppa:ansible/ansible` |
| Internal site unreachable | Short name used, and Pi-hole lacked the record | Use the full name and add it to Pi-hole |
| CI checkout failed | Job network could not resolve `gitea` | Clone from `10.10.10.30:3000` |
| CI looked for `hashicorp/proxmox` | `versions.tf` not committed | Commit `versions.tf` |
| Duplicate resource or provider errors | Blocks defined twice | Keep one of each |
| SSH to mon01 kept asking for password | Key or `sshd` settings | Recheck the key and `sshd_config.d` (resolved by adding the key) |
| dc01 and ops01 missing from Wazuh | `siem01` did not resolve | DNS A record, and `/etc/hosts` on Linux |
| `lab-up` syntax error | `<ID>` placeholders left in script | Substitute IDs from `qm list` and `pct list` |
| AWS CLI zip corrupt | Shortened download URL | Used the apt package (v1) |

The Mint DNS fix goes in `/etc/systemd/resolved.conf.d/ad.conf`, followed by `sudo systemctl restart systemd-resolved`:

```ini
[Resolve]
DNS=10.10.10.10
Domains=~corp.acme.local
MulticastDNS=no
```

## Build log from my notes

1. **Network:** created `vmbr1`, deployed OPNsense, added LAN DHCP, VLAN 20 (`10.10.20.100-200`) and the firewall rules.
2. **Remote access:** set up mon01 with Tailscale. It was using the home router for DNS instead of OPNsense. Then reached OPNsense from the home PC.
3. **Domain:** installed Windows Server 2022 Evaluation, loaded the storage driver, set the static IP and name, promoted dc01 and pointed DHCP DNS at it.
4. **Workstation:** joined Linux Mint on VLAN 20. The test user logged in, and pings to dc01 and Google succeeded.
5. **IaC:** created the Terraform user and API token, built the cloud-init template, scripted VM creation and ran the Ansible baseline.
6. **Git and CI:** deployed Gitea and Nginx Proxy Manager, created `acme-iac` and the runner. The first commit needed the full `git.corp.acme.local` address. Both validation jobs passed.
7. **Monitoring:** added Prometheus and Grafana to mon01, after giving ops01 SSH key access.
8. **SIEM:** built siem01, enrolled dc01 and the Linux agents, and added the `siem01` DNS record and hosts entry.
9. **Operations:** added `lab-up` and `lab-down`.
10. **AWS:** created a free tier account, an IAM user for Terraform and a CLI key, then applied the stack, which created the S3 bucket and backup user.

## Current state and next steps

**Confirmed working:** network and VLANs, AD domain, OpenTofu and Ansible, Gitea with both CI jobs passing, and Wazuh agents on dc01, app01 and ops01.

**Also confirmed in my notes:** AD user login on ws01, Grafana reading from Prometheus, and the AWS deployment.

### Next steps

- [ ] Check the billing alert address is real: `grep subscriber_email_addresses ~/acme-iac/aws/main.tf`

* [ ] Move the billing email into an ignored `.tfvars` file before committing `aws/`
* [ ] Automate Gitea backups to S3 (draft playbook in the code tab)
* [ ] Optional: Uptime Kuma, Gitea LDAP login, AWS Systems Manager hybrid activation

### Security follow-ups

- [ ] **Urgent:** delete and replace both AWS access keys that were written into the notes, then check IAM users and billing for anything unexpected
- [ ] If the repo was pushed to GitHub, check `wazuh-agent.yml` for a committed token

* [ ] Revoke the Wazuh enrollment tokens that were pasted into the chat, and remove any copy from `wazuh-agent.yml` and Git history
* [ ] Change the Grafana password if the sample one from the chat was used
* [ ] Narrow the `terraform-iac` IAM user from AdministratorAccess, and the Proxmox token from PVEAdmin
* [ ] Remember that Terraform state holds the backup user’s secret key, so keep it out of Git
* [ ] Replace `git config credential.helper store`, if used, as it saves the password in plain text

### Shutdown and startup

Use **Shutdown**, not Stop. Shut down workstations and servers first, then dc01, then fw01. Start in reverse: fw01, dc01, then the rest.
