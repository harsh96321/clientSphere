-- ClientSphere core schema (multi-tenant). Writer of all business data: Express API.
-- Tenant isolation: every business row carries org_id; cross-table links use composite
-- (org_id, id) foreign keys so a row can never reference another tenant's record.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE EXTENSION IF NOT EXISTS citext;

CREATE TYPE crm_role AS ENUM ('sales_rep','sales_manager','marketing','support','admin');
CREATE TYPE lead_status AS ENUM ('new','working','qualified','disqualified','converted');
CREATE TYPE opp_status AS ENUM ('open','won','lost');
CREATE TYPE opp_member_role AS ENUM ('owner','collaborator','viewer');
CREATE TYPE activity_type AS ENUM ('call','email','meeting','note','task');
CREATE TYPE visibility AS ENUM ('private','team','org');
CREATE TYPE import_status AS ENUM ('uploaded','validating','ready','importing','completed','failed');
CREATE TYPE run_status AS ENUM ('queued','running','succeeded','failed','skipped');

CREATE TABLE organizations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE users (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES organizations(id),
  email citext NOT NULL,
  password_hash text NOT NULL,
  full_name text NOT NULL,
  role crm_role NOT NULL DEFAULT 'sales_rep',
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (org_id, email),
  UNIQUE (org_id, id)
);
CREATE TABLE refresh_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  token_hash text NOT NULL UNIQUE,
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE teams (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES organizations(id),
  name text NOT NULL,
  UNIQUE (org_id, name),
  UNIQUE (org_id, id)
);
CREATE TABLE team_members (
  org_id uuid NOT NULL,
  team_id uuid NOT NULL,
  user_id uuid NOT NULL,
  is_manager boolean NOT NULL DEFAULT false,
  PRIMARY KEY (team_id, user_id),
  FOREIGN KEY (org_id, team_id) REFERENCES teams(org_id, id) ON DELETE CASCADE,
  FOREIGN KEY (org_id, user_id) REFERENCES users(org_id, id) ON DELETE CASCADE
);

-- Companies and contacts. dedupe_key holds a normalized value (e.g. lower(email), domain).
CREATE TABLE companies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES organizations(id),
  owner_id uuid NOT NULL,
  team_id uuid,
  name text NOT NULL,
  domain citext,
  industry text,
  visibility visibility NOT NULL DEFAULT 'team',
  custom jsonb NOT NULL DEFAULT '{}',
  version integer NOT NULL DEFAULT 1,          -- optimistic concurrency
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (org_id, id),
  FOREIGN KEY (org_id, owner_id) REFERENCES users(org_id, id),
  FOREIGN KEY (org_id, team_id) REFERENCES teams(org_id, id)
);
CREATE UNIQUE INDEX companies_domain_uq ON companies (org_id, domain) WHERE domain IS NOT NULL;
CREATE INDEX ON companies (org_id, owner_id);

CREATE TABLE contacts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES organizations(id),
  owner_id uuid NOT NULL,
  team_id uuid,
  first_name text NOT NULL,
  last_name text NOT NULL,
  email citext,
  phone text,
  title text,
  visibility visibility NOT NULL DEFAULT 'team',
  custom jsonb NOT NULL DEFAULT '{}',
  version integer NOT NULL DEFAULT 1,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (org_id, id),
  FOREIGN KEY (org_id, owner_id) REFERENCES users(org_id, id),
  FOREIGN KEY (org_id, team_id) REFERENCES teams(org_id, id)
);
CREATE UNIQUE INDEX contacts_email_uq ON contacts (org_id, email) WHERE email IS NOT NULL;  -- dedup guard
CREATE INDEX ON contacts (org_id, owner_id);

-- Many-to-many: a contact may belong to several companies; at most one primary.
CREATE TABLE contact_companies (
  org_id uuid NOT NULL,
  contact_id uuid NOT NULL,
  company_id uuid NOT NULL,
  job_title text,
  is_primary boolean NOT NULL DEFAULT false,
  started_at date,
  ended_at date,
  PRIMARY KEY (contact_id, company_id),
  CHECK (ended_at IS NULL OR started_at IS NULL OR ended_at >= started_at),
  FOREIGN KEY (org_id, contact_id) REFERENCES contacts(org_id, id) ON DELETE CASCADE,
  FOREIGN KEY (org_id, company_id) REFERENCES companies(org_id, id) ON DELETE CASCADE
);
CREATE UNIQUE INDEX one_primary_company ON contact_companies (contact_id) WHERE is_primary;

