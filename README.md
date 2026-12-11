# SNA Project – Part 1: Multi-Site, Fully Automated, Highly Available Platform

**Course:** System & Network Administration
**Student:** Shaffan Asher

> **Goal:** Create a resilient multi-site network and a Kubernetes-based platform that is deployed and rebuilt entirely from code.

This repository contains everything needed to build the platform: network configuration, Ansible playbooks, Kubernetes manifests and helper scripts. After each VM gets its IP address, **one command builds the entire platform**, and another destroys it so it can be rebuilt from code.

---

## Table of contents

1. [What was built](#1-what-was-built)
2. [Architecture](#2-architecture)
3. [Technologies used](#3-technologies-used)
4. [Repository structure](#4-repository-structure)
5. [Step-by-step setup](#5-step-by-step-setup)
6. [Testing high availability](#6-testing-high-availability)
7. [Destroy and rebuild from code](#7-destroy-and-rebuild-from-code)
8. [Results](#8-results)
9. [Problems faced and solutions](#9-problems-faced-and-solutions)
10. [Limitations and future improvements](#10-limitations-and-future-improvements)

---

## 1. What was built

| Requirement | How it is met |
|---|---|
| **Multi-site network** | Two isolated networks, Site A (`10.10.1.0/24`) and Site B (`10.10.2.0/24`), connected only through an Ubuntu router VM |
| **Kubernetes platform** | A k3s cluster spanning both sites: control plane at Site A, worker at Site B |
| **Highly available** | A web app runs as 4 replicas spread evenly across both sites, behind an HAProxy load balancer with health checks. If a whole site fails, the app keeps working and Kubernetes recreates the lost pods on the surviving site |
| **Fully automated** | Ansible (`ansible/site.yml`) configures the router, installs the cluster and deploys the app |
| **Rebuilt from code** | `ansible/destroy.yml` removes everything, and `site.yml` rebuilds it identically |

---

## 2. Architecture

```
                Internet (VMware NAT)
                        |
                 +-------------+
                 |   router    |  Ansible control node + HAProxy (port 80)
                 | 10.10.1.254 |  IP forwarding + NAT
                 | 10.10.2.254 |
                 +-------------+
                  /           \
   SITE A  (VMnet2 10.10.1.0/24)   SITE B  (VMnet3 10.10.2.0/24)
        +-------------+              +-------------+
        |   node-a1   |              |   node-b1   |
        | 10.10.1.11  |              | 10.10.2.11  |
        | k3s server  |              | k3s agent   |
        | zone=site-a |              | zone=site-b |
        | 2 web pods  |              | 2 web pods  |
        +-------------+              +-------------+
```

| VM | Role | Network cards (VMware) | IP addresses | RAM | CPU | Disk |
|---|---|---|---|---|---|---|
| `router` | Routes between sites, NAT to internet, runs Ansible and HAProxy | ens33 = NAT, ens37 = VMnet2, ens38 = VMnet3 | DHCP, 10.10.1.254, 10.10.2.254 | 1.5 GB | 1 | 20 GB |
| `node-a1` | Site A – Kubernetes control plane + worker | ens33 = VMnet2 | 10.10.1.11 | 2 GB | 2 | 20 GB |
| `node-b1` | Site B – Kubernetes worker | ens33 = VMnet3 | 10.10.2.11 | 2 GB | 2 | 20 GB |

**How traffic flows:** a client opens `http://10.10.1.254`. HAProxy on the router checks both nodes every 2 seconds and forwards the request to a healthy node on NodePort `30080`. Kubernetes then sends it to one of the 4 web pods.

---

## 3. Technologies used

| Technology | Purpose |
|---|---|
| VMware Workstation | Runs the 3 VMs and the two isolated site networks (host-only VMnet2 and VMnet3) |
| Ubuntu Server 26.04 LTS | Operating system for all VMs |
| Netplan | Static IP configuration |
| nftables | NAT so both sites can reach the internet through the router |
| Ansible | Automation: builds and destroys the whole platform from code |
| k3s (Kubernetes v1.37) | Lightweight, certified Kubernetes distribution |
| Flannel (VXLAN) | Pod network across the routed sites (`10.42.0.0/16`) |
| HAProxy | Load balancer with health checks in front of both sites |
| tmux | Keeps long Ansible runs alive if the SSH session drops |

---

## 4. Repository structure

```
SNA-project/
├── README.md                  ← this file
├── ansible/
│   ├── ansible.cfg            ← Ansible settings
│   ├── inventory.ini          ← which VM is which, IPs and site of each node
│   ├── group_vars/all.yml     ← shared settings (server IP, cluster token, port)
│   ├── site.yml               ← BUILD everything (router, cluster, app)
│   └── destroy.yml            ← DESTROY everything
├── k8s/
│   ├── 01-namespace.yaml      ← "demo" namespace
│   ├── 02-deployment.yaml     ← 4 replicas spread over both sites
│   ├── 03-service.yaml        ← NodePort 30080 on every node
│   └── 04-pdb.yaml            ← PodDisruptionBudget (min 3 pods available)
├── netplan/
│   ├── router.yaml            ← static IPs for the router
│   ├── node-a1.yaml           ← static IP for Site A node
│   └── node-b1.yaml           ← static IP for Site B node
└── scripts/
    ├── build.sh               ← one command to build everything
    ├── destroy.sh             ← one command to destroy everything
    ├── rebuild.sh             ← destroy + build
    └── ha-test.sh             ← calls the app every second to show failover
```

### What `ansible/site.yml` does

| Play | Hosts | Tasks |
|---|---|---|
| 1. Router | `router` | Enable IP forwarding, add nftables NAT rule, add node names to `/etc/hosts`, install and configure HAProxy |
| 2. Common | `node-a1`, `node-b1` | Set hostname, `/etc/hosts`, install curl |
| 3. k3s server | `node-a1` | Install k3s control plane with label `topology.kubernetes.io/zone=site-a`, wait until Ready |
| 4. k3s agent | `node-b1` | Join the cluster with label `topology.kubernetes.io/zone=site-b` |
| 5. App | `node-a1` | Wait for all nodes Ready, apply `k8s/` manifests, wait for rollout, print pod placement |

The playbook is **idempotent**: running it again only changes what is missing.

### How the app is made highly available (`k8s/02-deployment.yaml`)

| Mechanism | Setting | Effect |
|---|---|---|
| Replicas | `replicas: 4` | Several copies serve traffic at once |
| Topology spread | `maxSkew: 1` on `topology.kubernetes.io/zone` | Pods are split evenly: 2 at Site A, 2 at Site B |
| Fast failover | tolerations `unreachable` / `not-ready` = 20 s | Pods leave a dead node in about 1 minute instead of the default 5 |
| Readiness probe | HTTP GET `/` every 3 s | Traffic only goes to pods that answer |
| NodePort service | port `30080` on every node | Any node can receive traffic |
| PodDisruptionBudget | `minAvailable: 3` | Maintenance can never take more than 1 pod down |
| HAProxy | health check every 2 s, `fall 2` | A dead node is removed from the load balancer within about 4 s |

---

## 5. Step-by-step setup

### Step 1 – Create the site networks in VMware

1. Open VMware Workstation → **Edit → Virtual Network Editor → Change Settings**.
2. **Add Network → VMnet2** → Host-only → **untick** "Use local DHCP service" → Subnet `10.10.1.0`, mask `255.255.255.0` → **Apply**.
3. **Add Network → VMnet3** → Host-only → **untick** DHCP → Subnet `10.10.2.0`, mask `255.255.255.0` → **Apply → OK**.

VMnet2 is **Site A** and VMnet3 is **Site B**.

### Step 2 – Create one base Ubuntu VM

1. **File → New Virtual Machine → Typical** → choose the Ubuntu Server ISO.
2. Name `ubuntu-base`, disk 20 GB (single file), **Customize Hardware**: 2 GB RAM, 2 CPUs, Network = **NAT**.
3. Install Ubuntu Server with defaults, username `student`, and tick **Install OpenSSH server**.
4. After reboot, log in and run:

```bash
sudo lvextend -r --extents +100%FREE /dev/ubuntu-vg/ubuntu-lv   # use the whole 20 GB disk
sudo apt update && sudo apt -y upgrade
sudo poweroff
```

### Step 3 – Clone it into 3 VMs

Right-click `ubuntu-base` → **Manage → Clone → current state → Create a full clone**. Create `router`, `node-a1` and `node-b1`, then set their hardware:

| VM | Memory | Network adapter 1 | Adapter 2 | Adapter 3 |
|---|---|---|---|---|
| router | 1.5 GB | NAT | VMnet2 (added) | VMnet3 (added) |
| node-a1 | 2 GB | VMnet2 | – | – |
| node-b1 | 2 GB | VMnet3 | – | – |

### Step 4 – Give each VM its name and IP

On **each** VM, run this, using that VM's name in the first line:

```bash
sudo hostnamectl set-hostname router          # or node-a1 / node-b1
sudo rm -f /etc/machine-id && sudo systemd-machine-id-setup
echo 'network: {config: disabled}' | sudo tee /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg
sudo rm -f /etc/netplan/*.yaml
ip -br link                                    # shows the network card names
```

Then apply the IP configuration (the same as the files in `netplan/`):

**router**
```bash
sudo tee /etc/netplan/01-sna.yaml <<< 'network: {version: 2, ethernets: {ens33: {dhcp4: true}, ens37: {addresses: [10.10.1.254/24]}, ens38: {addresses: [10.10.2.254/24]}}}'
sudo chmod 600 /etc/netplan/01-sna.yaml && sudo netplan apply
```

**node-a1**
```bash
sudo tee /etc/netplan/01-sna.yaml <<< 'network: {version: 2, ethernets: {ens33: {addresses: [10.10.1.11/24], routes: [{to: default, via: 10.10.1.254}], nameservers: {addresses: [8.8.8.8, 1.1.1.1]}}}}'
sudo chmod 600 /etc/netplan/01-sna.yaml && sudo netplan apply
ping -c 3 10.10.1.254
```

**node-b1**
```bash
sudo tee /etc/netplan/01-sna.yaml <<< 'network: {version: 2, ethernets: {ens33: {addresses: [10.10.2.11/24], routes: [{to: default, via: 10.10.2.254}], nameservers: {addresses: [8.8.8.8, 1.1.1.1]}}}}'
sudo chmod 600 /etc/netplan/01-sna.yaml && sudo netplan apply
ping -c 3 10.10.2.254
```

Take a VMware snapshot of each VM called `ips-set`. **This IP setup is the only manual configuration.** Everything after this is code.

### Step 5 – Put the code on the router and prepare Ansible

The laptop is also on Site A's network (as `10.10.1.1`), so it can SSH to the router. From **Windows PowerShell**:

```powershell
cd $HOME\Downloads
scp sna-part1.zip student@10.10.1.254:~
ssh student@10.10.1.254
```

On the router:

```bash
sudo apt update && sudo apt install -y ansible unzip
unzip sna-part1.zip && cd sna-part1 && chmod +x scripts/*.sh   # or: git clone this repository

# Passwordless SSH from the router to both nodes
ssh-keygen -t ed25519 -N "" -f ~/.ssh/id_ed25519
ssh-copy-id student@10.10.1.11
ssh-copy-id student@10.10.2.11

# Check Ansible can reach all 3 VMs
cd ansible && ansible all -m ping
```

All three hosts should answer `SUCCESS` with `"ping": "pong"`.

### Step 6 – Build the whole platform with one command

```bash
tmux                          # keeps the build running if SSH disconnects
cd ~/sna-part1 && ./scripts/build.sh
```

Enter the sudo password when asked (`BECOME password`). After 5–10 minutes the run ends with **`failed=0`** on all hosts, and the pod list shows 2 pods on `node-a1` and 2 on `node-b1`.

Verify:

```bash
ssh node-a1 kubectl get nodes -L topology.kubernetes.io/zone
ssh node-a1 kubectl -n demo get pods -o wide
curl http://localhost
```

Expected:

```
NAME      STATUS   ROLES           VERSION        ZONE
node-a1   Ready    control-plane   v1.37.3+k3s1   site-a
node-b1   Ready    <none>          v1.37.3+k3s1   site-b
```

From a browser on the laptop:
- `http://10.10.1.254` – the app. Refreshing shows different pod names answering.
- `http://10.10.1.254:8404` – HAProxy statistics, with both nodes **green (UP)**.

---

## 6. Testing high availability

**Window 1** (router) – call the app every second:
```bash
cd ~/sna-part1 && ./scripts/ha-test.sh
```

**Window 2** (router) – watch the pods live:
```bash
ssh node-a1 kubectl -n demo get pods -o wide -w
```

**Test: Site B fails.** In VMware, power off `node-b1` (**VM → Power → Power Off**).

| Time after failure | What happens |
|---|---|
| ~4 s | HAProxy marks `node-b1` **DOWN** and sends all traffic to `node-a1` |
| ~40 s | Kubernetes marks `node-b1` **NotReady** |
| ~60 s | The 2 pods from `node-b1` are recreated on `node-a1`, so 4 pods run again |
| Throughout | The app keeps answering – the user sees no outage |

**Recovery:** power `node-b1` back on. It returns as `Ready`, HAProxy marks it UP again, and the pods are rebalanced across both sites with:

```bash
ssh node-a1 kubectl -n demo rollout restart deploy/web
```

---

## 7. Destroy and rebuild from code

```bash
cd ~/sna-part1
./scripts/destroy.sh                 # removes k3s, the app and HAProxy
ssh node-a1 kubectl get nodes        # → "kubectl: command not found" (cluster is gone)
./scripts/build.sh                   # rebuilds everything from code
```

Or run both in one go with `./scripts/rebuild.sh`.

---

## 8. Results

| Test | Result |
|---|---|
| Automated build (`build.sh`) | ✅ `failed=0` on router, node-a1 and node-b1; 4 pods running, 2 per site |
| Multi-site cluster | ✅ Both nodes `Ready`, in zones `site-a` and `site-b` |
| Load balancer | ✅ App reachable at `http://10.10.1.254`; HAProxy shows both nodes UP |
| Site B failure | ✅ HAProxy marked node-b1 DOWN within seconds; app kept answering; pods recreated on node-a1 (new pod IP `10.42.0.9`, in node-a1's range) |
| Site B recovery | ✅ node-b1 rejoined and turned green; pods rebalanced across both sites |
| Destroy | ✅ `failed=0`; `kubectl: command not found` proved the cluster was removed |
| Rebuild from code | ✅ `failed=0`; 4 new pods spread 2 + 2 across both sites |

---

## 9. Problems faced and solutions

| Problem | Cause | Solution |
|---|---|---|
| VM had an IP but `ping 8.8.8.8` gave "Destination Host Unreachable" | VMware NAT Service on Windows was not running | Restarted **VMware NAT Service** and used **Virtual Network Editor → Restore Defaults** |
| Network card names differed from what was expected (`ens37`/`ens38`) | VMware PCI slot numbering | Checked with `ip -br link` and used the real names in netplan |
| SSH session dropped in the middle of the build | The router VM was powered off by VMware | Ran the build inside `tmux` so it survives disconnects (`tmux attach` to return) |
| VMware powered off the router, then node-a1, mid-build | The laptop (12 GB RAM) ran low on memory | Raised router RAM to 1.5 GB, set **Edit → Preferences → Memory → Allow most VM memory to be swapped**, closed other apps, and re-ran the idempotent playbook |

The last problem also showed the value of automation: because the playbook is idempotent, re-running it after a crash simply completed the remaining steps.

---

## 10. Limitations and future improvements

**Current limitations**
- **Single control plane:** only `node-a1` runs the k3s server. If it fails, pods on `node-b1` keep running, but the cluster cannot be changed until it returns.
- **Single router:** one VM connects the sites and runs HAProxy.

**Improvements with more resources**
- Run 3 k3s servers with embedded etcd (one per site plus a tie-breaker) for a highly available control plane.
- Add a second router with keepalived sharing a virtual IP, so routing and load balancing have no single point of failure.
- Trigger the playbook from a CI/CD pipeline whenever this repository changes (GitOps).
- Create the VMs themselves from code, for example with Vagrant or Terraform.

---

## Quick reference

| Task | Command (on the router, in `~/sna-part1`) |
|---|---|
| Build everything | `./scripts/build.sh` |
| Destroy everything | `./scripts/destroy.sh` |
| Destroy + rebuild | `./scripts/rebuild.sh` |
| Live availability test | `./scripts/ha-test.sh` |
| Cluster nodes | `ssh node-a1 kubectl get nodes -L topology.kubernetes.io/zone` |
| Pods and placement | `ssh node-a1 kubectl -n demo get pods -o wide` |
| App | `http://10.10.1.254` |
| HAProxy dashboard | `http://10.10.1.254:8404` |
