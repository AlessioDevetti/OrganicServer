# logs/

Note post-mortem e milestone di manutenzione (non dati runtime dell'agente).

I report giornalieri e di audit dell'agente sono output runtime **non fidati** in `$ORGANIC_RUNTIME_DIR/reports/` (default `/var/lib/organic-server/runtime/reports`, in locale `runtime/reports`), ignorati da Git e ruotati da `scripts/prune-runtime.sh`. Lo storico pre-refactoring è in `.ai/REPORT.md` (normativo read-only).
