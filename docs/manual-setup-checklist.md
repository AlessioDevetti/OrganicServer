# Manual Setup Checklist — Ansible-only + GitOps Gitea (Debian)

> Checklist operativa per Ugo. Nessun comando va eseguito dall'agente AI.
> Segreti solo Ansible Vault/CI o `/etc/organic-server/` (`0600`/`0700`);
> segnaposto solo RFC. Eseguire `--check --diff` prima di ogni apply.

## 0. Revisione branch e merge (operatore)

- [ ] Revisione diff: `git diff main...ai/ansible-only` e `git log --oneline main..ai/ansible-only`.
- [ ] Verifica parità vecchi script → nuovi playbook/CLI nel report di consegna;
      `scripts/`, `config/`, `infra/` rimossi solo nell'ultimo commit.
- [ ] Check locali:
  ```bash
  python3 tools/validate_repo.py all --base main --head ai/ansible-only --head-branch ai/ansible-only
  python3 tools/validate_repo.py expiry --base main
  yamllint . && ansible-lint
  ansible-playbook -i inventory/hosts.yml.example playbooks/validate.yml
  ```
- [ ] Merge umano su `main` locale/Gitea solo dopo approvazione PR; nessun
      push su remote pubblici.

## 1. Gitea, branch protection e token agente

- [ ] Repo **privato** su Gitea; `origin` non punta al template pubblico.
- [ ] Proteggere `main`: PR obbligatoria, approvazione umana (review), status
      check `validate` obbligatorio, no push diretti, no force-push, no
      auto-merge per account bot.
- [ ] Token agente con permessi minimi: solo push su `refs/heads/ai/*` e
      apertura/aggiornamento PR; nessun permesso su `main`, settings, secrets,
      workflows/administration. Nessuna auto-approvazione.
- [ ] Path protetti (Tier 3): `AGENTS.md`, `network-policy.yml`, `.ai/`,
      `.gitea/`, `roles/` (`nftables`, `base_host`, `gitops_runner`,
      `docker_engine`, `docker_stack`, `maintenance`, `agent_runtime`),
      `playbooks/`, `inventory/`, `ansible.cfg`, `requirements.yml`, `tools/`,
      `filter_plugins/`, `docs/`, `examples/ci/`. L'agente è confinato a
      `stacks/` (eccezione onboarding `.ai/CONTEXT.md`/`.ai/NETWORK.md`).
- [ ] `tools/validate_repo.py protected` fallisce su modifica agente a path
      protetti e su blast radius >10 file / >2 stack.

## 2. Inventory, Ansible Vault e utenti separati

