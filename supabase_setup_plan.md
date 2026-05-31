# Supabase PostgreSQL Setup Plan

Current target: replace the torn-down AWS RDS database with Supabase Postgres.

## Current Status

Done:
- Created Supabase project `n8n-business-db`.
- Project ref: `<SUPABASE_PROJECT_REF>`.
- Ran the business DB schema in Supabase SQL Editor.
- Confirmed `n8n_clean_user` and `n8n_vector_user` can connect through Supabase Session Pooler.
- Created n8n Postgres credentials:
  - `Supabase Postgres - Clean CRM`
  - `Supabase Postgres - Vector Search`
- Credential correction made after first test:
  - Supabase pooler caused `self-signed certificate in certificate chain`.
  - In both n8n Postgres credentials, keep `SSL: required` and enable `Allow Unauthorized Certs`.
  - This keeps the connection encrypted but disables strict certificate-chain validation.
- Updated existing workflows to use the Supabase vector credential:
  - `PGVector Document Chat`
  - `Google Drive to PGVector Ingest`
- Verified both workflows have all required credentials set.
- `PGVector Document Chat` now runs, but returned: `The vector knowledge base does not currently contain relevant indexed content for the question.`
- Confirmed Supabase vector tables are empty: `ai.documents = 0`, `ai.document_chunks = 0`, `ai.document_embeddings = 0`.
- Pulled HubSpot CRM data through authenticated HubSpot CLI:
  - contacts: 337
  - companies: 311
  - deals: 4
  - contact-company links: 330
  - contact-deal links: 4
- Updated Supabase `core.*` schema for HubSpot fields, JSONB raw properties, and association bridge tables.
- Loaded HubSpot CRM data into Supabase:
  - `core.customers`: 311 HubSpot companies
  - `core.contacts`: 337 HubSpot contacts
  - `core.deals`: 4 HubSpot deals
  - `core.contact_company_links`: 330
  - `core.contact_deal_links`: 4
- Added `CRM Postgres Lookup Tool` to `PGVector Document Chat`.
- Validated `PGVector Document Chat`: valid structure, all credentials set, no blocking issues.
- Created one-file CRM classifier test CSV:
  - `aws_postgres_setup/hubspot_export/hubspot_crm_mixed_test.csv`
  - 986 rows: companies, contacts, deals, contact-company links, contact-deal links.
- Cleared loaded CRM data from Supabase so the CSV ingest can prove the classifier path:
  - `core.customers`: 0
  - `core.contacts`: 0
  - `core.deals`: 0
  - `core.contact_company_links`: 0
  - `core.contact_deal_links`: 0
- Updated `Google Drive to PGVector Ingest` with classifier/router:
  - CSV/spreadsheet files route to `Extract CRM CSV` -> `Load CRM Row to Core`.
  - Non-CSV documents route to existing PGVector path.
  - Workflow validation passes and all credentials are set.
- Runtime fix applied:
  - `Classify File` Switch output must use a single n8n expression, not a JavaScript block with `const`/`return`.
  - `Default Data Loader` now explicitly sets `loader: auto` and `binaryDataKey: data`.
- Runtime fix applied:
  - `Load CRM Row to Core` no longer passes CSV `raw_payload` JSON as a Postgres query parameter.
  - n8n splits Postgres query parameters by comma, so JSON strings with commas caused `invalid input syntax for type json`.
  - A second runtime error showed the same parameter path was still unsafe: `Variable $10 out of range. Parameters array length: 9`.
  - Final fix: added `Prepare CRM Row SQL` Code node between `Extract CRM CSV` and `Load CRM Row to Core`.
  - `Prepare CRM Row SQL` escapes each CSV row and emits one full SQL statement in `$json.sql`.
  - `Load CRM Row to Core` now executes `={{ $json.sql || 'select 1 where false;' }}` and no longer uses Postgres query replacements for CRM CSV rows.
  - Follow-up fix: `Prepare CRM Row SQL` now emits only the SQL for the current `record_type`, instead of every branch for every row.
  - Follow-up fix: removed the SQL regex numeric parser from the deal branch; numeric deal values are cleaned in the Code node before SQL is generated.
  - Follow-up permission fix: granted `insert, update` on `meta.data_types` to `n8n_clean_user` so the CRM ingest audit can upsert the import data type.
  - Restored `Default Data Loader` settings: `loader: auto`, `binaryDataKey: data`.
  - Latest Synta validation file: `aws_postgres_setup/google_drive_ingest_after_crm_sql_v2_validation.json`.
  - Latest validation result: valid, zero blocking errors.
  - Local rollback SQL test against Supabase passed for a sample company row using the clean credential.
