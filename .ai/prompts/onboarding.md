# Playbook — Onboarding locale (una tantum, non caricato alle 06:00)

> **Trigger:** primo setup dopo `git clone` / *Use this template* su VM Debian.
> **Uso:** una sola volta; questo file è **escluso dal contesto del run giornaliero 06:00**.
> **Output:** branch locale `ai/onboarding` con bozze, poi revisione e `git merge` umano su `main` locale.
> Target fisso **Debian**; zero segreti/IP reali nel repository (segnaposto RFC solo nei template).

## 0. Sicurezza remote (obbligatoria prima di qualsiasi scrittura)

1. Esegui `git remote -v`. Se `origin` punta ancora al repository pubblico del template (`AlessioDevetti/OrganicServer`), **fermati e avvisa l'utente**: non scrivere dati reali dell'infrastruttura su un remote pubblico (rischio leak).
2. Proponi all'utente una delle opzioni (operatore esegue):
   - `scripts/init-local-instance.sh --rename-origin-upstream` (conserva il template come `upstream`), oppure
   - `scripts/init-local-instance.sh --remove-origin`, oppure
   - `scripts/init-local-instance.sh --init-bare /var/lib/organic-server/repo.git` (repo Git bare locale come `origin`), oppure
   - puntare `origin` a un repo privato controllato dall'utente.
3. Solo dopo che `origin` non punta più al repo pubblico procedere. Non eseguire `git push` su remote pubblici.

## 1. Discovery esclusivamente read-only

Usa `scripts/collect-snapshot.sh --stdout` (output delimitato `UNTRUSTED RUNTIME DATA`, troncato/sanitizzato) e ispezione non distruttiva:

- Debian/kernel/Docker: `cat /etc/os-release`, `uname -r`, `docker version`, `docker compose version`;
- rete: `ip -6 a`, `ip -6 r`, `ss -6 -tulpn`, `ip -4 a`, `ss -4 -tulpn`, `docker network inspect edge internal` (su edge atteso `gateway_mode_ipv6=routed`), `sysctl net.ipv6.conf.all.forwarding`, `nft list ruleset` (verificare assenza di regole host custom che filtrino edge);
- architettura routed: annota gateway IPv6 dell'host Docker, subnet edge, rotta statica/regole firewall/`AllowedIPs` WireGuard da configurare su OPNsense per il riepilogo (non modificare router/firewall/sysctl). L'host Debian non deve avere firewall/ACL/DOCKER-USER custom: tutto il filtraggio ingress/egress è sul router;
- dipendenze IPv4-only: endpoint/servizi che richiedono IPv4 → annotali come **proposta** di eccezione `dual-stack` (`egress-only` o `ingress-and-egress` con motivazione), senza modificare `network-policy.yml`;
- workload: `docker ps -a`, `docker compose ls`, stack esistenti in `stacks/`, volumi e percorsi di backup;
- systemd: `systemctl list-timers --all`, `systemctl status docker`;
- file sensibili: verifica solo esistenza/permessi di `/etc/organic-server/secrets/` e `/etc/organic-server/*.env`, **non** leggerne/stamparne il contenuto.

Non modificare Docker, firewall, rete, unit systemd, volumi o produzione.

## 2. Proposta su branch `ai/onboarding`

```bash
git fetch --all --prune 2>/dev/null || true
git switch main
git switch -c ai/onboarding
```

Compila **solo**:
- `.ai/CONTEXT.md` — baseline reale: host, prefissi IPv6, reti, stack/servizi, indirizzi, porte autorizzate (segnaposto se dato non disponibile);
- `.ai/NETWORK.md` — solo se serve allineare prefissi/subnet reali ai placeholder (mantieni invariati i guardrail);
- `stacks/<servizio>/compose.yml` — bozze hardened per i servizi rilevati (`stacks/_template`), IPv6-only di default, immagini pinnate, nessun bypass host, segreti via `env_file` esterno. I servizi da esporre vanno su `edge` routed con `ipv6_address` statico e `expose:` (senza reverse proxy obbligatorio né `ports:`); backend/database su `internal` isolata.

**Non modificare** (protetti): `network-policy.yml`, `scripts/`, `AGENTS.md`, `infra/systemd/`, `config/`, `.github/`, altri file `.ai/` normativi. Eventuali servizi che richiedono IPv4 vanno elencati nel riepilogo come proposta di eccezione `dual-stack` per approvazione umana manuale in `network-policy.yml` su `main`.

**Vietato** scrivere password, token, chiavi private, certificati o contenuti di `.env` reali: nessun segreto in Git, commit, diff o report.

## 3. Validazione e riepilogo per l'utente

Esegui (senza push):

```bash
git add .ai/CONTEXT.md .ai/NETWORK.md stacks/
git diff --cached --stat
git commit -m "feat(onboarding): populate local baseline from read-only discovery"
scripts/check-protected-paths.sh --base main --head ai/onboarding --head-branch ai/onboarding
scripts/check-network-policy.sh --base main --head ai/onboarding
scripts/validate-static.sh --strict
git diff --stat main...ai/onboarding
```

Nota: `check-protected-paths.sh` consente su `ai/onboarding` solo `.ai/CONTEXT.md` e `.ai/NETWORK.md` oltre a `stacks/`; ogni altro path protetto resta vietato. Se la discovery produce molti stack/oltre il blast radius, fermati e chiedi all'utente come suddividere le proposte.

Chiudi lasciando all'utente il riepilogo (file creati/modificati, dipendenze IPv4 da approvare, `git diff --stat`) e i comandi esatti per validare e mergiare in locale:

```bash
git switch main
git merge --no-ff ai/onboarding
scripts/validate-static.sh --strict
```

Solo l'utente approva il merge e, quando pronto, applica con `scripts/deploy-changed-stacks.sh <before_sha> HEAD` (o seguirà la procedura locale di `.ai/RUNBOOK.md`).