- [ ] Installare tooling sul controller/runner (non sull'host nudo):
      `ansible-core >= 2.15`, `python3-yaml`, `yamllint`, `ansible-lint`;
      `ansible-galaxy collection install -r requirements.yml` (pin
      `community.docker 4.8.11`, `ansible.posix 2.1.0`).
- [ ] Creare `inventory/hosts.yml` da `inventory/hosts.yml.example` (ignorato):
      host, `ansible_host`, `ansible_user: organic-deploy`, chiave SSH; per
      runner locale `ansible_connection: local` + `ansible_become: true`.
- [ ] Creare `inventory/group_vars/all/vault.yml` da `.example`, popolare
      token runner/notifiche, cifrare con `ansible-vault encrypt`; password file
      `0600` fuori repo (`/etc/organic-server/ansible/.vault-pass` sul runner),
      mai committato.
- [ ] Verificare che `organic-agent` e `organic-deploy` siano utenti distinti;
      solo `organic-deploy` in gruppo `docker` e con sudo (gestito da
      `roles/base_host`/`roles/docker_engine`); l'agente non deve leggere
      `/var/run/docker.sock` né avere sudoers.
- [ ] Permessi: `/opt/organic-server` root-owned; file normativi non
      scrivibili dall'agente; `/var/lib/organic-server/runtime` e `agent-work`
      `organic-agent` `0700`; `/etc/organic-server` `0700` root.

## 3. Runner Gitea (act_runner) e Gitea opt-in

- [ ] Preferire **Gitea esterno** e registrare `act_runner` pull-based sulla VM
      Debian con utente/host `organic-deploy` e label `organic-deploy`.
- [ ] In `inventory/host_vars/<host>.yml`: `gitops_runner_enabled: true`,
      `gitea_url`, eventuale `gitea_runner_registration_token` in Vault;
      eseguire `bootstrap.yml --check --diff` poi apply. Il container runner
      monta `/var/run/docker.sock` (unico socket del sistema, mai agente).
- [ ] Opzionale greenfield: `gitea_enabled: true` (Tier 3, fuori deploy
      automatico) usa immagine pinnata `gitea/gitea:28.4.0-rootless`, porta SSH
      dedicata `2222` con binding IPv6 esplicito `[::]`, rete `edge` e
      `ipv6_address` placeholder. **Rischio dipendenza circolare** se Gitea e
      runner condividono lo stesso host (restart Docker/Gitea blocca la forge
      che deve approvare/avviare la pipeline): documentare e accettare o usare
      forge esterna.
- [ ] Environment Gitea `production` con secret protetti; job `validate` senza
      segreti di produzione e senza accesso host; `deploy` solo `main` e runner
      `organic-deploy`, concurrency seriale.

## 4. Test `--check --diff` e cutover senza lockout SSH

- [ ] Backup host (config SSH, `/etc/docker/daemon.json`, unit, `/etc/network`,
      volumi/backup applicativi) e snapshot read-only.
- [ ] Verificare accesso out-of-band (console provider/rescue) prima del cutover.
- [ ] **SSH:** prima applicare solo `tags`/role `base_host` in `--check --diff`;
      mantenere una sessione SSH aperta durante il reload; assicurarsi che la
      chiave di `organic-deploy` sia in `authorized_keys` e che
      `organic_sshd_allow_users` (se usato) includa l'operatore; validare il
      drop-in con `sshd -t -f`; usare `reload`, non restart, e verificare un
      nuovo login prima di chiudere la sessione esistente.
- [ ] **Docker:** `roles/docker_engine` valida `daemon.json` con
      `dockerd --validate`; `--check --diff` non deve pianificare restart
      inattesi; verificare `ipv6`, `ip6tables`, `ip-forward`, log rotation e
      `fixed-cidr-v6`; poi verifica live `EnableIPv4=false` su `edge`/`internal`.
- [ ] **Firewall:** con `host_firewalling: none` `roles/nftables` non applica
      regole (assert policy + skip); verificare assenza regole host custom. Non
      passare a `nftables` senza test `nft -c -f` e regole router/ICMPv6.
- [ ] **Rete/IPv6:** `playbooks/bootstrap.yml --check --diff`, poi apply con
      sessione out-of-band; verificare `sysctl net.ipv6.conf.all.forwarding=1`,
      `ip -6 route`, `docker network inspect edge/internal`, servizio edge
      raggiungibile su IPv6 statico e `internal` isolata.
- [ ] **Deploy:** testare `playbooks/deploy.yml --check --diff` con
      `-e target_stacks=whoami`; poi deploy reale; rieseguire due volte e
      verificare `changed=0` (idempotenza). Simulare fallimento healthcheck in
      ambiente di test per verificare rollback configurazione senza perdita
      volumi.
- [ ] **Drift/manutenzione:** `playbooks/drift.yml` e
      `playbooks/maintenance.yml --check --diff`; verificare state file
      `/var/lib/organic-server/deployed-state`; retention solo in
      `runtime/{snapshots,reports,drafts}`.
- [ ] **Agente 06:00:** verificare timer/unit hardened, `flock`, heartbeat
      `last-invocation-utc`/`last-success-utc`, contatore LLM exit 75,
      worktree pulito e nessun accesso Docker/sudo; test manuale
      `systemctl start organic-agent.service` in ambiente di test.
- [ ] **Dead man's switch:** monitor esterno che si aspetti heartbeat
      giornaliero e avvisi se il timer non scatta/host spento; notifiche
      workflow native Gitea per validate/deploy/maintenance.

## 5. Verifica finale

- [ ] `python3 tools/validate_repo.py all --base main --head main --strict`
      (con tooling installato) e `playbooks/validate.yml` exit `0`.
- [ ] PR di test da branch `ai/test`: modifica a `roles/` o `network-policy.yml`
      bloccata da `protected`/CI; Compose con `0.0.0.0:8080:8080` senza
      eccezione bloccato da `tools/validate_repo.py`.
- [ ] Deploy automatico su merge `main` verificato sul runner `organic-deploy`;
      rollback e healthcheck documentati; nessun segreto in log/report.
