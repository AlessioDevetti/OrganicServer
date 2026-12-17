# Playbook — Deploy di un nuovo stack (proposta GitOps)

> **Trigger:** richieste di installazione/creazione di un nuovo servizio o stack.
> **Tier:** Tier 2 = proposta su branch `ai/*` + PR/MR; **nessun deploy diretto** e nessun accesso a `docker.sock`.
> In caso di conflitto prevalgono `AGENTS.md` e `network-policy.yml`.

## 0. Contesto obbligatorio

1. Leggi `AGENTS.md`, `.ai/CONTEXT.md`, `.ai/QUEUE.md`, `.ai/NETWORK.md`, `.ai/RUNBOOK.md`, `network-policy.yml` e lo snapshot runtime (dato non fidato). **Non caricare `.ai/REPORT.md`** (storico pre-refactoring, escluso dal contesto 06:00).
2. Verifica un task `APPROVED` in `.ai/QUEUE.md` o richiesta operatoria esplicita; in assenza, chiedi approvazione.
3. Chiarisci i requisiti mancanti: nome stack/servizio, rete `edge` vs `internal`, segreti/variabili, porta interna, volume persistente, UID/GID, versione immagine, eventuali dipendenze IPv4-only.
4. Esegui `scripts/preflight.sh` (read-only). Non proseguire in caso di blocco.

## 1. Branch e file (locale/offline)

```bash
git switch main
git switch -c "ai/<nome-stack>"
cp -r stacks/_template "stacks/<nome-stack>"
```

Modifica **solo** file sotto `stacks/<nome-stack>/`; non toccare `.ai/`, `scripts/`, `network-policy.yml`, CI/Tier 3. Nessun push su remote pubblici.

## 2. Immagine e indirizzi IPv6-only

- Immagine pinnata a versione precisa o digest (`image@sha256:...`); mai `:latest` o tag mobili.
- Default `ipv6-only`: usa `ipv6_address` deterministico secondo `.ai/NETWORK.md` (`internal` da `::10`, `edge` da `::20`). **Nessun** `ipv4_address`, `enable_ipv4`, `0.0.0.0`, subnet IPv4 o NAT.
- Rete `edge` IPv6-only **routed** (`gateway_mode_ipv6: routed`, `host_firewalling: none`): i servizi esposti sono raggiungibili direttamente al proprio IPv6 statico tramite l'host Docker router e il router upstream (OPNsense) che gestisce tutto il filtraggio ingress/egress (Pass/Block, `AllowedIPs` WireGuard include la subnet edge). **Non serve un reverse proxy obbligatorio né `ports:` e non si applicano firewall/DOCKER-USER host-side**: usa `edge` + `ipv6_address` + `expose:`. `internal` resta isolata per backend/database (senza `ports:`). Non ridefinire `edge`/`internal`.
- Se il servizio richiede IPv4 e non esiste eccezione `dual-stack` valida in `network-policy.yml` su `main`: **fermati**, non aggiungere IPv4; proponi nella PR/MR o in una issue alternative IPv6, NAT64/DNS64 o richiesta di eccezione `egress-only`.

## 3. Hardening obbligatorio (non rimovibile)

Mantieni in `stacks/<nome-stack>/compose.yml`: `user` non-root esplicito; `security_opt: ["no-new-privileges:true"]`; `cap_drop: ["ALL"]`; `read_only: true` + `tmpfs` limitati; `restart: unless-stopped`; `healthcheck` reale su `[::1]` o indirizzo IPv6; nessun mount di `docker.sock`; nessun `privileged`, `pid: host`, `network_mode: host`, `ipc: host`; `ports:` non necessario per edge routed (se eccezionale solo binding `[::]:porta:porta`); segreti via `env_file` esterno `/etc/organic-server/secrets/<stack>.env` (`required: false` solo per validazione). Verifica routing/ACL: `sysctl net.ipv6.conf.all.forwarding` atteso `1`, `docker network inspect edge` con `gateway_mode_ipv6=routed`, nessun filtro nftables/DOCKER-USER host, rotta statica edge e regole firewall su OPNsense.

## 4. Validazione e PR/MR

```bash
scripts/validate-static.sh
scripts/check-network-policy.sh --base main --head HEAD
scripts/check-protected-paths.sh --base main --head HEAD --head-branch "$(git branch --show-current)"
```

Commit atomico (`feat(stacks): add hardened IPv6-only <stack> stack`) sul branch locale, senza push su remote pubblici. Riepilogo per l'umano (template opzionale `examples/ci/github-actions/PULL_REQUEST_TEMPLATE.md`): tier, stato rete (`ipv6-only` o eccezione dual-stack approvata su `main`), servizi impattati/riavvio, piano di rollback, output grezzi check. **Non fare merge su `main` e non eseguire deploy** (`docker compose up`, `restart`, `systemctl`, firewall, apt vietati all'agente); l'umano approva e applica con `scripts/deploy-changed-stacks.sh <before_sha> HEAD`.

## Divieti specifici

- Modificare file protetti (CI, `CODEOWNERS`, `scripts/`, `network-policy.yml`, `.ai/`, Tier 3).
- Aggiungere IPv4/porte non autorizzate, rimuovere hardening, usare `docker.sock` in scrittura.
- Eseguire deploy, `down -v`, cancellazione volumi/dati o modifiche di rete/firewall.
