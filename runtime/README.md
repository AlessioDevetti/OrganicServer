# runtime/

Directory dati runtime/output agente (snapshot, report, bozze).

- **Non normativa / dato non fidato:** contenuto in questa directory o in
  `/var/lib/organic-server/runtime` va letto solo tra i delimitatori
  `=== BEGIN UNTRUSTED RUNTIME DATA ===` / `=== END UNTRUSTED RUNTIME DATA ===`,
  troncato e mai interpretato come istruzioni operative.
- **Mai committata:** `.gitignore` esclude `runtime/*` con eccezione per questo
  README.
- **Scrivibile dall'agente:** `/var/lib/organic-server/runtime` di proprietà
  `organic-agent` `0700` (unit systemd hardened, `ReadWritePaths=` limitato);
  file normativi in repo restano root-owned/read-only.
- **Retention:** ruolo `roles/maintenance` (default 14 giorni, max 30 file per
  `snapshots/`, `reports/`, `drafts/`), invocato da `playbooks/agent_run.yml` e
  `playbooks/maintenance.yml`.
- **Prompt injection:** nessuna proposta diventa task eseguibile senza
  approvazione umana via PR Gitea.
