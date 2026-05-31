# n8n Business PostgreSQL Setup

## Current Direction

AWS RDS was torn down in a separate workstream because the experiment was costing about `$0.60/day`.

New target: Supabase Postgres.

Keep the same logical design:

- `core`: clean CRM/business data
- `ai`: documents, chunks, embeddings, vector search
- `meta`: data type registry and ingestion metadata

Next implementation work should create Supabase-backed n8n credentials, run the same schema migration against Supabase, then update workflows to use Supabase credentials instead of AWS credentials.

Supabase setup files:

- `supabase_setup_plan.md`
- `create_supabase_n8n_roles_template.sql`

## AWS RDS

- DB identifier: `n8n-business-db`
- Database: `n8n_business`
- Host: `<RDS_ENDPOINT>`
- Port: `5432`
- SSL mode: `require`
- Engine: PostgreSQL `18.3`
- pgvector: enabled
- Instance class: `db.t4g.micro`
- Storage: `20 GB gp3`, encrypted, autoscaling to `100 GB`
- Backups: `1 day` retention due current AWS free-tier account restriction
- Public access: enabled
- Deletion protection: enabled

## Security Group

- Security group: `sg-05695e6d4f04d4f7c`
- Inbound PostgreSQL access is limited to:
  - Current admin laptop IP
  - n8n Cloud outbound ranges listed at <https://docs.n8n.io/manage-cloud/cloud-ip/>

Note: n8n says Cloud IP addresses can change without warning. Re-check that doc if n8n connection starts timing out.

## Secrets Manager

- Master RDS secret:
  - `arn:aws:secretsmanager:us-east-1:<AWS_ACCOUNT_ID>:secret:rds!db-00b2674d-dee9-40b2-a57b-0cc454aa8d83-5zzrkW`
- Clean user secret:
  - `arn:aws:secretsmanager:us-east-1:<AWS_ACCOUNT_ID>:secret:n8n/business-db/n8n_clean_user-4KMXla`
- Vector user secret:
  - `arn:aws:secretsmanager:us-east-1:<AWS_ACCOUNT_ID>:secret:n8n/business-db/n8n_vector_user-A19TgZ`
- Admin migration user secret:
  - `arn:aws:secretsmanager:us-east-1:<AWS_ACCOUNT_ID>:secret:n8n/business-db/n8n_admin_user-4Wi2ok`

## n8n Credentials

Create two n8n Postgres credentials.

Clean CRM credential:

- Name: `AWS RDS Postgres - Clean CRM`
- Host: `<RDS_ENDPOINT>`
- Port: `5432`
- Database: `n8n_business`
- User: `n8n_clean_user`
- Password: value from Secrets Manager secret `n8n/business-db/n8n_clean_user`
- SSL: enabled/required

Vector credential:

- Name: `AWS RDS Postgres - Vector Search`
- Host: `<RDS_ENDPOINT>`
- Port: `5432`
- Database: `n8n_business`
- User: `n8n_vector_user`
- Password: value from Secrets Manager secret `n8n/business-db/n8n_vector_user`
- SSL: enabled/required

## Schemas

- `core`: clean CRM and business data
- `ai`: documents, chunks, embeddings, vector search
- `meta`: data type registry and ingestion metadata

## Example Clean CRM Queries

Insert customer:

```sql
insert into core.customers (
  company_name,
  contact_name,
  email,
  phone,
  source,
  notes,
  status
)
values ($1, $2, $3, $4, $5, $6, 'lead')
returning *;
```

Find customer by email:

```sql
select *
from core.customers
where email = $1
limit 1;
```

Insert import record:

```sql
insert into core.import_records (
  data_type_id,
  external_id,
  raw_payload
)
select id, $1, $2::jsonb
from meta.data_types
where name = $3
returning *;
```

Get recent interactions:

```sql
select *
from core.interactions
where customer_id = $1
order by occurred_at desc
limit 20;
```

## PGVector Notes

- Document table: `ai.documents`
- Chunk table: `ai.document_chunks`
- Embedding table: `ai.document_embeddings`
- Embedding column: `ai.document_embeddings.embedding`
- Expected dimension: `1536`
- Default model label: `text-embedding-3-small`
- Vector index: HNSW cosine index on `ai.document_embeddings.embedding`

Use the clean credential for CRM, reporting, imports, customers, contacts, deals, and interactions.
Use the vector credential for document ingestion, chunks, embeddings, semantic search, and RAG workflows.

### n8n Credential IDs (for workflow editing)

- `AWS RDS Postgres - Clean CRM` → ID: `OBM20rVaYFY0KxOj`
- `AWS RDS Postgres - Vector Search` → ID: `vZ25Dnwjji6s0dHC`
- `Google Drive account` → ID: `GNFxj6gAoBy6qLQL`
- `OpenRouter account` → ID: `g1c2oe8mRkJGr8XC`
- `OpenAi account` → ID: `XQHh46Ai3VrafkCB`

## Architecture Decisions

### Ingest Routing Logic

Files are routed by extension:
- **Excel (.xlsx, .xls) and CSV** → CRM path (Postgres node with Clean CRM credential, inserts into `core.*` tables)
- **Everything else** (PDF, DOCX, TXT, etc.) → Vector path (PGVector node with Vector Search credential, inserts into `ai.*` tables)

