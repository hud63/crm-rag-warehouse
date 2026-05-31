-- n8n business DB setup for Supabase

DO $$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'n8n_clean_user') THEN
    CREATE ROLE n8n_clean_user LOGIN PASSWORD '<N8N_CLEAN_USER_PASSWORD>';
  ELSE
    ALTER ROLE n8n_clean_user LOGIN PASSWORD '<N8N_CLEAN_USER_PASSWORD>';
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'n8n_vector_user') THEN
    CREATE ROLE n8n_vector_user LOGIN PASSWORD '<N8N_VECTOR_USER_PASSWORD>';
  ELSE
    ALTER ROLE n8n_vector_user LOGIN PASSWORD '<N8N_VECTOR_USER_PASSWORD>';
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'n8n_admin_user') THEN
    CREATE ROLE n8n_admin_user LOGIN PASSWORD '<N8N_ADMIN_USER_PASSWORD>';
  ELSE
    ALTER ROLE n8n_admin_user LOGIN PASSWORD '<N8N_ADMIN_USER_PASSWORD>';
  END IF;
END $$;

-- setup_n8n_business_db.sql
-- Creates n8n business schemas, pgvector tables, seed data, and role permissions.
-- Passwords are applied separately by the setup script so secrets are not stored in this file.

create extension if not exists "pgcrypto";
create extension if not exists "uuid-ossp";
create extension if not exists vector;

create schema if not exists core;
create schema if not exists ai;
create schema if not exists meta;