CREATE TABLE leads (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES organizations(id),
  owner_id uuid NOT NULL,
  first_name text, last_name text NOT NULL,
  email citext, phone text, company_name text,
  source text,
  status lead_status NOT NULL DEFAULT 'new',
  score integer CHECK (score BETWEEN 0 AND 100),
  score_factors jsonb,                          -- explainable scoring
  converted_contact_id uuid,
  consent_marketing boolean NOT NULL DEFAULT false,
  consent_recorded_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (org_id, id),
  FOREIGN KEY (org_id, owner_id) REFERENCES users(org_id, id),
  FOREIGN KEY (org_id, converted_contact_id) REFERENCES contacts(org_id, id)
);
CREATE UNIQUE INDEX leads_email_uq ON leads (org_id, email) WHERE email IS NOT NULL AND status <> 'converted';

CREATE TABLE pipelines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES organizations(id),
  name text NOT NULL,
  UNIQUE (org_id, name),
  UNIQUE (org_id, id)
);
CREATE TABLE stages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL,
  pipeline_id uuid NOT NULL,
  name text NOT NULL,
  position integer NOT NULL,
  win_probability numeric(5,2) NOT NULL CHECK (win_probability BETWEEN 0 AND 100),
  is_won boolean NOT NULL DEFAULT false,
  is_lost boolean NOT NULL DEFAULT false,
  UNIQUE (pipeline_id, position) DEFERRABLE INITIALLY DEFERRED,
  UNIQUE (org_id, id),
  CHECK (NOT (is_won AND is_lost)),
  FOREIGN KEY (org_id, pipeline_id) REFERENCES pipelines(org_id, id) ON DELETE CASCADE
);
-- Allowed stage transitions (explicit state machine).
CREATE TABLE stage_transitions (
  from_stage_id uuid NOT NULL REFERENCES stages(id) ON DELETE CASCADE,
  to_stage_id uuid NOT NULL REFERENCES stages(id) ON DELETE CASCADE,
  PRIMARY KEY (from_stage_id, to_stage_id),
  CHECK (from_stage_id <> to_stage_id)
);

CREATE TABLE opportunities (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES organizations(id),
  owner_id uuid NOT NULL,
  company_id uuid NOT NULL,
  primary_contact_id uuid,
  pipeline_id uuid NOT NULL,
  stage_id uuid NOT NULL,
  name text NOT NULL,
  amount_cents bigint NOT NULL DEFAULT 0 CHECK (amount_cents >= 0),
  currency char(3) NOT NULL DEFAULT 'USD',
  expected_close date,
  status opp_status NOT NULL DEFAULT 'open',
  closed_at timestamptz,
  loss_reason text,
  version integer NOT NULL DEFAULT 1,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (org_id, id),
  CHECK ((status = 'open') = (closed_at IS NULL)),
  FOREIGN KEY (org_id, owner_id) REFERENCES users(org_id, id),
  FOREIGN KEY (org_id, company_id) REFERENCES companies(org_id, id),
  FOREIGN KEY (org_id, primary_contact_id) REFERENCES contacts(org_id, id),
  FOREIGN KEY (org_id, pipeline_id) REFERENCES pipelines(org_id, id),
  FOREIGN KEY (org_id, stage_id) REFERENCES stages(org_id, id)
);
CREATE INDEX ON opportunities (org_id, pipeline_id, stage_id) WHERE status = 'open';
CREATE INDEX ON opportunities (org_id, owner_id);
-- Several reps can collaborate; visibility to a rep derives from this table.
CREATE TABLE opportunity_team (
  org_id uuid NOT NULL,
  opportunity_id uuid NOT NULL,
  user_id uuid NOT NULL,
  member_role opp_member_role NOT NULL DEFAULT 'collaborator',
  PRIMARY KEY (opportunity_id, user_id),
  FOREIGN KEY (org_id, opportunity_id) REFERENCES opportunities(org_id, id) ON DELETE CASCADE,
  FOREIGN KEY (org_id, user_id) REFERENCES users(org_id, id)
);
CREATE UNIQUE INDEX one_opp_owner ON opportunity_team (opportunity_id) WHERE member_role = 'owner';
CREATE TABLE opportunity_contacts (
  org_id uuid NOT NULL,
  opportunity_id uuid NOT NULL,
  contact_id uuid NOT NULL,
  role text,
  PRIMARY KEY (opportunity_id, contact_id),
  FOREIGN KEY (org_id, opportunity_id) REFERENCES opportunities(org_id, id) ON DELETE CASCADE,
  FOREIGN KEY (org_id, contact_id) REFERENCES contacts(org_id, id) ON DELETE CASCADE
);

