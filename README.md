# OrganicServer

**OrganicServer** è un template/harness IaC riutilizzabile per gestire un
server in modo dichiarativo con **NixOS flake** e **GitOps Gitea**: l'agente
(es. OpenClaw, consultato su richiesta) propone modifiche in `stacks/` su
branch `ai/*`, apre una PR; l'umano approva nella UI Gitea e il merge su `main`
attiva il deploy (Modalità A: runner `organic-deploy`; Modalità B opt-in:
`system.autoUpgrade` pull diretto). Gli stack restano Docker Compose in
`stacks/` orchestrati da unit systemd NixOS. La configurazione Ansible/Debian
precedente resta solo come riferimento legacy fino al commit di rimozione a
parità raggiunta.

> [!WARNING]
> **Rete dual-stack IPv6-first, edge routed, firewall host gated.**
> `network-policy.yml` impone `default_stack: dual-stack-ipv6-first`,
> `edge.gateway_mode_ipv6: routed`, `nat: none`, `host_firewalling: none`,
> IPv4 attivo come fallback di base senza NAT IPv4/port-forwarding manuali.
> `networking.firewall.enable = false` (nessun filtro host; filtraggio sul
> router upstream) e Docker `ip6tables = true` gestisce le proprie regole
> interne. Dettagli e interazione: `docs/nixos.md` e
> `docs/network-ipv6-only.md`.

> **Target NixOS** (`x86_64-linux`, flake `nixosConfigurations.target`):
> `nix flake check` / `nixos-rebuild build --flake .#target`; Docker Engine
> dual-stack (`ipv6`, `ip6tables`, `gateway_mode_ipv6=routed`), NixOS 26.11
> pins in `flake.nix`, `sops-nix`, `python3` + PyYAML per
> `tools/validate_repo.py`. Disco target ~20 GB con generazioni limitate, GC
> Nix, journald 200M e prune Docker sicuro senza volumi.

## Quick start (operatore)

1. **Clona/crea il repo privato** su Gitea (mai il template pubblico) e
   configura `main` protetto: PR obbligatoria, approvazione umana, no push
   diretti, no auto-merge bot.
2. **Inventory e segreti fuori Git:**
   ```bash
   cp inventory/hosts.yml.example inventory/hosts.yml
   cp inventory/group_vars/all/vault.yml.example inventory/group_vars/all/vault.yml
   # popolare segreti reali, poi:
   ansible-vault encrypt inventory/group_vars/all/vault.yml
   chmod 600 ~/.config/organic/vault-pass   # mai in Git
   ansible-galaxy collection install -r requirements.yml
   ```
3. **Validazione locale read-only:**
   ```bash
   python3 tools/validate_repo.py all --base main --head HEAD \
     --head-branch "$(git branch --show-current)"
   ansible-playbook -i inventory/hosts.yml.example playbooks/validate.yml
   yamllint . && ansible-lint
   ```
4. **Bootstrap host (con `--check --diff` prima):**
   ```bash
   ansible-playbook -i inventory/hosts.yml playbooks/bootstrap.yml --check --diff
   ansible-playbook -i inventory/hosts.yml playbooks/bootstrap.yml
   ```
5. **Runner Gitea esistente (opzionale):** impostare in
   `inventory/host_vars/<host>.yml` `gitops_runner_enabled: true`,
   `gitea_url` e token in Vault; registrare `act_runner` con label
   `organic-deploy`. Gitea sullo stesso host è opt-in Tier 3
   (`gitea_enabled: false` di default) con rischio dipendenza circolare.
6. **Deploy stack:** push/merge su `main` esegue
   `.gitea/workflows/deploy.yml` → `playbooks/deploy.yml`; in locale:
   ```bash
   ansible-playbook -i inventory/hosts.yml playbooks/deploy.yml \
     -e before_sha=<sha> -e after_sha=HEAD --check --diff
   ```

## Ciclo GitOps

1. Agente (timer 06:00, utente `organic-agent` senza Docker/sudo) esegue
   `playbooks/agent_run.yml`: pre-check, snapshot read-only, proposte solo in
   `stacks/` su branch `ai/*`, PR Gitea.
2. CI Gitea `.gitea/workflows/validate.yml`: `yamllint`, `ansible-lint`,
   `--syntax-check`, `playbooks/validate.yml`, check OPSEC/path protetti.
