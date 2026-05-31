# 🗄️ CRM + RAG Data Warehouse

**A PostgreSQL data warehouse and n8n ingestion pipeline that turns scattered business files into both a clean, queryable CRM and a semantic search index, feeding a single RAG chatbot that answers questions across structured records and documents.**

Built on Postgres + `pgvector` with n8n orchestration. Drop a file in Google Drive; the pipeline classifies it, routes CSVs/spreadsheets into a normalized CRM schema and documents into a vector store, and makes all of it conversationally queryable.

---

## The problem this solves

- Account data lived in disconnected places (CRM exports, spreadsheets, loose documents) with nothing tying them together.
- Teams spent more time looking information up than acting on it, because basic context had to be reassembled by hand.
- Self-serve knowledge bases decayed the moment documentation fell behind reality, and once the docs were wrong, people stopped trusting them.
- This warehouse gives structured CRM data and unstructured documents one place to land, stay current, and become answerable in plain language.
- It is the data layer behind the patterns that cut support volume and unified fragmented pipelines into a single trustworthy model.

---

## What it does

- **One inbox, two paths.** A classifier routes each Google Drive file: CSV/Excel into structured CRM tables; PDF/DOCX/TXT into chunked, embedded, vector storage.
- **Normalizes messy CRM exports.** Arbitrary column headers map to typed `core.*` columns; anything unmapped is preserved in a JSONB `raw_payload` so no data is lost.
- **Semantic + structured retrieval.** A RAG chatbot queries the vector store and the CRM tables, so it can answer "what did we tell Acme about pricing?" and "which deals are open for Acme?" in one turn.
- **Duplicate-safe ingestion.** Two-level guards (CRM import records + vector source-id metadata) stop the same file from being re-ingested.
- **Full audit lineage.** `meta.ingestion_jobs` and `meta.data_types` track every load.

---

## Architecture

Three Postgres schemas, two n8n workflows, one chat surface.

```
                    ┌──────────────────────┐
   Google Drive ───▶│  n8n: classify file  │
                    └─────────┬────────────┘
                  CSV/XLSX    │    PDF/DOCX/TXT
                ┌─────────────┘    └─────────────┐
                ▼                                 ▼
     ┌────────────────────┐            ┌─────────────────────┐
     │  AI field mapping  │            │  chunk + embed      │
     │  to core.* (typed) │            │  to ai.n8n_vectors  │
     │  unmapped to JSONB │            │  (1536-dim pgvector)│
     └─────────┬──────────┘            └──────────┬──────────┘
               └───────────────┬──────────────────┘
                               ▼
                  ┌──────────────────────────┐
                  │ n8n: RAG chat agent      │
                  │ vector search + CRM SQL  │
                  └──────────────────────────┘

Postgres schemas:
  core/  normalized CRM (customers, contacts, deals, interactions, links)
  ai/    document chunks + embeddings (pgvector)
  meta/  data-type registry, field definitions, ingestion audit trail
```

---

## Tech stack

| Layer | Tooling |
| :--- | :--- |
| Database | **PostgreSQL** + **pgvector** (1536-dim), `pgcrypto`, `uuid-ossp` |
| Orchestration | **n8n** (Google Drive, Postgres, and PGVector nodes) |
| Embeddings / LLM | OpenAI-compatible embeddings + `gpt-4o-mini` (via OpenRouter) for classification and chat |
| Hosting | **Supabase** Postgres (session pooler); originally **AWS RDS** |
| Connectors | Google Drive API, HubSpot CRM export |

---

## Project structure

```
crm-rag-warehouse/
├── setup_n8n_business_db.sql            # Core schema: core / ai / meta + pgvector + triggers
├── supabase_full_setup.sql             # Supabase-targeted schema variant
├── create_n8n_roles_template.sql       # Least-privilege roles (clean / vector / admin), AWS RDS
├── create_supabase_n8n_roles_template.sql
├── n8n_business_db_setup.md            # DB design + n8n credential setup guide
├── supabase_setup_plan.md             # RDS to Supabase migration plan & progress
├── aws_rds_rebuild_from_scratch.md     # Reproducible AWS RDS build (archived path)
├── chrome_walkthrough.md              # Manual verification walkthrough
├── hypothetical_crm_architecture_design.md / .html   # Forward-looking architecture writeup
└── crm_aws_architecture.png           # Architecture diagram
```

---

## Key engineering decisions

- **Dual-path ingest from one trigger.** Structured and unstructured data have fundamentally different retrieval needs, so they get different storage, but one drop-point and one chat surface over both.
- **JSONB fallback, never drop data.** Unmapped CSV fields are preserved verbatim, so schema evolution never loses information.
- **Least-privilege roles by path.** Separate `n8n_clean_user` (CRM) and `n8n_vector_user` (vectors) roles so a workflow only touches what it needs.
- **Idempotent by design.** Source-file hashes and source-id metadata make re-runs safe, which is critical for an always-on n8n trigger.
- **Schema separation (`core`/`ai`/`meta`).** Keeps clean business data, ML artifacts, and operational metadata from bleeding into each other.

---

## Setup (outline)

```bash
# 1. Create schema, extensions, and tables
psql "<CONNECTION_STRING>" -f setup_n8n_business_db.sql       # or supabase_full_setup.sql

# 2. Create least-privilege roles (set passwords from your secret store first)
psql "<CONNECTION_STRING>" -f create_supabase_n8n_roles_template.sql

# 3. Wire the n8n credentials and import the ingest + chat workflows
#    (see n8n_business_db_setup.md)
```

---

> **Note:** This is a portfolio extract. All credentials, hosts, and AWS account identifiers have been replaced with placeholders (`<...>`); the live credentials file is excluded. Provision real secrets via your secret manager, never in the repo.