CREATE TABLE activities (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES organizations(id),
  type activity_type NOT NULL,
  subject text NOT NULL,
  body text,
  created_by uuid NOT NULL,
  assigned_to uuid,
  due_at timestamptz,
  completed_at timestamptz,
  contact_id uuid, company_id uuid, opportunity_id uuid, lead_id uuid,
  occurred_at timestamptz NOT NULL DEFAULT now(),
  external_id text,                              -- email/call provider id, for idempotency
  CHECK (num_nonnulls(contact_id, company_id, opportunity_id, lead_id) >= 1),
  FOREIGN KEY (org_id, created_by) REFERENCES users(org_id, id),
  FOREIGN KEY (org_id, assigned_to) REFERENCES users(org_id, id),
  FOREIGN KEY (org_id, contact_id) REFERENCES contacts(org_id, id),
  FOREIGN KEY (org_id, company_id) REFERENCES companies(org_id, id),
  FOREIGN KEY (org_id, opportunity_id) REFERENCES opportunities(org_id, id),
  FOREIGN KEY (org_id, lead_id) REFERENCES leads(org_id, id)
);
CREATE UNIQUE INDEX activities_external_uq ON activities (org_id, external_id) WHERE external_id IS NOT NULL;
CREATE INDEX ON activities (org_id, opportunity_id, occurred_at DESC);
CREATE INDEX ON activities (org_id, contact_id, occurred_at DESC);

CREATE TABLE custom_field_defs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES organizations(id),
  entity text NOT NULL CHECK (entity IN ('lead','contact','company','opportunity')),
  key text NOT NULL,
  label text NOT NULL,
  data_type text NOT NULL CHECK (data_type IN ('text','number','date','boolean','select')),
  restricted_to crm_role[] ,                      -- field-level restriction
  UNIQUE (org_id, entity, key)
);

-- Imports with row-level results and idempotent re-run.
CREATE TABLE import_jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES organizations(id),
  created_by uuid NOT NULL REFERENCES users(id),
  entity text NOT NULL,
  file_sha256 text NOT NULL,
  status import_status NOT NULL DEFAULT 'uploaded',
  total_rows integer, imported_rows integer, failed_rows integer,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (org_id, entity, file_sha256)            -- same file cannot import twice
);
CREATE TABLE import_rows (
  job_id uuid NOT NULL REFERENCES import_jobs(id) ON DELETE CASCADE,
  row_no integer NOT NULL,
  raw jsonb NOT NULL,
  dedupe_candidates uuid[] NOT NULL DEFAULT '{}',
  error text,
  created_entity_id uuid,
  PRIMARY KEY (job_id, row_no)
);

-- Automation: trigger, conditions, actions, with loop protection via depth + execution log.
CREATE TABLE automation_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES organizations(id),
  name text NOT NULL,
  trigger_event text NOT NULL,
  conditions jsonb NOT NULL DEFAULT '[]',
  actions jsonb NOT NULL,
  delay_seconds integer NOT NULL DEFAULT 0 CHECK (delay_seconds >= 0),
  max_chain_depth integer NOT NULL DEFAULT 3 CHECK (max_chain_depth BETWEEN 1 AND 10),
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE automation_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES organizations(id),
  rule_id uuid NOT NULL REFERENCES automation_rules(id) ON DELETE CASCADE,
  event_id text NOT NULL,                         -- source event, for dedupe
  chain_depth integer NOT NULL DEFAULT 0,
  status run_status NOT NULL DEFAULT 'queued',
  attempts integer NOT NULL DEFAULT 0,
  error text,
  run_at timestamptz NOT NULL DEFAULT now(),
  finished_at timestamptz,
  UNIQUE (rule_id, event_id)                      -- a rule fires once per event
);

CREATE TABLE integrations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES organizations(id),
  kind text NOT NULL CHECK (kind IN ('email','calendar','telephony','lead_capture')),
  status text NOT NULL DEFAULT 'disabled',
  config_ref text,                                -- secret-manager key, never the secret itself
  webhook_secret_hash text,
  UNIQUE (org_id, kind)
);
CREATE TABLE webhook_events (
  provider text NOT NULL,
  event_id text NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  processed_at timestamptz,
  PRIMARY KEY (provider, event_id)                -- duplicate delivery guard
);
CREATE TABLE idempotency_keys (
  scope text NOT NULL, key text NOT NULL, response jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (scope, key)
);
CREATE TABLE failed_jobs (
  id bigserial PRIMARY KEY, queue text NOT NULL, payload jsonb NOT NULL,
  error text NOT NULL, failed_at timestamptz NOT NULL DEFAULT now(), retried_at timestamptz
);

-- Audit of changes AND reads of sensitive data.
CREATE TABLE audit_log (
  id bigserial PRIMARY KEY,
  org_id uuid NOT NULL,
  actor_id uuid,
  action text NOT NULL,                           -- create|update|delete|read_sensitive|export
  entity text NOT NULL,
  entity_id uuid,
  before jsonb, after jsonb,
  request_id text,
  at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ON audit_log (org_id, entity, entity_id);

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'intelligence_ro') THEN
    CREATE ROLE intelligence_ro NOLOGIN;
  END IF;
END $$;
GRANT SELECT ON leads, opportunities, stages, pipelines, activities TO intelligence_ro;
COMMIT;
