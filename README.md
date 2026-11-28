# ClientSphere (foundation step)

Multi-tenant CRM: Next.js + Express + FastAPI + PostgreSQL + Redis.

| Piece | State |
|---|---|
| PostgreSQL schema + migration (`db/migrations/001_init.sql`) | written, **not yet run** |
| Docker Compose (postgres, redis, migrate) | written, **not yet run** |
| Express API, FastAPI intelligence service, Next.js web, tests, CI | not started |

## Run
```
cp .env.example .env     # set a real password
docker compose up migrate
docker compose exec postgres psql -U clientsphere -c '\dt'
```

## Ownership
- Express API owns and writes all business data.
- FastAPI reads via `intelligence_ro` (read-only, no PII tables such as contacts).
- Redis is cache and BullMQ only.

## Integrity decisions (capstone: contact-company M2M and team visibility)
- `contact_companies` is a join table with a partial unique index allowing one primary company per contact.
- Composite `(org_id, id)` foreign keys make cross-tenant references impossible at the database level.
- `opportunity_team` plus a unique owner index models collaboration; visibility derives from owner, team membership, opportunity_team and the record's `visibility` value.
- Unique indexes on contact email, company domain, import file hash, rule+event and webhook event IDs guard against duplicates and retries.
- `version` columns support optimistic concurrency for concurrent edits.
- `audit_log` records changes and sensitive reads.