- Runtime result from execution `1967`:
  - Google Drive search found 3 files: one CSV and two TXT files.
  - CSV path did load successfully into Supabase:
    - `core.customers`: 311
    - `core.contacts`: 337
    - `core.deals`: 4
    - `core.import_records`: 986
  - Only one TXT was indexed into `ai.n8n_vectors`:
    - `NeuraFlash_Agentforce_QA_Defense_voice_addendum.txt`: 27 chunks
  - Second TXT was found by Drive but did not complete indexing before the execution crashed.
- Workflow simplification applied:
  - Removed `Loop Over Items`.
  - New path is `Search Folder` -> `Download File` -> `Classify File`.
  - CSV/spreadsheet routing now uses filename extension only: `.csv`, `.xlsx`, `.xls`.
  - Latest no-loop validation file: `aws_postgres_setup/google_drive_ingest_no_loop_validation.json`.
  - Latest no-loop validation result: valid, zero blocking errors.
- Cleanup before duplicate-protection test:
  - Cleared current CRM ingest data from Supabase:
    - `core.customers`: 0
    - `core.contacts`: 0
    - `core.deals`: 0
    - `core.import_records`: 0
  - Cleared current vector ingest data from Supabase:
    - `ai.n8n_vectors`: 0
- Duplicate protection added:
  - CRM branch now checks `core.import_records` for the Google Drive `source_file_id` before parsing/loading the CSV.
  - Vector branch now checks `ai.n8n_vectors.metadata->>'source_id'` before sending a document to PGVector.
  - Both branches use this pattern:
    - file item goes to a Postgres count check
    - original file item and count result merge by position
    - route continues only when `existing_count = 0`
  - Duplicate branch output intentionally goes nowhere, so already-ingested files are skipped.
  - Latest duplicate-guard validation file: `aws_postgres_setup/google_drive_ingest_duplicate_guards_validation.json`.
  - Latest duplicate-guard validation result: valid, zero blocking errors.
- Runtime result from execution `1968`:
  - Drive search found 3 files and download handled 3 files.
  - CRM loaded successfully again:
    - `core.customers`: 311
    - `core.contacts`: 337
    - `core.deals`: 4
    - `core.import_records`: 986
  - Vector branch received 2 TXT files, but `Postgres PGVector Store` crashed with possible out-of-memory before writing chunks.
  - `ai.n8n_vectors`: 0 after the crash.
- Vector OOM mitigation applied:
  - Added `Loop Vector Files` after `Route New Vector File`.
  - Vector branch now batches documents one file at a time before `Postgres PGVector Store`.
  - Latest vector-loop validation file: `aws_postgres_setup/google_drive_ingest_vector_loop_validation.json`.
  - Latest vector-loop validation result: valid, zero blocking errors.
- Runtime result from execution `1969`:
  - Status: success.
  - Drive found/downloaded 3 files.
  - CRM data present:
    - `core.customers`: 311
    - `core.contacts`: 337
    - `core.deals`: 4
    - `core.import_records`: 986
  - Vector data present:
    - `ai.n8n_vectors`: 41 chunks
    - `NeuraFlash_Agentforce_QA_Defense_voice_addendum.txt`: 27 chunks
    - `NeuraFlash Research Report.txt`: 14 chunks
- Duplicate-protection test from execution `1970`:
  - Status: success.
  - Drive found/downloaded the same 3 files.
  - `Check CRM File Already Ingested` returned `existing_count = 986`.
  - `Check Vector File Already Ingested` returned `existing_count = 27` and `14`.
  - `Extract CRM CSV`, `Prepare CRM Row SQL`, `Load CRM Row to Core`, `Loop Vector Files`, and `Postgres PGVector Store` did not run.
  - Database counts stayed unchanged:
    - `core.customers`: 311
    - `core.contacts`: 337
    - `core.deals`: 4
    - `core.import_records`: 986
    - `ai.n8n_vectors`: 41
- Chat workflow diagnosis from execution `1971`:
  - User asked: `Can you find any contacts relating to neuroflash in the CRM?`
  - `CRM Postgres Lookup Tool` was called.
  - `AI Agent` returned `{ "output": "" }`.
  - Direct SQL showed the old CRM query missed this because the CRM has `NeuraFlash`/`neuraflash.com`, while the question used `neuroflash`.
  - Separate issue: even with no rows, the agent should have returned natural language instead of an empty string.
- Chat workflow fixes applied:
  - Strengthened `AI Agent` system message: it must always return a non-empty natural-language final answer.
  - Updated `CRM Postgres Lookup Tool` query:
    - tokenized fuzzy search
    - handles `neuroflash` vs `NeuraFlash`-style vowel differences
    - searches contacts through associated companies/domains
  - Added `Ensure Nonempty Chat Reply` after `AI Agent` as a final guard against empty chat responses.
  - Latest chat validation files:
    - `aws_postgres_setup/pgvector_document_chat_after_empty_output_patch_validation.json`
    - `aws_postgres_setup/pgvector_document_chat_after_nonempty_guard_validation.json`
  - Latest chat validation result: valid, zero blocking errors.
