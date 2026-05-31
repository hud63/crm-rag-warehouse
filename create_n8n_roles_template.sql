select case
  when exists (select 1 from pg_roles where rolname = 'n8n_clean_user')
  then format('alter role n8n_clean_user login password %L', :'clean_password')
  else format('create role n8n_clean_user login password %L', :'clean_password')
end
\gexec

select case
  when exists (select 1 from pg_roles where rolname = 'n8n_vector_user')
  then format('alter role n8n_vector_user login password %L', :'vector_password')
  else format('create role n8n_vector_user login password %L', :'vector_password')
end
\gexec

select case
  when exists (select 1 from pg_roles where rolname = 'n8n_admin_user')
  then format('alter role n8n_admin_user login password %L', :'admin_password')
  else format('create role n8n_admin_user login password %L', :'admin_password')
end
\gexec