Routing uses an IF node after the Download File step checking `$json.mimeType` for spreadsheet MIME types.

### CRM Path — AI Classification + Extraction

An AI classification node (OpenRouter) reads Excel/CSV files and:
1. Maps incoming headers to target `core.*` table columns (e.g., `"Company"` → `company_name`)
2. Inserts structured data into the appropriate `core.*` table via a Postgres node
3. Any unmapped/extra fields go into `core.import_records.raw_payload` (jsonb) — data is preserved and queryable, never lost

The AI node's system prompt defines the allowed target columns. To add a new column:
1. Run `ALTER TABLE core.<table> ADD COLUMN <col> <type>` using `db_admin` (master RDS user)
2. Update the AI node's system prompt via Synta MCP to include the new column in its allowed mapping list

### Schema Evolution

ALTER TABLE is done via the `db_admin` master user, accessed through:
```
AWS CLI → Secrets Manager (master RDS secret) → psql → ALTER TABLE
```
Verified: `db_admin` can ALTER, `n8n_clean_user` cannot (INSERT/SELECT/UPDATE/DELETE only).
psql is installed at `C:\Program Files\PostgreSQL\18\bin\psql.exe`.

**Typical workflow for promoting a raw_payload field to a typed column:**
1. Query `raw_payload` to find recurring unmapped fields: `SELECT raw_payload->>'fax', count(*) FROM core.import_records WHERE raw_payload ? 'fax' GROUP BY 1;`
2. Decide to promote (e.g., `fax`)
3. Run: `ALTER TABLE core.customers ADD COLUMN fax text;`
4. Update AI classification node prompt via Synta MCP to map `fax` headers to the new column
5. Future files with `fax` columns land in the typed column, not raw_payload

### Loop Architecture

Both the CRM and Vector branches feed back into the same Split In Batches (Loop Over Items) node. Single shared loop — simpler topology, one loop to manage.

### Deploy Approach

Step-by-step: add one node or connection, run `n8n_validate_workflow`, verify, then proceed. Not a full batch deploy.

### Known Model Drift

Doc says chat workflow uses `openai/gpt-5-mini`. Actual workflow uses `openai/gpt-5-nano`. Update doc when the model is confirmed/corrected.

## Current Status

What worked:

- AWS RDS PostgreSQL is live and reachable from n8n Cloud.
- Both n8n Postgres credentials work:
  - `AWS RDS Postgres - Clean CRM`
  - `AWS RDS Postgres - Vector Search`
- A working PGVector insert test was completed earlier against `ai.n8n_vectors`.
- The chat workflow now exists and was updated to use OpenRouter:
  - Workflow: `PGVector Document Chat`
  - Workflow ID: `ypPJgYVI9r2g0NWs`
  - Model node: `OpenRouter Chat Model`
  - Credential: `OpenRouter account`
- The user has now successfully tested the document chat in the UI.

What did not work yet:

- The Google Drive ingest workflow has not successfully ingested files from the target folder yet.
- Current ingest workflow:
  - Workflow: `Google Drive to PGVector Ingest`
  - Workflow ID: `mOR7Gb8WN3L4Jbl9`
  - Target folder: `1FBEPM2hJgWJfLYnyMHWuY5NNIBKEf9P_`
- The last successful run only reached `Search Folder` and did not continue into file download/chunking/vector insert.
- Most likely causes:
  - the Google Drive credential in n8n cannot see that folder
  - the folder search configuration still needs adjustment
  - the folder may not contain a supported file visible to that credential

Where we left off:

- Document chat is usable enough to test further from the n8n UI.
- Google Drive ingestion is the next unresolved blocker.
- Once ingestion works, the document chat can answer against real Drive content instead of only whatever is already present in `ai.n8n_vectors`.

## Active Workflows

- `PGVector Document Chat`
  - ID: `ypPJgYVI9r2g0NWs`
  - Purpose: query indexed vector content through an AI agent
  - Current model: OpenRouter `openai/gpt-5-mini`

- `Google Drive to PGVector Ingest`
  - ID: `mOR7Gb8WN3L4Jbl9`
  - Purpose: search a Drive folder, download files, split text, embed, insert into `ai.n8n_vectors`

## Next Likely Workflows

1. Create Supabase database roles and run the migration.
2. Create n8n Supabase credentials: `Supabase Postgres - Clean CRM` and `Supabase Postgres - Vector Search`.
3. Update existing workflows from AWS credentials to Supabase credentials.
4. Add IF routing node to ingest workflow: Excel/CSV to CRM path, everything else to Vector path.
5. Add AI classification node for Excel/CSV: maps headers to `core.*` columns, extra fields to `raw_payload`.
6. Add Postgres node with Clean CRM credential for CRM path inserts.
7. Fix Google Drive folder access for target folder `1FBEPM2hJgWJfLYnyMHWuY5NNIBKEf9P_`.
8. Re-run ingest and verify rows land in both `core.*` and `ai.*` tables.
9. Re-test `PGVector Document Chat` with real Drive-backed content.
10. Optional next workflow: Gmail ingest into the same vector store.
