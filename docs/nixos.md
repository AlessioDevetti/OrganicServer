# NixOS flake — deploy, rete dual-stack, disco piccolo, segreti e report

> Documento tecnico del target NixOS. Nessun comando mutante va eseguito
> dall'agente; test locali solo `nix flake check` / `nixos-rebuild build`
> (mai `switch`). Placeholder solo RFC.

## 1. Struttura

- `flake.nix`: input `nixpkgs` e `sops-nix` pinnati; output
  `nixosConfigurations.target` e `checks.x86_64-linux.target`. Eseguire
  `nix flake lock` e committare `flake.lock` al primo utilizzo.
- `lib/network-policy.nix`: parser minimale **puro Nix, senza IFD**
  (`builtins.readFile` + `builtins.split`/`builtins.match` in valutazione,
  nessuna derivation/yq/Python/rete): legge `network-policy.yml` dal sorgente
  nel Nix store ed estrae gli scalari top-level e le chiavi a due spazi di
  `edge`/`internal`; se una chiave manca o il formato cambia il valore è
  `null` e le assertions falliscono fail-closed. È usato dalle assertions
  build-time in `modules/policy-assertions.nix`.
- `modules/network-ipv6.nix`: forwarding IPv6, RFC 7217 opzionale, firewall
  host disabilitato, opzioni subnet/IPv4 fallback.
- `modules/policy-assertions.nix`: assertions build-time su policy e Docker.
- `modules/docker.nix`: Docker Engine dual-stack, `ipv6`, `ip6tables`,
  `iptables`, `ip-forward`, `fixed-cidr-v6`, log rotation, hardening.
- `modules/stacks.nix`: reti condivise e stack Compose in `stacks/` tramite
  unit systemd (`up -d --remove-orphans` / `down --remove-orphans`, mai volumi).
- `modules/users-ssh.nix`: utenti `organic-agent`/`organic-deploy` separati,
  SSH hardening, tmpfiles runtime. `organic-deploy` non è nel gruppo `wheel`
  e sudoers concede NOPASSWD solo a
  `/run/current-system/sw/bin/nixos-rebuild switch --flake *` e
  `/run/current-system/sw/bin/nixos-rebuild switch --rollback` (niente `ALL`).
- `modules/secrets.nix`: `sops-nix`, chiave age fuori repo, `sops.templates`
  per `.env` stack e report.
- `modules/disk-small.nix`: generazioni limitate, GC Nix, journald, prune
  Docker sicuro.
- `modules/auto-upgrade.nix`: modalità CI (default) o `system.autoUpgrade`
  opt-in Tier 3.
- `modules/report.nix`: unit non bloccanti `organic-report.service` e
  `organic-report@.service`.
- `tools/organic_report.py`: validazione schema JSON, troncamento log,
  redazione, scrittura `UNTRUSTED RUNTIME DATA`, commit status Gitea.
- `hosts/target/default.nix`: configurazione host con placeholder; importa
  `hardware-configuration.nix` solo se presente (ignorato da Git).

## 2. Rete dual-stack IPv6-first e interazione Docker/firewall

Policy: `network-policy.yml` (`default_stack: dual-stack-ipv6-first`,
`ipv6_first: true`, `ipv4_fallback: true`, `edge.gateway_mode_ipv6: routed`,
`edge.nat: none`, `edge.host_firewalling: none`, `ipv4_ingress: forbidden`).

- **IPv6-first:** `edge` routed con IPv6 statico per servizio; `internal`
  isolata (`internal: true`); forwarding IPv6
  `net.ipv6.conf.all.forwarding=1`; RFC 7217 opzionale per interfacce host
  (`organic.network.rfc7217Interfaces`, `addr_gen_mode=2`).
- **IPv4 fallback:** non viene disabilitato forzatamente: reti Compose
  `enable_ipv4: true` con subnet/gateway placeholder RFC 5737 e IPAM base;
  nessun `ports:` IPv4/`0.0.0.0`, nessun `ipv4_address` statico e nessuna
  configurazione manuale di NAT IPv4 o port-forwarding. Il traffico IPv4 di
  base usa il comportamento Docker di default.
- **`ip6tables = true` + `gateway_mode_ipv6: routed` + `networking.firewall.enable = false`:**
  - `networking.firewall.enable = false` (e `networking.nftables.enable =
    false`) significa che NixOS **non installa filtri host**; non equivale a
    “nessuna regola nel kernel”. Docker con `iptables = true` e
    `ip6tables = true` crea e mantiene le proprie catene iptables-nft/
    ip6tables-nft per bridge, isolamento reti (inclusa `internal`) e
    forwarding.
  - `gateway_mode_ipv6: routed` dice a Docker di **non mascherare IPv6**
    (nessun NAT66) e di lasciare il forwarding instradato verso l'upstream:
    serve `net.ipv6.conf.all.forwarding=1` sull'host, una rotta statica per la
    subnet `edge` sul router upstream e regole Pass/Block sul router stesso.
  - Le regole Docker `ip6tables` continuano a valere anche sul forwarding:
    non aggiungere filtri custom `DOCKER-USER`/nftables host (sarebbero in
    conflitto con `host_firewalling: none`). Se il traffico routed viene
    bloccato, diagnosticare con `nft list ruleset`/`ip6tables-nft -L` e
    correggere router/Docker, non con regole host manuali.
  - `internal: true` resta isolata dalle regole Docker; nessuna regola/rotta
    del router deve puntare a `internal`.
