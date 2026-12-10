# Secure homelab: hardened single-node Kubernetes on a laptop

[![validate](https://github.com/afham-abqary/homelab/actions/workflows/validate.yml/badge.svg)](https://github.com/afham-abqary/homelab/actions/workflows/validate.yml)

A security-first homelab built from scratch on an old laptop: full-disk encryption, a hardened Ubuntu host,
k3s with Pod Security "restricted", default-deny networking in every namespace, a PostgreSQL + PostgREST API
published through a Cloudflare Tunnel, encrypted off-site backups with tested restores, and an isolated
OWASP Juice Shop for attack practice. Nothing is exposed through router port forwarding.

Built as a learning project and as practical evidence for my final-year project on
**ISO/IEC 27001:2022 Annex A.8 (technological controls)**.

## Architecture

```mermaid
flowchart LR
    subgraph Internet
        U[Public user]
        CF[Cloudflare edge<br/>TLS + rate limiting]
        R2[(Cloudflare R2<br/>encrypted backups)]
    end
    subgraph Tailnet[Tailscale tailnet, device-level grants]
        W[Admin / attacker laptop]
    end
    subgraph Node[Laptop: Ubuntu 24.04, LUKS2, UFW, fail2ban]
        subgraph k3s[k3s, Pod Security restricted, audit log, secrets encrypted at rest]
            subgraph api[ns: api]
                CFD[cloudflared] --> PGR[PostgREST]
            end
            subgraph database[ns: database]
                PG[(PostgreSQL)]
                BK[pg_dump CronJob] --> PVC[(dump volume)]
                RS[restic CronJob]
            end
            subgraph js[ns: juice-shop]
                JS[OWASP Juice Shop]
            end
        end
    end
    U --> CF
    CFD -- outbound tunnel only --> CF
    PGR -- 5432 --> PG
    BK -- 5432 --> PG
    PVC --> RS
    RS -- HTTPS --> R2
    W -- kubectl 6443 / SSH 22 --> Node
    W -- NodePort --> JS
```

Every arrow is an explicit allow rule. Anything not drawn is denied by a NetworkPolicy, the host firewall,
or the Tailscale policy.

## What runs here

| Namespace | Workload | Exposure |
|---|---|---|
| `database` | PostgreSQL 18 (StatefulSet), nightly `pg_dump`, nightly `restic` to R2 | none, cluster-internal only |
| `api` | PostgREST (REST API over a dedicated `api` schema), `cloudflared` | public through an outbound-only Cloudflare Tunnel |
| `juice-shop` | OWASP Juice Shop (deliberately vulnerable) | one Tailscale device, one port; scaled to 0 when not in use |
| `minecraft` | modded game server, prepared but not deployed | planned: Tailscale-shared users, game port only |

## Security controls by layer

| Layer | Controls |
|---|---|
| **Physical / host** | LUKS2 full-disk encryption; SSH key-only, no root login; UFW default deny with SSH and the Kubernetes API reachable only on the Tailscale interface; fail2ban; unattended security upgrades; auditd; kernel sysctl hardening; unused network protocols blocked; core dumps disabled |
| **Remote access** | Tailscale only, no port forwarding; per-device grants (only specific devices reach specific ports); `kubectl` connects to the API server over its Tailscale name, which is added to the API server certificate |
| **Cluster** | Pod Security Admission `restricted` as the cluster default; API audit logging (metadata only, never Secret contents); Secrets encrypted at rest; `protect-kernel-defaults`; Traefik and ServiceLB disabled; NodePorts bound to the Tailscale address only |
| **Workloads** | non-root users, `allowPrivilegeEscalation: false`, all Linux capabilities dropped, seccomp `RuntimeDefault`, read-only root filesystems (documented exceptions below), no ServiceAccount tokens mounted, pinned image versions, memory limits on every container |
| **Network** | default-deny ingress **and** egress in every namespace; each allowed flow is a pair of policies (sender egress + receiver ingress) selected by namespace **and** pod label; internet egress limited to TCP 443 on public addresses with all private ranges excluded |
| **Data** | least-privilege PostgreSQL roles (NOLOGIN owner, read-only viewer, read-only backup role); PostgREST switches to `anon` / `web_user` per request; Row-Level Security on every exposed table; OpenAPI schema output disabled |
| **Backup** | nightly `pg_dump` with atomic writes (`.partial` then rename) and a readability check; 7-day local retention; `restic` client-side encryption to R2 with 7 daily / 4 weekly / 6 monthly retention and `restic check`; restore tests from both the local copy and R2 |
| **Secrets** | Kubernetes Secrets only, created from the clipboard straight into `kubectl`; never in files or Git; this repo is scanned by gitleaks in CI |

## ISO/IEC 27001:2022 Annex A.8 mapping

| Control | Implementation in this lab |
|---|---|
| A.8.2 Privileged access rights | SSH keys only, no root SSH, cluster-admin kubeconfig mode 0600, no ServiceAccount tokens in pods, NOLOGIN database owner role |
| A.8.3 Information access restriction | NetworkPolicies per flow, Row-Level Security, Tailscale device grants |
| A.8.5 Secure authentication | SSH keys, SCRAM database passwords, JWT-based API roles, fail2ban |
| A.8.6 Capacity management | requests/limits on every container, ResourceQuota/LimitRange templates, scale-to-zero for lab workloads |
| A.8.8 Management of technical vulnerabilities | unattended upgrades, pinned versions, Lynis re-audits (a pending security update was caught and fixed) |
| A.8.9 Configuration management | everything as YAML in this repo, server-side dry-runs before apply, configuration drift found by re-auditing (see lessons) |
| A.8.12 Data leakage prevention | no secrets in Git, secret scanning in CI, OpenAPI disabled, anon role reads only public rows |
| A.8.13 Information backup | 3-2-1 style: live database, local dumps, encrypted off-site copy; restores tested |
| A.8.15 Logging | Kubernetes API audit log, auditd, Postgres and PostgREST logs |
| A.8.16 Monitoring activities | fail2ban, CronJob history; backup-failure alerting is an open item |
| A.8.20 / A.8.22 Network security, segregation | host firewall, Tailscale-only management, one namespace per service, default-deny between namespaces |
| A.8.24 Use of cryptography | LUKS2, Secrets encryption at rest, restic client-side encryption, TLS at the Cloudflare edge |
| A.8.29 / A.8.31 Security testing, separated test environment | isolated Juice Shop target, NetworkPolicy tests, backup restore tests |
| A.8.32 Change management | backups before every config edit, dry-runs, decisions and changes logged |

## Evidence: Lynis hardening index

Same Lynis version (3.0.9) and command for every run, so the scores are comparable.

| Run | Hardening index | Warnings | Suggestions |
|---|---|---|---|
| Fresh install | 62 | 1 | 45 |
| After host hardening | 80 | 0 | 26 |
| After k3s and all services, no changes | 74 | 1 | 27 |
| After fixing the drift | **81** | **0** | **25** |

The drop from 80 to 74 was partly the expected cost of running Kubernetes (IP forwarding, per-pod mounts,
the k3s service itself; documented as accepted risks) and partly drift, explained below.

## Incidents and lessons learned

**1. A tunnel token was exposed.** While setting up the Cloudflare Tunnel, a command containing the tunnel
token was pasted into a terminal and a chat. Response: the tunnel was deleted (revoking the token), the
shell history lines were removed, the clipboard cleared, and a new tunnel was created with the token
loaded straight into a Kubernetes Secret. Lesson: treat any credential that has been displayed as burned;
revoke first, clean up second.

**2. A security change silently broke backups.** Enabling Row-Level Security on the API table made the
nightly `pg_dump` fail: the backup role could no longer see the rows, and `pg_dump` refuses to write a
partial dump. Fix: `BYPASSRLS` for the read-only backup role. The off-site job kept "succeeding" by
uploading the previous dumps, and nothing alerted. Lesson: changes in one layer break other layers, and
"the job ran" is not "the backup is good". Backup-failure alerting is now an open item.

**3. Hardening settings drifted back on their own.** Two kernel settings fixed during hardening were
found reverted at the next audit. Investigation by elimination (re-apply, create a pod, reboot, restart k3s,
reload the firewall) showed two other programs writing the same settings after boot: Ubuntu's crash
reporter and the firewall's own sysctl file. Lesson: "the last config file wins" only holds inside one
mechanism; re-audits exist to catch drift.

**4. NetworkPolicies have a startup race.** A freshly started pod can briefly have its traffic refused
while the policy rules are still being programmed. Seen with the backup job and the API on first start;
handled with retries rather than weaker policies.

## Accepted risks and known gaps

| Item | Decision |
|---|---|
| Juice Shop `readOnlyRootFilesystem: false` | it writes into folders its image ships files in; the writes are discarded with the container, which doubles as a free reset |
| IP forwarding enabled on the host | required by Kubernetes pod networking |
| Secure Boot disabled | firmware NVRAM bug on this laptop model; mitigated by full-disk encryption and physical control |
| Single node | one machine is a single point of failure; acceptable for a lab |
| No alerting on failed backup jobs yet | checked manually until alerting exists |
| No continuous deployment | CI validates and scans; changes are applied manually after a dry-run. Pull-based GitOps (Flux) is a possible next step |

## Repository layout

```
k3s/                       k3s server config, Pod Security admission config, audit policy
kubernetes/<namespace>/    the manifests, numbered in apply order
kubernetes/tests/          NetworkPolicy and backup restore tests
templates/namespace/       hardened starter templates for any new namespace
scripts/                   render-namespace.ps1 / .sh, preflight.ps1
flux/                      Flux sync definitions
.github/workflows/         CI: secret scan, YAML lint, schema validation, security lint, server dry-run
```

Values specific to my environment are placeholders: `<NODE_TAILSCALE_IP>` in the k3s files, and
`${R2_ACCOUNT_ID}`-style variables in the manifests, filled in from a local, git-ignored `preflight.env`
(see `preflight.example.env`).

## How a change is checked before it reaches the cluster

| Gate | Where | What it answers |
|---|---|---|
| gitleaks, yamllint, kubeconform, kube-linter | GitHub Actions, every push | no secrets, valid YAML, valid Kubernetes fields, no unsafe settings |
| server dry-run in a throwaway kind cluster (Kubernetes v1.37, Pod Security restricted) | GitHub Actions, every push | would a real API server accept every object? No access to the homelab is needed |
| `scripts/preflight.ps1` | my laptop, over Tailscale | would **my** cluster accept it, and exactly what would change (`kubectl diff`)? |

The last gate catches mistakes that are valid and safe but wrong: it found a DNS policy selecting a
non-existent label (`postkube-dns`) that every other check passed.

## Using the namespace templates

1. Copy `templates/namespace/values.example.env` and fill in your values.
2. Render the files you need:
   - Windows: `scripts/render-namespace.ps1 -ValuesFile myapp.env -OutDir myapp [-Only 00,01,02,14,16]`
   - Linux: `scripts/render-namespace.sh myapp.env myapp [00 01 02 14 16]`
3. Review the output, then `kubectl apply --dry-run=server -f myapp/` before applying for real.

Rendering fails if any placeholder is left unfilled.

## Stack

Ubuntu Server 24.04 LTS, k3s, PostgreSQL 18, PostgREST, cloudflared, restic, OWASP Juice Shop,
Tailscale, UFW, fail2ban, auditd, Lynis.