3. Revisione e approvazione umana nella UI Gitea; merge su `main`.
4. `.gitea/workflows/deploy.yml` sul runner `organic-deploy` esegue
   `playbooks/deploy.yml` (stack modificati, backup stateful, healthcheck,
   rollback configurazione su errore, mai volumi).
5. `.gitea/workflows/maintenance.yml` schedulato: scadenze policy, drift
   read-only, retention/report disco.

## Principi e guardrail

- **Ansible-only:** nessuno script Bash mutante; ruoli `base_host`, `nftables`
  (gated), `docker_engine`, `docker_stack` (`community.docker.docker_compose_v2`,
  `state: present/absent`), `maintenance`, `gitops_runner`, `agent_runtime`.
- **Docker-first + hardening:** stack da `stacks/_template`; immagini pinnate,
  `user` non-root, `no-new-privileges`, `cap_drop: ALL`, `read_only`, `tmpfs`,
  healthcheck reale (mai `disable: true`), log/resource limits, nessun
  `docker.sock`/`privileged`/namespace host.
- **IPv6-first:** reti `edge`/`internal` IPv6-only (`enable_ipv4: false`),
  subnet/gateway parametrizzati in inventory, RFC 7217 dove Ansible gestisce
  interfacce host, nessun binding IPv4 implicito senza eccezione approvata.
- **Least privilege:** `organic-agent` (runtime/worktree, no Docker/sudo)
  separato da `organic-deploy` (runner, unico con Docker/sudo).
- **Segreti:** solo Ansible Vault o secret CI Gitea; `.env`, inventory reale,
  vault password, runtime e backup ignorati da Git. Solo segnaposto RFC.
- **Anti prompt-injection / no self-grading:** output runtime delimitato
  `UNTRUSTED RUNTIME DATA`, troncato, mai istruzioni; esito solo da exit code,
  CI, healthcheck e validatori deterministici.

## Struttura repository

```text
OrganicServer/
├── AGENTS.md                 # Governance agenti: Ansible-only, Gitea, Tier, path protetti
├── ansible.cfg               # Default Ansible sicuri, roles_path, niente .retry
├── requirements.yml          # Collection pinnate (community.docker, ansible.posix)
├── inventory/
│   ├── hosts.yml.example     # Inventario esempio (reale ignorato)
│   ├── group_vars/all/*.yml  # Rete, Docker, stack, Gitea, agente, Vault example
│   └── host_vars/*.example
├── roles/
│   ├── base_host/            # OS minimo, utenti separati, SSH, sudoers, IPv6 forwarding/RFC7217
│   ├── nftables/             # Gated da network-policy.yml (host_firewalling: none)
│   ├── docker_engine/        # daemon.json IPv6/log/hardening + validate dockerd
│   ├── docker_stack/         # Reti e stack Compose v2 present/absent + healthcheck
│   ├── maintenance/          # Retention runtime 14g/max30 + report disco
│   ├── gitops_runner/        # act_runner opt-in + Gitea opt-in Tier 3
│   └── agent_runtime/        # Unit systemd 06:00 hardened e runtime agente
├── playbooks/                # bootstrap, deploy, drift, maintenance, audit_snapshot, validate, agent_run
├── tools/validate_repo.py    # CLI standalone: policy rete, path protetti, statiche/OPSEC
├── .gitea/workflows/         # validate.yml (PR), deploy.yml (main), maintenance.yml (schedule)
├── stacks/                   # Compose IPv6-only: _network, _template, whoami
├── network-policy.yml        # Policy normativa IPv6-only/eccezioni (Tier 3)
├── .ai/                      # Governance, contesto, runbook, playbook agente
├── docs/                     # Checklist operativa, rete IPv6, audit/restore
├── runtime/                  # Solo README; dati runtime ignorati
└── logs/, manifests/         # Note e README legacy
```

## Verifiche e limiti

I check locali non distruttivi sono `python3 tools/validate_repo.py`,
`yamllint`, `ansible-lint`, `ansible-playbook --syntax-check` e
`playbooks/validate.yml` su localhost. `--check --diff` contro la VM reale,
`nft -c -f`, `sshd -t -f`, `dockerd --validate` e `docker_compose_v2` vanno
eseguiti dall'operatore/runner sull'host Debian di test prima del cutover.
Dettagli in `docs/manual-setup-checklist.md`.
