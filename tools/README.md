# tools/validate_repo.py

CLI Python standalone (PyYAML) per validazione deterministica offline. Non
modifica host/repository: legge Git, file, YAML/Compose e opzionalmente invoca
tool esterni (`yamllint`, `ansible-lint`, `ansible-playbook --syntax-check`,
`docker compose config`, `gitleaks`).

```bash
python3 tools/validate_repo.py all --base main --head HEAD --head-branch ai/example --actor bot
python3 tools/validate_repo.py network --base main --head HEAD
python3 tools/validate_repo.py protected --base main --head HEAD --head-branch ai/x
python3 tools/validate_repo.py static --strict
python3 tools/validate_repo.py expiry --base main
```

Sostituisce 1:1:

- `scripts/check-network-policy.sh` + `scripts/lib/network_policy_analyzer.pl`
  → parsing YAML strutturato (`network`, `expiry`), policy dal ref base,
  eccezioni/scadenze, IPv4/bypass host/blocchi Compose;
- `scripts/check-protected-paths.sh` → attore agente, path protetti estesi
  (`.gitea/`, `roles/`, `playbooks/`, `inventory/`, `ansible.cfg`,
  `requirements.yml`, `tools/`), onboarding, blast radius;
- `scripts/validate-static.sh` → YAML/Python, lint Ansible se disponibili,
  Compose config, immagini pinnate, hardening stack, segreti/IP, daemon
  Docker, prompt-bloat, LF, workflow Gitea, coerenza rete/firewall e uso
  esclusivo di `community.docker.docker_compose_v2`.

Chiamato da `playbooks/validate.yml`, `.gitea/workflows/validate.yml` e dai
playbook operativi; exit `0` conforme, `1` violazione, `2` errore input/ref.
Test: `python3 -m unittest discover -s tools -p 'test_*.py'`.