- Follow-up chat fix:
  - Execution `1972` showed `Ensure Nonempty Chat Reply` errored after about 61 seconds; it was removed.
  - Root cause for empty output was the OpenRouter model/tool handoff with `openai/gpt-5-nano`: the CRM tool returned data, but the agent produced an empty final answer.
  - Switched `OpenRouter Chat Model` to `openai/gpt-4o-mini`, same OpenRouter credential.
  - Execution `1973` succeeded for `find any contacts in the crm for NeuraFlash`.
  - Final answer included Sarah Kerschgens and the NeuraFlash customer record.
  - Latest validation file: `aws_postgres_setup/pgvector_document_chat_after_model_switch_validation.json`.

Next:
- Upload `hubspot_crm_mixed_test.csv` to the watched Google Drive folder.
- Add/upload a PDF test file to the same folder.
- Run/test `Google Drive to PGVector Ingest` so the same run loads CRM data and vectors document content.
  - Expected CSV path: `Search Folder` -> `Download File` -> `Classify File` -> `Extract CRM CSV` -> `Prepare CRM Row SQL` -> `Load CRM Row to Core`.
  - Expected document path: `Search Folder` -> `Download File` -> `Classify File` -> `Default Data Loader` -> `Postgres PGVector Store`.
- Re-test `PGVector Document Chat` after ingest for both CRM and PDF questions.
- Manually/browser-test `PGVector Document Chat` CRM questions because Synta chat-trigger execution returned `unauthorized`.

## What Stays The Same

- Database design:
  - `core`
  - `ai`
  - `meta`
- Main migration:
  - `setup_n8n_business_db.sql`
- n8n workflow concept:
  - clean structured data goes to `core`
  - vector/document data goes to `ai`
  - ingestion registry goes to `meta`

## What Changes

- Host, port, database, username, and password come from Supabase instead of AWS RDS.
- Secrets Manager is not required.
- n8n Postgres credentials should be recreated or updated as Supabase credentials.
- AWS-specific security group steps are removed.

## Required Supabase Info

From Supabase dashboard:

- Project database host
- Database name, usually `postgres`
- Port, usually `5432`
- Admin/database password
- SSL requirement, usually required
- Whether direct connection or session pooler should be used

For n8n Cloud, prefer Supabase's pooler/direct connection string recommended for external apps.

## Setup Order

1. Open Supabase project.
2. Enable the `vector` extension.
3. Create the n8n database roles using `create_supabase_n8n_roles_template.sql`.
4. Run `setup_n8n_business_db.sql`.
5. Grant `CREATE` on schema `ai` to `n8n_vector_user` so n8n's PGVector node can create `ai.n8n_vectors`.
6. Create two n8n Postgres credentials:
   - `Supabase Postgres - Clean CRM`
   - `Supabase Postgres - Vector Search`
7. Update workflows to use the Supabase credentials.
8. Test:
   - `select * from meta.data_types order by name;`
   - PGVector insert/retrieve against `ai.n8n_vectors`.

## n8n Credentials

Clean credential:

- Name: `Supabase Postgres - Clean CRM`
- Host: Supabase DB host
- Port: `5432`
- Database: usually `postgres`
- User: `n8n_clean_user`
- SSL: required
- Allow Unauthorized Certs: enabled

Vector credential:

- Name: `Supabase Postgres - Vector Search`
- Host: Supabase DB host
- Port: `5432`
- Database: usually `postgres`
- User: `n8n_vector_user`
- SSL: required
- Allow Unauthorized Certs: enabled

## Workflow Updates Needed

Existing workflows currently reference AWS credential IDs:

- `AWS RDS Postgres - Clean CRM`
- `AWS RDS Postgres - Vector Search`

Replace those with:

- `Supabase Postgres - Clean CRM`
- `Supabase Postgres - Vector Search`

Affected workflows:

- `PGVector Document Chat`
- `Google Drive to PGVector Ingest`

## Next Product Change

After Supabase works, update the ingest workflow with a classifier/router.

Status: initial classifier/router build complete in `Google Drive to PGVector Ingest`.

Goal: test mixed uploads in one run. Example: one PDF plus one Excel/CSV CRM sheet.

1. Every file first logs to `core.imports` and `core.import_records`.
2. Extract file metadata plus text/table content.
3. Classifier decides route:
   - structured business data: `core`
   - free text/document data: `ai`
   - mixed: both
   - unknown: raw import only
4. Vector path writes PDF/text/email content to `ai.n8n_vectors`.
5. Clean path writes normalized CRM rows to `core.customers`, `core.contacts`, or `core.deals`.
6. Extras stay in `core.import_records.raw_payload`.

Test target:
- Ingest one PDF and one Excel/CSV CRM file in the same run.
- Verify PDF content lands in vector search.
- Verify CRM rows land in `core.*`.
- Verify both files have import audit rows.
- Verify chat can answer document questions and CRM questions after the run.
