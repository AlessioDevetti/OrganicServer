# stacks/

Una sottodirectory per ogni stack Docker Compose gestito da OrganicServer.

Convenzioni:

- Nome directory = nome dello stack, in minuscolo con trattini.
- File principale `compose.yml`; variabili non sensibili documentate in `.env.example`, valori reali in `.env` (ignorato da Git) o `/etc/organic-server/secrets/`.
- **Default IPv6-only senza NAT** (`network-policy.yml` → `default_stack: ipv6-only`): indirizzi `ipv6_address` statici, reti `edge`/`internal` esterne; `ipv4_address`, `0.0.0.0`, subnet IPv4 o `enable_ipv4: true` sono ammessi solo con eccezione `dual-stack` approvata su `main`.
- `edge` è **routed** (`gateway_mode_ipv6: routed`): i servizi esposti sono raggiungibili direttamente al proprio IPv6 statico (ACL/rotta sul router upstream OPNsense, es. solo WireGuard/LAN), **senza reverse proxy obbligatorio né `ports:`**. Backend/database su `internal` isolata senza porte host.
- Ogni modifica passa da PR/MR (agente su branch `ai/*`) e viene deployata solo dalla pipeline su `main`; nessun deploy diretto dall'agente.
