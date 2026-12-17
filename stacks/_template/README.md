# `stacks/_template` — blueprint hardened IPv6-only (default)

Questa directory è il modello obbligatorio per ogni nuovo stack in `stacks/`. Non va deployata così com'è: serve a copiare struttura e hardening di base, riducendo il rischio di dimenticare un vincolo. Riferimenti: `AGENTS.md`, `.ai/NETWORK.md`, `network-policy.yml`, `.ai/RUNBOOK.md`.

## 1. Proporre un nuovo stack (GitOps)

L'agente lavora solo su un branch `ai/*` e apre una PR/MR; non esegue deploy. L'operatore approva il merge; il deploy avviene dalla pipeline su `main`.

```bash
git fetch origin
git switch -c "ai/<servizio>" origin/main
cp -r stacks/_template "stacks/<servizio>"
```

## 2. Campi da modificare

| Campo | Cosa fare |
| :--- | :--- |
| `name:` | Nome stack univoco (minuscolo, trattini). |
| `services.example-app:` | Rinominare il servizio con il nome reale. |
| `image:` | Tag preciso o digest `image@sha256:...`; mai `:latest`/tag mobili. |
| `command:` | Comando reale del servizio. |
| `user:` | UID/GID non-root esplicito; usare `PUID:PGID` del volume e documentarlo. |
| `env_file.path` | `/etc/organic-server/secrets/<servizio>.env` (`0600`, dir `0700`), fuori dal repo. |
| `networks` + `ipv6_address` | Una rete pertinente (`internal` da `::10`, `edge` da `::20`) con `ipv6_address` deterministico. **Nessun `ipv4_address`** salvo eccezione `dual-stack` approvata in `network-policy.yml` su `main`. |
| `expose:` | Solo porte interne realmente usate. |
| `healthcheck:` | Probe reale su `[::1]` o indirizzo IPv6 del servizio. |
| `restart:` | `unless-stopped` salvo motivazione. |
| `tmpfs` | Altri path scrivibili solo se necessari, con `noexec,nosuid` e size limitata. |
| `healthchecks.txt` (opzionale) | Endpoint esterni per il deploy CI: righe `https://[...]/health` o `tcp://[host]:porta`. |

### Rete e pubblicazione (IPv6-only, edge routed)

- Backend/database solo su `internal` (`internal: true`), isolata: nessuna esposizione/forward verso l'esterno, con `expose:`.
- `edge` è una rete IPv6-only **routed** (`gateway_mode_ipv6: routed`): i servizi esposti sono raggiungibili **direttamente** al proprio indirizzo IPv6 statico tramite l'host Docker router e il router upstream (OPNsense) che applica ACL/firewall (es. solo WireGuard/LAN). **Nessun reverse proxy obbligatorio** e nessun mapping `ports:` necessario.
- Per esporre un servizio: scegli `edge` con `ipv6_address` deterministico e `expose:` per la porta interna; non aggiungere `ports:`/binding IPv4. Se usi `ports:` per casi eccezionali, solo binding IPv6 esplicito `[::]`.
- `0.0.0.0` o binding IPv4 impliciti sono rifiutati da `scripts/check-network-policy.sh` senza eccezione `dual-stack` valida in `network-policy.yml` su `main`.
- Le reti `edge`/`internal` sono esterne e create da `stacks/_network/compose.yml` (IPv6-only, `enable_ipv4: false`, no NAT; `edge` routed): non ridefinirle.

### Segreti

- Nessun valore reale in `compose.yml`, `.env.example`, README o Git.
- `/etc/organic-server/secrets/<servizio>.env` creato dall'operatore (`0600`, dir `0700`). `required: false` serve solo per la validazione statica: in produzione il file deve esistere (o usare SOPS+age/secret manager approvato).

## 3. Vincoli da non rimuovere mai

- `user:` non-root esplicito; `security_opt: [no-new-privileges:true]`; `cap_drop: [ALL]` (eventuali `cap_add` singoli motivati); `read_only: true` con `tmpfs` limitati.
- Nessun mount di `/var/run/docker.sock` o altri socket runtime; nessun `privileged`, `pid: host`, `network_mode: host`, `ipc: host`.
- Solo reti `edge`/`internal` con `ipv6_address` statico; `internal` per backend/database isolati, `edge` routed per servizi esposti direttamente via IPv6 (senza reverse proxy obbligatorio); nessuna rete/subnet ad-hoc; nessun IPv4 senza eccezione approvata.
- Immagine pinnata, `healthcheck` esplicito, `restart: unless-stopped`.
- Segreti solo tramite `env_file` esterno o meccanismo cifrato approvato.

## 4. Validazione e PR/MR

Dalla root del repository (branch `ai/*`):

```bash
scripts/validate-static.sh
scripts/check-network-policy.sh --base origin/main --head HEAD
scripts/check-protected-paths.sh --base origin/main --head HEAD --head-branch "$(git branch --show-current)"
```

Tutti devono uscire `0`. Poi commit atomico, push del solo branch `ai/*` e PR/MR con `.github/PULL_REQUEST_TEMPLATE.md`. Non eseguire `docker compose up`/`restart` né deploy: il deploy è esclusivo del job CI sul branch protetto `main` (`scripts/deploy-changed-stacks.sh`).
