# stacks/

Una sottodirectory per ogni stack Docker Compose gestito da OrganicServer.

Convenzioni:

- Nome directory = nome stack, minuscolo con trattini; file principale
  `compose.yml`.
- Stato dichiarativo in `inventory/group_vars/all/stacks.yml` (`organic_stacks`:
  `state: present|absent`; `organic_stacks_absent` per rimozioni); gestito dal
  ruolo `roles/docker_stack` con `community.docker.docker_compose_v2` (mai
  `docker compose up/down` manuale).
- **Default IPv6-only senza NAT** (`network-policy.yml`): `ipv6_address`
  statico, reti `edge`/`internal` esterne; `ipv4_address`, `0.0.0.0`, subnet
  IPv4 o `enable_ipv4: true` solo con eccezione `dual-stack` approvata su `main`.
- `edge` è **routed** (`gateway_mode_ipv6: routed`): servizi raggiungibili
  direttamente sul proprio IPv6 statico (ACL/rotta sul router upstream),
  **senza reverse proxy obbligatorio né `ports:`**. Backend/database su
  `internal` isolata senza porte host.
- Hardening obbligatorio: `user` non-root, `no-new-privileges`, `cap_drop: ALL`,
  `read_only`, `tmpfs` limitati, `restart: unless-stopped`, healthcheck reale
  (mai `disable: true`), logging json-file max-size/max-file, `mem_limit` e
  `pids_limit`/`cpus`, nessun `docker.sock`/bypass host.
- Stack stateful: marker `.stateful` e `stacks/<stack>/backup.yml` (task
  Ansible, mai shell) eseguito da `playbooks/deploy.yml` prima del recreate.
  Rollback configurazione automatico; volumi mai rimossi.
- Ogni modifica passa da PR Gitea (agente su branch `ai/*`, solo `stacks/`) e
  viene deployata solo dalla pipeline su `main` (runner `organic-deploy`).
