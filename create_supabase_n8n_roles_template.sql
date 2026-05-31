-- create_supabase_n8n_roles_template.sql
-- Run in Supabase SQL editor or psql as the database owner/admin.
-- Replace passwords before running.

create role n8n_clean_user login password '<clean_password>';
create role n8n_vector_user login password '<vector_password>';
create role n8n_admin_user login password '<admin_password>';

-- The main migration grants schema/table permissions to these roles.
-- Run setup_n8n_business_db.sql after this file.

-- n8n PGVector node may create ai.n8n_vectors itself.
-- Run this after the ai schema exists:
-- grant create on schema ai to n8n_vector_user;
