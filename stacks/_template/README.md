# `stacks/_template` — blueprint hardened IPv6-only

Modello obbligatorio per ogni nuovo stack in `stacks/`; non va deployato così
com'è. Riferimenti: `AGENTS.md`, `.ai/NETWORK.md`, `network-policy.yml`,
`.ai/RUNBOOK.md`.

## 1. Proporre un nuovo stack (GitOps Gitea)

L'agente lavora solo su branch `ai/*`, modifica solo `stacks/<servizio>/` e
apre una PR Gitea; nessun deploy diretto. L'operatore approva nella UI; il
merge su `main` attiva `playbooks/deploy.yml` sul runner `organic-deploy`.

```bash
git switch -c "ai/<servizio>" origin/main
cp -r stacks/_template "stacks/<servizio>"
```

## 2. Campi da modificare

| Campo | Cosa fare |
| :--- | :--- |
| `name:` | Nome stack univoco (minuscolo, trattini); aggiungerlo a `organic_stacks` in `inventory/group_vars/all/stacks.yml` (Tier 3, operatore). |
| `services.example-app:` | Rinominare il servizio reale. |
| `image:` | Tag preciso o digest `image@sha256:...`; mai `:latest`/tag mobili. |
| `command:` | Comando reale del servizio. |
| `user:` | UID/GID non-root esplicito. |
| `env_file.path` | `/etc/organic-server/secrets/<stack>.env` (`0600`, dir `0700`), oppure Ansible Vault/CI; fuori repo. |
| `networks` + `ipv6_address` | `internal` da `::10`, `edge` da `::20`; nessun `ipv4_address` salvo eccezione approvata su `main`. |
| `expose:` | Solo porte interne realmente usate. |
| `healthcheck:` | Probe reale su `[::1]`/IPv6; `disable: true` vietato. |
| `logging:`, `mem_limit`, `pids_limit` | Mantenere limiti log/risorse. |
| `stacks/<stack>/backup.yml` + `.stateful` | Solo se stateful: task Ansible di backup pre-deploy, mai script shell. |

### Rete e pubblicazione (IPv6-only, edge routed)

- Backend/database solo su `internal` (`internal: true`), isolata, con `expose:`.
- `edge` è **routed** (`gateway_mode_ipv6: routed`): servizio raggiungibile
  direttamente al proprio IPv6 statico tramite host Docker router e router
  upstream; nessun reverse proxy obbligatorio né `ports:`.
- Se eccezionalmente `ports:` è necessario: solo binding IPv6 esplicito
  `"[::]:porta:porta/tcp"`; `0.0.0.0`/IPv4 impliciti rifiutati dal validatore
  senza eccezione `dual-stack` valida su `main`.
- Non ridefinire `edge`/`internal`: sono esterne e create da
  `stacks/_network/compose.yml` via `roles/docker_stack`.

## 3. Vincoli da non rimuovere

- `user` non-root; `security_opt: [no-new-privileges:true]`; `cap_drop: [ALL]`
  (solo `cap_add` singoli motivati); `read_only: true` + `tmpfs` limitati;
  healthcheck reale; logging/resource limits.
- Nessun mount di `/var/run/docker.sock` o socket runtime; nessun `privileged`,
  `pid: host`, `network_mode: host`, `ipc: host`.
- Solo reti `edge`/`internal` con `ipv6_address` statico; nessuna rete/subnet
  ad-hoc; nessun IPv4 senza eccezione approvata.
- Segreti solo tramite file esterno o meccanismo cifrato approvato.

## 4. Validazione e PR Gitea

```bash
python3 tools/validate_repo.py all --base main --head HEAD --head-branch "$(git branch --show-current)"
yamllint . && ansible-lint
ansible-playbook -i inventory/hosts.yml.example playbooks/validate.yml
```

Tutti devono uscire `0`; poi commit atomico, push del solo branch `ai/*` e PR
Gitea con `PULL_REQUEST_TEMPLATE`. Nessun deploy/restart manuale.
Tutti devono uscire `0`; poi commit atomico, push del solo branch `ai/*` e PR
Gitea con `PULL_REQUEST_TEMPLATE`. Nessun deploy/restart manuale.