create or replace function meta.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create table if not exists meta.data_types (
  id uuid primary key default gen_random_uuid(),
  name text unique not null,
  description text,
  target_schema text,
  target_table text,
  is_vectorized boolean default false,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

create table if not exists meta.field_definitions (
  id uuid primary key default gen_random_uuid(),
  data_type_id uuid references meta.data_types(id) on delete cascade,
  field_name text not null,
  field_type text,
  required boolean default false,
  description text,
  created_at timestamptz default now()
);

create table if not exists meta.ingestion_jobs (
  id uuid primary key default gen_random_uuid(),
  data_type_id uuid references meta.data_types(id),
  status text default 'pending',
  records_received integer default 0,
  records_processed integer default 0,
  records_failed integer default 0,
  started_at timestamptz,
  finished_at timestamptz,
  created_at timestamptz default now()
);

create table if not exists core.customers (
  id uuid primary key default gen_random_uuid(),
  external_id text,
  company_name text not null,
  contact_name text,
  email text,
  phone text,
  status text default 'lead',
  source text,
  notes text,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

create table if not exists core.contacts (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid references core.customers(id) on delete cascade,
  first_name text,
  last_name text,
  email text,
  phone text,
  title text,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

create table if not exists core.deals (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid references core.customers(id) on delete set null,
  deal_name text not null,
  stage text default 'new',
  value numeric,
  currency text default 'USD',
  expected_close_date date,
  source text,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

create table if not exists core.interactions (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid references core.customers(id) on delete set null,
  contact_id uuid references core.contacts(id) on delete set null,
  interaction_type text,
  summary text,
  sentiment text,
  occurred_at timestamptz default now(),
  created_at timestamptz default now()
);

create table if not exists core.imports (
  id uuid primary key default gen_random_uuid(),
  data_type_id uuid references meta.data_types(id),
  source_system text,
  original_filename text,
  status text default 'received',
  created_at timestamptz default now()
);

create table if not exists core.import_records (
  id uuid primary key default gen_random_uuid(),
  import_id uuid references core.imports(id) on delete cascade,
  data_type_id uuid references meta.data_types(id),
  external_id text,
  raw_payload jsonb not null,
  normalized_payload jsonb,
  processing_status text default 'new',
  error_message text,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

create table if not exists ai.documents (
  id uuid primary key default gen_random_uuid(),
  data_type_id uuid references meta.data_types(id),
  customer_id uuid references core.customers(id) on delete set null,
  source_system text,
  source_id text,
  title text,
  document_type text,
  raw_text text,
  metadata jsonb default '{}'::jsonb,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

create table if not exists ai.document_chunks (
  id uuid primary key default gen_random_uuid(),
  document_id uuid references ai.documents(id) on delete cascade,
  chunk_index integer not null,
  chunk_text text not null,
  metadata jsonb default '{}'::jsonb,
  created_at timestamptz default now()
);

create table if not exists ai.document_embeddings (
  id uuid primary key default gen_random_uuid(),
  chunk_id uuid references ai.document_chunks(id) on delete cascade,
  embedding vector(1536),
  embedding_model text default 'text-embedding-3-small',
  created_at timestamptz default now()
);

create index if not exists idx_customers_email on core.customers(email);
create index if not exists idx_customers_company_name on core.customers(company_name);
create index if not exists idx_deals_stage on core.deals(stage);
create index if not exists idx_deals_customer_id on core.deals(customer_id);
create index if not exists idx_interactions_customer_id on core.interactions(customer_id);
create index if not exists idx_import_records_data_type_id on core.import_records(data_type_id);
create index if not exists idx_import_records_raw_payload_gin on core.import_records using gin(raw_payload);
create index if not exists idx_documents_data_type_id on ai.documents(data_type_id);
create index if not exists idx_documents_customer_id on ai.documents(customer_id);
create index if not exists idx_document_chunks_document_id on ai.document_chunks(document_id);
create index if not exists idx_document_embeddings_chunk_id on ai.document_embeddings(chunk_id);
create index if not exists idx_documents_metadata_gin on ai.documents using gin(metadata);
create index if not exists idx_document_embeddings_embedding_hnsw
  on ai.document_embeddings using hnsw (embedding vector_cosine_ops);

drop trigger if exists trg_customers_updated_at on core.customers;
create trigger trg_customers_updated_at
before update on core.customers
for each row execute function meta.set_updated_at();

drop trigger if exists trg_contacts_updated_at on core.contacts;
create trigger trg_contacts_updated_at
before update on core.contacts
for each row execute function meta.set_updated_at();

drop trigger if exists trg_deals_updated_at on core.deals;
create trigger trg_deals_updated_at
before update on core.deals
for each row execute function meta.set_updated_at();

drop trigger if exists trg_import_records_updated_at on core.import_records;
create trigger trg_import_records_updated_at
before update on core.import_records
for each row execute function meta.set_updated_at();

drop trigger if exists trg_documents_updated_at on ai.documents;
create trigger trg_documents_updated_at
before update on ai.documents
for each row execute function meta.set_updated_at();

drop trigger if exists trg_data_types_updated_at on meta.data_types;
create trigger trg_data_types_updated_at
before update on meta.data_types
for each row execute function meta.set_updated_at();

insert into meta.data_types (name, description, target_schema, target_table, is_vectorized)
values
  ('customer', 'Clean customer/account records', 'core', 'customers', false),
  ('deal', 'Sales deal or opportunity records', 'core', 'deals', false),
  ('interaction', 'Customer interaction summaries', 'core', 'interactions', true),
  ('generic_document', 'Generic unstructured document text', 'ai', 'documents', true),
  ('sales_call_transcript', 'Sales call transcript text and chunks', 'ai', 'documents', true),
  ('support_ticket', 'Support ticket data and text', 'ai', 'documents', true),
  ('email', 'Email message data and body text', 'ai', 'documents', true),
  ('invoice', 'Invoice records and payloads', 'core', 'import_records', false),
  ('vendor_contract', 'Vendor contract documents', 'ai', 'documents', true)
on conflict (name) do update
set description = excluded.description,
    target_schema = excluded.target_schema,
    target_table = excluded.target_table,
    is_vectorized = excluded.is_vectorized,
    updated_at = now();

grant usage on schema core to n8n_clean_user;
grant select, insert, update, delete on all tables in schema core to n8n_clean_user;
grant usage on schema meta to n8n_clean_user;
grant select on meta.data_types, meta.field_definitions to n8n_clean_user;
alter default privileges in schema core grant select, insert, update, delete on tables to n8n_clean_user;
alter default privileges in schema meta grant select on tables to n8n_clean_user;

grant usage on schema ai to n8n_vector_user;
grant select, insert, update, delete on all tables in schema ai to n8n_vector_user;
grant usage on schema meta to n8n_vector_user;
grant select on meta.data_types, meta.field_definitions to n8n_vector_user;
grant usage on schema core to n8n_vector_user;
grant select (id, company_name, email) on core.customers to n8n_vector_user;
alter default privileges in schema ai grant select, insert, update, delete on tables to n8n_vector_user;

grant usage, create on schema core, ai, meta to n8n_admin_user;
grant all privileges on all tables in schema core, ai, meta to n8n_admin_user;
grant all privileges on all sequences in schema core, ai, meta to n8n_admin_user;
alter default privileges in schema core grant all privileges on tables to n8n_admin_user;
alter default privileges in schema ai grant all privileges on tables to n8n_admin_user;
alter default privileges in schema meta grant all privileges on tables to n8n_admin_user;


GRANT CREATE ON SCHEMA ai TO n8n_vector_user;
GRANT USAGE ON SCHEMA core, ai, meta TO n8n_admin_user;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA core, ai, meta TO n8n_admin_user;
ALTER DEFAULT PRIVILEGES IN SCHEMA core GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO n8n_admin_user;
ALTER DEFAULT PRIVILEGES IN SCHEMA ai GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO n8n_admin_user;
ALTER DEFAULT PRIVILEGES IN SCHEMA meta GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO n8n_admin_user;
