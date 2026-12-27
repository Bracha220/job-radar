# Job Radar

An autonomous, multi-agent job-matching assistant: it collects jobs, ranks them against your profile,
drafts tailored application materials, and waits for your approval before anything is sent.

## Structure
- `db/init/` - Postgres + pgvector schema (runs automatically on first start)
- `api/` - Node + Express API and agent worker (TypeScript)
- `web/` - Angular dashboard
- `scripts/` - one-off scripts (e.g. embedding model evaluation)
- `docs/` - design notes

## Run the infrastructure
1. Copy `.env.example` to `.env` and set `POSTGRES_PASSWORD` and `N8N_ENCRYPTION_KEY`.
2. Start everything:  `docker compose up -d`
3. Check the containers:  `docker compose ps`
4. Check the tables:  `docker compose exec postgres psql -U jobradar -d jobradar -c "\dt"`
5. n8n runs at http://localhost:5678

The schema runs only when the database volume is first created. To reset the database and re-run it:
`docker compose down -v` and then `docker compose up -d` (this deletes all data).