- Router upstream (es. OPNsense/WireGuard): rotta statica `edge` verso IPv6
  host Docker, regole ingress/egress, `AllowedIPs` con subnet `edge`, nessun
  NAT66; filtraggio IPv4 non gestito manualmente dal target.

## 3. Disco ridotto (~20 GB)

- `boot.loader.systemd-boot.configurationLimit` e
  `boot.loader.grub.configurationLimit` = `organic.disk.configurationLimit`
  (default `3`).
- `nix.gc.automatic = true`, `dates = daily`, `options =
  "--delete-older-than 3d"`.
- `nix.settings.auto-optimise-store = true`.
- `services.journald.extraConfig = "SystemMaxUse=200M"`.
- Timer `organic-docker-prune` (default weekly) esegue solo
  `docker image prune -af --filter until=168h` e
  `docker builder prune -af --filter until=168h`: **nessun volume, container
  o dato persistente** viene toccato.

## 4. Segreti sops-nix

- `organic.secrets.enable = true` dopo aver predisposto:
  - file sops cifrato sul target (default `/etc/organic-server/sops/secrets.yaml`,
    fuori repo) con chiave `age` privata fuori repo
    (`/var/lib/sops-nix/key.txt`, `0600`);
  - eventuali segreti stack in `organic.stacks.<name>.envSecrets = { ENV_VAR =
    "secret_name"; }`.
- `sops.templates."<stack>.env"` genera il file `.env` montato/passato via
  `ORGANIC_STACK_ENV_FILE`; `sops.templates."organic-report.env"` fornisce
  `ORGANIC_GITEA_TOKEN` (permessi minimi: solo commit status).
- Nessun segreto, chiave age o token in Git; `.gitignore` esclude `secrets/`,
  `vault.yml`, `hardware-configuration.nix`.

## 5. Modalità deploy e report

- **A — CI runner (default, `organic.deploy.mode = "ci"`):** PR → validate →
  approvazione umana → merge `main` → workflow `deploy.yml` su runner
  `organic-deploy` → pre-flight `tools/validate_repo.py` + `nix flake check`
  → `sudo -n /run/current-system/sw/bin/nixos-rebuild switch --flake .#target`
  → healthcheck read-only (Docker, forwarding IPv6, reti edge/internal,
  `organic-network.service`). Su fallimento il workflow esegue
  `nixos-rebuild switch --rollback` alla generazione precedente; volumi/DB non
  ripristinati. `maintenance.yml` schedulato esegue expiry, validazione
  statica/Nix, `nixos-rebuild build --flake .#target` (dry-build) e healthcheck
  read-only, senza switch.
- **B — `system.autoUpgrade` (opt-in Tier 3, `mode = "auto-upgrade"`):**
  timer pull diretto del flake da `main`; salta il runner CI/CD. Rischi:
  nessun health gate pre-switch, `main` compromesso arriva in produzione,
  dipendenza circolare se Gitea è sullo stesso host, rollback solo NixOS.
  `allowReboot = false`.
- **Report non bloccante:** su successo `nixos-upgrade` avvia
  `organic-report.service` con `systemctl --no-block`; su fallimento
  `OnFailure=organic-report@failure.service`. Entrambi eseguono
  `tools/organic_report.py <success|failure>` con `TimeoutStartSec=30` e
  timeout interni; errori di rete/log non bloccano target/agente. Il payload
  JSON è validato (`schema_version`, outcome, campi, timestamp UTC), log
  troncati/redatti, salvato in `/var/lib/organic-server/runtime/reports` come
  UNTRUSTED RUNTIME DATA; commit status Gitea aggiornato solo se token e commit
  sono disponibili. In caso di errore di invio a Gitea viene stampato un
  **WARN esplicito su stderr/journald** e il processo esce comunque 0 (non
  bloccante).
- Estensione futura opzionale: receiver HTTP(S) sulla macchina agente con
  HMAC/mTLS; il commit status Gitea resta il canale base.

## 6. Comandi esatti sulla macchina con Nix

Eseguire nella root del repository, come utente con accesso al daemon Nix
(non serve `sudo` per build/check; `nixos-rebuild switch` solo dall'operatore):

```bash
# 1) Genera/aggiorna flake.lock (poi committare flake.lock)
nix --extra-experimental-features 'nix-command flakes' flake lock

# 2) Valida flake e check NixOS (senza switch)
nix --extra-experimental-features 'nix-command flakes' flake check

# 3) Dry-build completo del target (nessuno switch, crea solo result/ ignorato)
nixos-rebuild build --flake .#target

# 4) Validatori repository e test Python
python3 tools/validate_repo.py all --base main --head HEAD --head-branch main --policy-ref HEAD
python3 -m unittest discover -s tools -p 'test_*.py'
docker compose -f stacks/_network/compose.yml config --quiet
```

Se `nix-command`/`flakes` non sono abilitati globalmente, prefissare i comandi
`nix` con `--extra-experimental-features 'nix-command flakes'` e usare
`NIX_CONFIG='experimental-features = nix-command flakes' nixos-rebuild build --flake .#target`.
Non eseguire `nixos-rebuild switch`, `systemctl`, `docker compose up/down` o
`nft` senza approvazione operatore e finestra di manutenzione.
