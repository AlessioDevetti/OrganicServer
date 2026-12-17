# Rete IPv6-only routed, firewall gated e dipendenze IPv4-only (Debian)

> Documento operativo Tier 3. Target Debian. Segnaposto RFC:
> `2001:db8::/32`, `fd00::/8`, `192.0.2.0/24`, `198.51.100.0/24`,
> `203.0.113.0/24`, `example.com`.

## 1. Architettura `edge` routed, nessun NAT, nessun proxy obbligatorio

- `network-policy.yml` su `main`: `default_stack: ipv6-only`,
  `edge.gateway_mode_ipv6: routed`, `edge.nat: none`,
  `edge.host_firewalling: none`, `ingress_filtering: upstream-router`,
  `egress_filtering: upstream-router`, `exceptions: []`.
- `stacks/_network/compose.yml` (gestito da `roles/docker_stack`, subnet/
  gateway iniettati da `inventory/group_vars/all/network.yml`):
  - `edge`: `enable_ipv6: true`, `enable_ipv4: false`, `internal: false`,
    `gateway_mode_ipv6: "routed"`, `enable_ip_masquerade: "false"`.
  - `internal`: `enable_ipv6: true`, `enable_ipv4: false`,
    `internal: true`.
- Ogni servizio `edge` è raggiungibile direttamente sul proprio
  `ipv6_address` statico (placeholder `2001:db8:20::20`), senza reverse proxy
  obbligatorio né `ports:`. `internal` resta isolata.
- Nessun NAT IPv4/NAT66; IPv6 instradato nativamente end-to-end.
- Requisito Docker: Engine con supporto `gateway_mode_ipv6=routed` e
  `enable_ipv4: false`; `docker compose config --quiet` verifica i file.

## 2. Host Debian router di transito e RFC 7217

`roles/base_host` abilita in modo persistente:

```text
net.ipv6.conf.all.forwarding = 1
```

in `/etc/sysctl.d/99-organic-ipv6-forward.conf`, e verifica il valore in
`playbooks/bootstrap.yml` e `playbooks/drift.yml`.

Dove Ansible configura interfacce host, usare indirizzamento opaco **RFC 7217**
(senza EUI-64 esposto al MAC): impostare `organic_rfc7217_interfaces` in
inventory (default `[]` per non cambiare indirizzi/lockout) e il ruolo imposta
`net.ipv6.conf.<iface>.addr_gen_mode = 2` in
`/etc/sysctl.d/99-organic-rfc7217.conf`. Gli indirizzi IPv6 statici dei
container Compose restano espliciti e documentati (host ID stabile).

## 3. Firewall host: GATED, policy `host_firewalling: none`

> [!WARNING]
> Con la policy vigente `edge.host_firewalling: none`, `roles/nftables` verifica
> la policy e **non applica alcuna regola host**. Tutto il filtraggio
> ingress/egress resta sul router upstream (es. OPNsense): rotta statica per la
> subnet `edge` verso l'IPv6 dell'host Docker, regole Pass/Block, WireGuard
> `AllowedIPs` con la subnet `edge`, nessun NAT66.

- `config/nftables/organic-docker.nft.example` è stato sostituito dal template
  `roles/nftables/templates/organic.nft.j2` (famiglia `inet`, default drop
  ingress, loopback, established/related, ICMPv6 necessario, SSH, forward
  accept). Il ruolo lo rende e valida con `nft -c -f %s` **solo** se un
  operatore Tier 3 modifica esplicitamente `network-policy.yml` a
  `host_firewalling: nftables`; in tal caso ha effetto opt-in.
- Non eseguire `flush ruleset` con Docker attivo: il template non cancella le
  catene Docker e richiede comunque verifica `nft -c -f` + `--check --diff`.
- Con policy `none` verificare read-only che non restino regole host custom
  (`nft list ruleset`, `iptables-nft -V`, `ip6tables-nft -V`).

## 4. Router upstream (es. OPNsense) e WireGuard

1. Assegnare all'host Debian un IPv6 stabile sull'interfaccia LAN/transit.
2. Rotta statica `edge` (placeholder `2001:db8:20::/64`) → IPv6 host Docker.
3. Regole firewall ingresso/uscita sul router: default deny, Pass solo dalle
   sorgenti/porte autorizzate; nessuna rotta/regola verso `internal`.
4. WireGuard: includere la subnet `edge` in `AllowedIPs`; nessun NAT66.
5. Verifica end-to-end da client autorizzato:
   `curl -6 -I "http://[2001:db8:20::20]:8080/"`; `internal` non raggiungibile.

## 5. Docker Engine e verifica live

`roles/docker_engine` rende `/etc/docker/daemon.json` con `ipv6: true`,
`ip6tables: true`, `ip-forward: true`, `fixed-cidr-v6` IPv6 (placeholder
`2001:db8:10::/64`), log rotation, `live-restore`, `no-new-privileges`,
nessun pool IPv4; valida con `dockerd --validate --config-file %s`.

Verifiche read-only post-deploy (anche `playbooks/drift.yml`):

```bash
systemctl is-active docker
sysctl net.ipv6.conf.all.forwarding      # atteso 1
ip -6 addr show; ip -6 route show
docker network inspect edge --format '{{.Name}} EnableIPv4={{.EnableIPv4}} EnableIPv6={{.EnableIPv6}} Internal={{.Internal}} ipam={{json .IPAM.Config}} opts={{json .Options}}'
docker network inspect internal --format '{{.Name}} EnableIPv4={{.EnableIPv4}} EnableIPv6={{.EnableIPv6}} Internal={{.Internal}}'
ss -6 -tulpn; ss -4 -tulpn
nft list ruleset                         # nessun filtro host custom con policy none
```

Se `docker0` o bridge mostrano IPv4 residuo, trattare come Tier 3
(isolamento/disabilitazione bridge IPv4).

## 6. Dipendenze IPv4-only

1. Preferenza: **NAT64/DNS64** al gateway (Tier 3); il servizio resta
   IPv6-only, verificare `getent ahostsv6 <endpoint>`.
2. Fallback: eccezione `dual-stack` con `scope: egress-only`, `approved_by`
   umano e `review_after` in `network-policy.yml` su `main`; niente binding
   IPv4 in ingresso.
3. `ingress-and-egress` solo con necessità provata e scadenza ravvicinata.
4. Scadenze: `python3 tools/validate_repo.py expiry --base main` fallisce oltre
   `review_after` e avvisa entro 30 giorni; il workflow `maintenance.yml` lo
   esegue schedulato.

## 7. Controllo statico

`tools/validate_repo.py` (chiamato da `playbooks/validate.yml` e dal workflow
PR Gitea) legge la policy dal branch base, analizza i Compose con PyYAML e
blocca IPv4 senza eccezione valida, bypass host, NAT66, binding non `[::]`,
subnet IPv4; verifica inoltre coerenza `edge` routed, `host_firewalling`,
gating `roles/nftables`, assenza modulo Compose v1 e hardening stack.
