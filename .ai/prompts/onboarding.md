# Playbook — Onboarding locale (una tantum, escluso dal contesto 06:00)

> **Trigger:** primo setup dopo clone/template su VM Debian.
> **Output:** branch `ai/onboarding` con bozze, poi revisione umana e merge su
> `main` tramite PR Gitea. Target fisso Debian; zero segreti/IP reali in Git.

## 0. Sicurezza remote e inventory (operatore)

1. `git remote -v`: se `origin` punta al template pubblico, **fermati** e
   avvisa l'utente; configurare un remote Gitea **privato** controllato.
2. Verifica che l'operatore abbia creato (fuori Git):
   - `inventory/hosts.yml` (da `inventory/hosts.yml.example`) con host/utente
     `organic-deploy` e chiave SSH;
   - `inventory/group_vars/all/vault.yml` cifrato con Ansible Vault (token
     runner, notifiche) e vault password file `0600` fuori repo;
   - eventuali override in `inventory/host_vars/` (subnet reali, Gitea URL).
3. Non eseguire `git push` su remote pubblici; nessun segreto in commit/diff.

## 1. Discovery read-only

Usa `ansible-playbook -i /etc/organic-server/ansible/hosts.yml playbooks/audit_snapshot.yml`
(output delimitato `UNTRUSTED RUNTIME DATA`, troncato/sanitizzato) e
`playbooks/validate.yml`:
- Debian/kernel/Docker, `ip -6 a/r`, `ss -6/-4 -tulpn`, reti `edge`/`internal`,
  forwarding IPv6, `nft list ruleset` (con policy `none` nessun filtro host
  custom), rotta edge/regole OPNsense/WireGuard da configurare;
- dipendenze IPv4-only: annotale come proposta `dual-stack` (`egress-only`
  preferito) senza modificare `network-policy.yml`;
- workload esistenti, stack in `stacks/`, volumi/backup, timer systemd,
  esistenza/permessi `/etc/organic-server/` (mai contenuto segreti).

Non modificare Docker, firewall, rete, unit systemd, volumi o produzione.

## 2. Proposta su branch `ai/onboarding`

```bash
git switch main
git switch -c ai/onboarding
```

Compila **solo**:
- `.ai/CONTEXT.md` — baseline reale con segnaposto se dato mancante;
- `.ai/NETWORK.md` — solo prefissi/subnet reali, guardrail invariati;
- `stacks/<servizio>/compose.yml` — bozze hardened IPv6-only da
  `stacks/_template`, immagini pinnate, healthcheck reale, logging/limiti,
  nessun bypass host; servizi esposti su `edge` routed con `ipv6_address` e
  `expose:` (senza proxy obbligatorio né `ports:`), backend su `internal`;
  `stacks/<servizio>/backup.yml` Ansible per stack stateful (mai shell).

**Non modificare** `network-policy.yml`, `roles/`, `playbooks/`, `inventory/`,
`ansible.cfg`, `requirements.yml`, `tools/`, `.gitea/`, `AGENTS.md`, altri file
`.ai/`. Proponi eventuali eccezioni dual-stack all'operatore.

## 3. Validazione e PR Gitea

```bash
git add .ai/CONTEXT.md .ai/NETWORK.md stacks/
git diff --cached --stat
git commit -m "feat(onboarding): populate local baseline from read-only discovery"
python3 tools/validate_repo.py all --base main --head ai/onboarding --head-branch ai/onboarding
ansible-playbook -i inventory/hosts.yml.example playbooks/validate.yml
git diff --stat main...ai/onboarding
```

Se la discovery produce oltre blast radius (10 file/2 stack), fermati e chiedi
all'utente come suddividere. Push del solo branch `ai/*` su Gitea privato e
apertura PR; l'utente approva nella UI Gitea e il merge su `main` attiva il
deploy automatico. Non fare merge/deploy dall'agente.
