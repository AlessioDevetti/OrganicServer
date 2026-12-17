## Descrizione

<!-- Sintesi della proposta (agente su branch ai/* o operatore). Nessun segreto. -->

## Tier coinvolti

- [ ] Tier 1 — sola lettura / nessuna modifica applicativa
- [ ] Tier 2 — proposta di modifica a `stacks/*` (deploy solo dopo merge su `main`)
- [ ] Tier 3 — richiede intervento umano (descrivere in "Note Tier 3 / Pending human approval")

## Stato rete

- [ ] `ipv6-only` (default `network-policy.yml`, nessun IPv4/NAT)
- [ ] `dual-stack` — eccezione approvata su `main`: `service=<nome>`, `scope=<egress-only|ingress-and-egress>`, `review_after=<YYYY-MM-DD>`
- [ ] Modifica alla policy `network-policy.yml` (solo operatore umano; richiede CODEOWNERS)

Se un servizio richiede IPv4 senza eccezione approvata, **non** aggiungere binding IPv4: descrivere qui l'alternativa proposta (IPv6, NAT64/DNS64, richiesta eccezione `egress-only`).

## Servizi impattati / da riavviare

| Stack | Servizio | Modifica | Riavvio necessario | Note |
| :--- | :--- | :--- | :--- | :--- |
| `<stack>` | `<service>` | `<immagine/config>` | sì/no | |

## Piano di rollback

- Commit/configurazione sana: `<sha o riferimento>`
- Comandi/procedura di rollback:
- Backup dati/volumi (se stateful; `git revert` non ripristina migrazioni DB/volumi):

## Risultati grezzi dei check deterministici

<details>
<summary><code>scripts/validate-static.sh</code></summary>

```text
<incollare output>
```

</details>

<details>
<summary><code>scripts/check-network-policy.sh --base main --head HEAD</code></summary>

```text
<incollare output>
```

</details>

<details>
<summary><code>scripts/check-protected-paths.sh --base main --head HEAD --head-branch ...</code></summary>

```text
<incollare output>
```

</details>

<details>
<summary><code>git diff --stat</code> e altri check (gitleaks, CI)</summary>

```text
<incollare output>
```

</details>

## Note Tier 3 / Pending human approval

<!-- Comandi proposti, motivazione, rischio. Nessuna esecuzione da parte dell'agente. -->

## Checklist

- [ ] Nessun segreto, chiave o IP/dominio reale (solo segnaposto RFC)
- [ ] Modifiche limitate al perimetro consentito (`stacks/` per branch `ai/*`; onboarding: solo draft ammessi)
- [ ] Stato dei check derivato solo dagli output deterministici (no self-grading)
