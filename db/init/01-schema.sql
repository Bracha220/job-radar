-- Job Radar: Postgres + pgvector schema
-- Jobs are shared across users; each user's progress on a job lives in user_jobs.
-- Embedding dimension (1024) must match the embedding model you choose; change it in one place if needed.

CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ---------- Enums ----------
CREATE TYPE work_mode     AS ENUM ('remote', 'hybrid', 'onsite');
CREATE TYPE apply_channel AS ENUM ('email', 'form', 'other');
CREATE TYPE source_kind   AS ENUM ('greenhouse', 'lever', 'rss', 'email_alert', 'manual');
CREATE TYPE chunk_kind    AS ENUM ('experience', 'project', 'skill', 'achievement');
CREATE TYPE job_status    AS ENUM (
  'new',               -- ingested, not yet evaluated for this user
  'filtered_out',      -- rejected by hard filters (no LLM used)
  'queued',            -- passed filters, waiting for the batch gate
  'analyzing',         -- agent is working on it
  'scored',            -- analysed, below or above the score threshold
  'drafting',          -- writer / critic loop in progress
  'pending_approval',  -- ready for the user to review
  'approved',
  'sent',
  'rejected',          -- user rejected it
  'failed'
);
CREATE TYPE application_status AS ENUM ('draft', 'approved', 'sent');
CREATE TYPE send_method        AS ENUM ('gmail_draft', 'gmail_send', 'manual');
CREATE TYPE run_trigger        AS ENUM ('manual', 'schedule', 'refill');
CREATE TYPE run_status         AS ENUM ('running', 'succeeded', 'failed');

-- ---------- Users and profile ----------
CREATE TABLE users (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email         text NOT NULL UNIQUE,
  password_hash text NOT NULL,
  name          text,
  created_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE profiles (
  user_id    uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  cv_text    text,
  summary    text,
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- The user's CV split into retrievable pieces (RAG source for the writer agent)
CREATE TABLE profile_chunks (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  kind       chunk_kind NOT NULL,
  content    text NOT NULL,
  embedding  vector(1024),
  embedding_model text,            -- which model produced the vector; vectors from different models are not comparable
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX profile_chunks_user_idx ON profile_chunks (user_id);
CREATE INDEX profile_chunks_embedding_idx
  ON profile_chunks USING hnsw (embedding vector_cosine_ops);

-- ---------- Search preferences and run controls ----------
CREATE TABLE preferences (
  user_id            uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  roles              text[] NOT NULL DEFAULT '{}',
  seniority          text[] NOT NULL DEFAULT '{}',
  work_modes         work_mode[] NOT NULL DEFAULT '{}',
  city               text,
  radius_km          int,
  must_have_tech     text[] NOT NULL DEFAULT '{}',
  nice_to_have_tech  text[] NOT NULL DEFAULT '{}',
  avoid_tech         text[] NOT NULL DEFAULT '{}',
  exclude_keywords   text[] NOT NULL DEFAULT '{}',
  exclude_companies  text[] NOT NULL DEFAULT '{}',
  job_languages      text[] NOT NULL DEFAULT '{he,en}',
  letter_language    text   NOT NULL DEFAULT 'he',
  min_match_score    int    NOT NULL DEFAULT 70 CHECK (min_match_score BETWEEN 0 AND 100),
  -- batch controls
  batch_size         int    NOT NULL DEFAULT 5  CHECK (batch_size BETWEEN 1 AND 50),
  run_every_minutes  int,                         -- NULL = manual runs only
  daily_cap          int    NOT NULL DEFAULT 20 CHECK (daily_cap >= 0),
  refill_threshold   int    NOT NULL DEFAULT 3,   -- start next batch when pending approvals drop below this
  notify_channel     text,                        -- e.g. 'email', 'telegram'
  updated_at         timestamptz NOT NULL DEFAULT now()
);

-- ---------- Sources ----------
CREATE TABLE sources (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kind       source_kind NOT NULL,
  name       text NOT NULL,
  config     jsonb NOT NULL DEFAULT '{}',
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE user_sources (
  user_id   uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  source_id uuid NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
  enabled   boolean NOT NULL DEFAULT true,
  PRIMARY KEY (user_id, source_id)
);

-- ---------- Jobs (shared) ----------
CREATE TABLE jobs (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  source_id     uuid NOT NULL REFERENCES sources(id),
  external_id   text NOT NULL,
  title         text NOT NULL,
  company       text,                 -- hiring company, or the manpower agency
  agency        text,                 -- manpower agency name when relevant
  location      text,
  work_mode     work_mode,            -- may be NULL until detected
  description   text NOT NULL,
  url           text,
  apply_channel apply_channel NOT NULL DEFAULT 'other',
  apply_email   text,                 -- only if explicitly stated in the posting
  posted_at     timestamptz,
  fetched_at    timestamptz NOT NULL DEFAULT now(),
  embedding     vector(1024),
  embedding_model text,             -- see profile_chunks.embedding_model
  duplicate_of  uuid REFERENCES jobs(id),   -- same role posted by several agencies
  UNIQUE (source_id, external_id)
);
CREATE INDEX jobs_embedding_idx ON jobs USING hnsw (embedding vector_cosine_ops);
CREATE INDEX jobs_duplicate_idx ON jobs (duplicate_of);

-- ---------- Per-user job state (the queue) ----------
CREATE TABLE user_jobs (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id       uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  job_id        uuid NOT NULL REFERENCES jobs(id) ON DELETE CASCADE,
  status        job_status NOT NULL DEFAULT 'new',
  filtered_reason text,
  pre_score     real,                 -- cheap embedding similarity, used to order the queue
  match_score   int CHECK (match_score BETWEEN 0 AND 100),
  analysis      jsonb,                -- strengths, gaps, requirements check, reasoning
  queued_at     timestamptz,
  processed_at  timestamptz,
  error         text,
  UNIQUE (user_id, job_id)
);
-- Batch gate query: next N queued jobs for a user, best pre_score first
CREATE INDEX user_jobs_queue_idx ON user_jobs (user_id, status, pre_score DESC);

-- ---------- Applications (drafts, approvals, sending) ----------
CREATE TABLE applications (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_job_id      uuid NOT NULL UNIQUE REFERENCES user_jobs(id) ON DELETE CASCADE,  -- UNIQUE = no double apply
  tailored_cv      text,
  cover_letter     text,
  critic_notes     jsonb,
  revision_count   int NOT NULL DEFAULT 0,
  status           application_status NOT NULL DEFAULT 'draft',
  sent_via         send_method,
  gmail_message_id text,
  approved_at      timestamptz,
  sent_at          timestamptz
);

-- ---------- Runs (observability and cost) ----------
CREATE TABLE runs (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id         uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  trigger         run_trigger NOT NULL,
  status          run_status NOT NULL DEFAULT 'running',
  started_at      timestamptz NOT NULL DEFAULT now(),
  finished_at     timestamptz,
  batch_size      int NOT NULL,
  jobs_processed  int NOT NULL DEFAULT 0,
  input_tokens    bigint NOT NULL DEFAULT 0,
  output_tokens   bigint NOT NULL DEFAULT 0,
  est_cost_usd    numeric(10,4) NOT NULL DEFAULT 0,
  error           text
);
CREATE INDEX runs_user_started_idx ON runs (user_id, started_at DESC);
