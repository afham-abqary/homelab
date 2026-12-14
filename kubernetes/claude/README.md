# claude: always-on Claude Code for web research

An isolated pod running Claude Code as a Remote Control server, reachable from the Claude app.

| Control | Setting |
|---|---|
| Kubernetes access | None (`automountServiceAccountToken: false`) |
| Network | Egress to DNS and the internet on 80/443 only; LAN, Tailscale (100.64/10), cluster and link-local ranges blocked; no ingress |
| Pod Security | `restricted`: non-root UID 1000, read-only root filesystem, all capabilities dropped |
| Storage | PVC `claude-home` (5Gi) holds the login, conversations, `~/inbox` and `~/work` |
| Memory | request 256Mi, limit 1Gi |
| Attribution | Off (`settings.json` from the ConfigMap) |

Fetched pages and uploaded files are untrusted. The NetworkPolicy, not the model, is what stops a prompt injection from reaching the home network.

## First start (once)

The pod installs the pinned Claude Code version, then waits until you log in.

```powershell
kubectl -n claude exec -it deploy/claude-code -- claude auth login
kubectl -n claude exec -it deploy/claude-code -- sh -c 'cd ~/work && claude remote-control --name homelab-research --spawn same-dir'
```

In the second command, answer the one-time prompts (enable Remote Control, trust `~/work`), wait for it to connect, then stop it with Ctrl+C. Then:

```powershell
kubectl -n claude exec deploy/claude-code -- touch /home/claude/.remote-control-ready
kubectl -n claude rollout restart deploy/claude-code
```

The session appears in the Claude app as `homelab-research`.

## Daily use

- Upload a file: `kubectl cp .\file.pdf claude/<pod>:/home/claude/inbox/`
- Check the login expiry: `kubectl -n claude exec deploy/claude-code -- claude auth status --text`
- Upgrade: change `CLAUDE_CODE_VERSION` in `05-claude-code.yaml` and open a PR.
