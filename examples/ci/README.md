# examples/ci/ — GitOps remoto opzionale

Il **workflow predefinito di OrganicServer è 100% locale/offline**: il repository
clonato sulla VM Debian è la *single source of truth*, l'agente propone su branch
`ai/*`, l'operatore revisiona con `git diff`, valida con gli script locali, fa
`git merge` su `main` locale e applica con `scripts/deploy-changed-stacks.sh`.
Non servono GitHub Actions, runner remoti, `origin` pubblico o Internet.

Questa directory contiene solo **esempi non attivi** per chi vuole in più una
piattaforma GitOps remota/privata (GitHub privato, Gitea, Forgejo, GitLab).

## Cosa copiare (solo nel proprio repo privato)

- `github-actions/deploy.yml` — deploy manuale solo `main` su runner self-hosted `production` (decommentare `push` solo dopo rodaggio).
- `github-actions/maintenance.yml` — scadenze `review_after` su `ubuntu-latest` e drift check read-only sul runner self-hosted (alternativa: timer systemd locale).
- `github-actions/CODEOWNERS.example` — copiare come `.github/CODEOWNERS` e sostituire `@<tuo-username>` con l'operatore umano.
- `github-actions/PULL_REQUEST_TEMPLATE.md` — copiare come `.github/PULL_REQUEST_TEMPLATE.md` se si usa GitHub/Gitea/Forgejo.

## Piattaforme supportate (adattando i template)

- **GitHub privato:** copiare i file in `.github/`, configurare environment `production` con required reviewers, secret protetti e runner self-hosted pull-based con label `self-hosted, linux, production`.
- **Gitea / Forgejo:** copiare i workflow in `.gitea/workflows/` o `.forgejo/workflows/`, usare `runs-on: [self-hosted, linux, production]`, proteggere `main` via branch protection/Rulesets e definire secrets in environment protetto; `CODEOWNERS` può non essere supportato: usare branch protection con approvazione obbligatoria.
- **GitLab:** convertire i job in `.gitlab-ci.yml` con `rules`, `environment: production`, `resource_group`, runner taggato `production` e variabili protette; proteggere `main` con merge request obbligatoria e approval rules.

## Requisiti per abilitare il remoto (facoltativi)

1. Rimuovere/rinominare l'`origin` pubblico del template e puntare `origin` a un repo privato (vedi `examples/ci/README.md` e `scripts/init-local-instance.sh`).
2. Configurare branch protection/Rulesets su `main`: no push diretti, PR/MR obbligatoria, review umana, nessun auto-merge per il bot; bot con permessi minimi solo push su `ai/*` e nessun permesso `workflows`.
3. Registrare un runner self-hosted **pull-based** sulla VM Debian con utente dedicato `organic-deploy` (Docker access) separato da `organic-agent` (niente `docker.sock`).
4. Segreti CI solo nel secret manager protetto (SOPS+age o secret manager della piattaforma). I segreti runtime restano in `/etc/organic-server/`.
5. I file protetti (`.github/**`, `CODEOWNERS`, `scripts/**`, `network-policy.yml`, `.ai/**`, `AGENTS.md`, `config/**`, `infra/**`) restano revisionati dall'umano via CODEOWNERS/approvazione.

In assenza di questi passaggi, il repository continua a funzionare in locale:
usare i comandi di `README.md` e `.ai/RUNBOOK.md`.
