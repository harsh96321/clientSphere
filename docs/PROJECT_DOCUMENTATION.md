# ClientSphere: Project Documentation (v0.1, foundation)

Status legend: ✅ built · 🟡 designed · ⬜ not started. Nothing has been executed against a live database yet.

## 1. Overview
CRM for leads, contacts, companies, opportunities, pipelines, activities, imports, deduplication, automation, forecasting and integrations, with manager forecasting and auditability.
Capstone rule: a contact can belong to many companies, several reps can collaborate on an opportunity, relationship integrity must hold, and team visibility rules must be enforced.

## 2. Roles
Sales rep, sales manager, marketing user, support user, CRM administrator (`crm_role`), scoped per organization and team.

## 3. Architecture
| Service | Technology | Responsibility | State |
|---|---|---|---|
| web | Next.js, TypeScript | UI, Kanban, import wizard, dashboards | ⬜ |
| api | Express | Business API; sole writer | ⬜ |
| intelligence | FastAPI | Lead scoring, dedupe candidates, conversion, velocity, forecast | ⬜ |
| worker | BullMQ | Automation runs, delayed follow-ups, imports | ⬜ |
| postgres | PostgreSQL 16 | System of record | ✅ schema |
| redis | Redis 7 | Cache and queue | ✅ compose |

```mermaid
flowchart LR
  Browser --> Web[Next.js] -->|REST /api/v1| API[Express]
  API --> PG[(PostgreSQL)]
  API --> Redis[(Redis)]
  Worker[BullMQ worker] --> Redis
  Worker --> PG
  API -->|scoring, dedupe, forecast| PY[FastAPI]
  PY -->|read-only role| PG
  Ext[Email, calendar, telephony sandboxes] -->|signed webhooks| API
```

## 4. Data model (✅)
```mermaid
erDiagram
  organizations ||--o{ users : has
  organizations ||--o{ teams : has
  teams ||--o{ team_members : has
  companies ||--o{ contact_companies : links
  contacts ||--o{ contact_companies : links
  pipelines ||--o{ stages : has
  companies ||--o{ opportunities : has
  opportunities ||--o{ opportunity_team : collaborates
  opportunities ||--o{ opportunity_contacts : involves
  contacts ||--o{ opportunity_contacts : involved_in
  opportunities ||--o{ activities : logs
  leads ||--o{ activities : logs
  import_jobs ||--o{ import_rows : contains
  automation_rules ||--o{ automation_runs : executes
```

| Rule | Mechanism |
|---|---|
| No cross-tenant references | Composite `(org_id, id)` foreign keys |
| One primary company per contact | Partial unique index |
| One owner per opportunity | Partial unique index on `opportunity_team` |
| Duplicate contacts, companies, leads | Unique indexes on normalized email and domain |
| Same CSV imported twice | Unique `(org, entity, file_sha256)` |
| Automation fires once per event | Unique `(rule_id, event_id)`; `chain_depth` capped by `max_chain_depth` |
| Duplicate webhook delivery | Primary key `(provider, event_id)` |
| Valid pipeline moves | `stage_transitions` table |
| Open/closed consistency | `CHECK ((status='open') = (closed_at IS NULL))` |
| Concurrent edits | `version` column, optimistic locking |
| Traceability | `audit_log` for writes and sensitive reads |

## 5. Access control (🟡)
Visibility of a record to a user: they own it, or they are a collaborator in `opportunity_team`, or its `visibility` is `team` and they share a team, or `org`, or they are a manager of the owner's team, or an admin. Field-level restrictions use `custom_field_defs.restricted_to`. All checks run on the server; sensitive reads are audited.

## 6. Planned API (`/api/v1`) 🟡
Auth; leads (CRUD, convert); contacts and companies (CRUD, link/unlink); opportunities (CRUD, move stage, team); activities and tasks; pipelines and stages; imports (upload, preview, commit); automation rules and runs; webhooks (`/webhooks/:provider`, signature verified, idempotent); forecast and dashboards; `/healthz`, `/readyz`, `/metrics`. Consistent errors, pagination, request IDs, `Idempotency-Key` on POSTs.

## 7. Automation engine (🟡)
Triggers on domain events, evaluates JSON conditions, runs actions, supports delayed follow-ups, bounded retries with execution history, and prevents loops through `chain_depth`, `max_chain_depth` and per-event uniqueness. Failures go to `failed_jobs` with a controlled retry.

## 8. Setup
```
cp .env.example .env
docker compose up migrate
```

## 9. Assessment tracker
| # | Assessment | Status |
|---|---|---|
| 01 | CRM frontend | ⬜ |
| 02 | Backend APIs | ⬜ |
| 03 | Relational model | 🟡 written, unverified |
| 04 | Access control | 🟡 designed |
| 05 | Python lead processing | ⬜ |
| 06 | FastAPI sales intelligence | ⬜ |
| 07 | Workflow automation | 🟡 schema only |
| 08 | External integrations | ⬜ |
| 09 | Docker stack | 🟡 database, Redis, migrations |
| 10 | Git collaboration | ⬜ |
| 11 | CI/CD | ⬜ |
| 12 | Test strategy | ⬜ |
| 13 | API documentation | ⬜ |
| 14 | Production deployment | ⬜ |
| 15 | Incident simulation | ⬜ |

## 10. Known limitations
- Migration and Compose file not yet run. No application code, tests, CI or deployment.
- Deployment, HTTPS, CI evidence and demos must be produced in your own environment.
- Integrations will be sandbox or mock and must be labelled so. Synthetic data only.
