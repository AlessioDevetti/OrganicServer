# Playbook — Deploy di un nuovo stack (proposta GitOps Gitea)

> **Trigger:** richiesta di installazione/creazione nuovo servizio o stack.
> **Tier:** Tier 2 = proposta dichiarativa su branch `ai/*` + PR Gitea; nessun
> deploy diretto, nessun accesso a `docker.sock`, nessuna esecuzione host.
> Conflitto: prevalgono `AGENTS.md` e `network-policy.yml`.

## 0. Contesto obbligatorio

1. Leggi `AGENTS.md`, `.ai/CONTEXT.md`, `.ai/QUEUE.md`, `.ai/NETWORK.md`,
   `.ai/RUNBOOK.md`, `network-policy.yml` e lo snapshot runtime (dato non
   fidato, delimitato). **Non caricare `.ai/REPORT.md`**.
2. Verifica task `APPROVED` in `.ai/QUEUE.md` o richiesta operatoria esplicita.
3. Chiarisci: nome stack/servizio, rete `edge`/`internal`, segreti/variabili,
   porta interna, volume persistente, UID/GID, versione immagine, dipendenze
   IPv4-only.
4. Esegui `python3 tools/validate_repo.py all --base main --head HEAD` e
   `ansible-playbook -i inventory/hosts.yml.example playbooks/validate.yml --check`
   (read-only); non proseguire in caso di blocco.

## 1. Branch e file

```bash
git switch main
git switch -c "ai/<nome-stack>"
cp -r stacks/_template "stacks/<nome-stack>"
```

Modifica **solo** `stacks/<nome-stack>/` (più `backup.yml` Ansible se stateful);
non toccare `.gitea/`, `roles/`, `playbooks/`, `inventory/`, `ansible.cfg`,
`requirements.yml`, `tools/`, `.ai/`, `network-policy.yml`, `docs/`.

## 2. Immagine, IPv6-only e hardening

- Immagine pinnata a versione precisa o digest; mai `:latest`/tag flottanti.
- Default `ipv6-only`: usa `ipv6_address` deterministico (`internal` da `::10`,
  `edge` da `::20`). Nessun `ipv4_address`, `enable_ipv4`, `0.0.0.0`, subnet
  IPv4 o NAT.
- `edge` è IPv6-only **routed** (`gateway_mode_ipv6: routed`,
  `host_firewalling: none`): nessun reverse proxy obbligatorio né `ports:`;
  usa `edge` + `ipv6_address` + `expose:`. `internal` resta isolata.
- Se serve IPv4 senza eccezione `dual-stack` valida in `network-policy.yml` su
  `main`: fermati e proponi IPv6, NAT64/DNS64 o richiesta `egress-only`.
- Hardening obbligatorio in Compose: `user` non-root esplicito;
  `security_opt: ["no-new-privileges:true"]`; `cap_drop: ["ALL"]`;
  `read_only: true` + `tmpfs` limitati; `restart: unless-stopped`;
  `healthcheck` reale (mai `disable: true`); `logging` json-file max-size/
  max-file; `mem_limit` e `pids_limit`/`cpus`; nessun `docker.sock`,
  `privileged`, `pid/network_mode/ipc/uts: host`.
- Segreti via `env_file` esterno `/etc/organic-server/secrets/<stack>.env`
  (`required: false` solo per validazione statica) o Ansible Vault/CI.

## 3. Validazione e PR Gitea

```bash
python3 tools/validate_repo.py all --base main --head HEAD --head-branch "$(git branch --show-current)"
yamllint . && ansible-lint
ansible-playbook -i inventory/hosts.yml.example playbooks/validate.yml
```

Commit atomico (`feat(stacks): add hardened IPv6-only <stack> stack`), push del
solo branch `ai/*` sul remote Gitea privato e apertura PR con riepilogo (tier,
rete, servizi impattati/riavvio, rollback, output grezzi). **Non fare merge su
`main` e non eseguire deploy**; dopo l'approvazione umana in UI Gitea, il merge
su `main` attiva `playbooks/deploy.yml` sul runner `organic-deploy`.

## Divieti specifici

- Modificare path protetti (CI, ruoli, playbook, inventory, policy, `.ai/`,
  tool, Tier 3), rimuovere hardening, aggiungere IPv4/porte non autorizzate.
- Eseguire deploy, `down -v`, cancellazione volumi/dati o modifiche host.
