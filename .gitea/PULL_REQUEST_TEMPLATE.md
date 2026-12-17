## Descrizione

<!-- Sintesi della proposta (agente su branch ai/* o operatore). Nessun segreto. -->

## Tier coinvolti

- [ ] Tier 1 — sola lettura / nessuna modifica applicativa
- [ ] Tier 2 — proposta dichiarativa in `stacks/` (deploy solo dopo merge su `main`)
- [ ] Tier 3 — richiede intervento umano (descrivere in "Note Tier 3 / Pending human approval")

## Stato rete

- [ ] `ipv6-only` (default `network-policy.yml`, nessun IPv4/NAT)
- [ ] `dual-stack` — eccezione approvata su `main`: `service=<nome>`, `scope=<egress-only|ingress-and-egress>`, `review_after=<YYYY-MM-DD>`
- [ ] Modifica alla policy `network-policy.yml` (solo operatore umano; Tier 3)

## Servizi impattati / da riavviare

| Stack | Servizio | Modifica | Riavvio necessario | Note |
| :--- | :--- | :--- | :--- | :--- |
| `<stack>` | `<service>` | `<immagine/config>` | sì/no | |

## Piano di rollback

- Commit/configurazione sana: `<sha o riferimento>`
- Procedura: `playbooks/deploy.yml` ripristina la configurazione al commit precedente in caso di errore; i volumi non vengono rimossi.
- Backup dati/volumi (se stateful: `stacks/<stack>/backup.yml`; `git revert` non ripristina migrazioni DB/volumi):

## Risultati grezzi dei check deterministici

<details>
<summary><code>yamllint . && ansible-lint && ansible-playbook --syntax-check</code></summary>

```text
<incollare output>
```

</details>

<details>
<summary><code>playbooks/validate.yml</code> / <code>tools/validate_repo.py all</code></summary>

```text
<incollare output>
```

</details>

<details>
<summary><code>git diff --stat</code> e altri check (Gitea validate, segreti)</summary>

```text
<incollare output>
```

</details>

## Note Tier 3 / Pending human approval

<!-- Comandi proposti, motivazione, rischio. Nessuna esecuzione da parte dell'agente. -->

## Checklist

- [ ] Nessun segreto, chiave o IP/dominio reale (solo segnaposto RFC; segreti in Ansible Vault/CI)
- [ ] Modifiche agente limitate a `stacks/` (path protetti: `.gitea/`, `roles/`, `playbooks/`, `inventory/`, `ansible.cfg`, `requirements.yml`, `tools/`, `filter_plugins/`, governance/policy)
- [ ] Stato dei check derivato solo dagli output deterministici (no self-grading)
