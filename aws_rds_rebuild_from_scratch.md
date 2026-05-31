# AWS RDS PostgreSQL Rebuild Guide

This is the repeatable path to rebuild the AWS experiment from scratch if needed later.

## Target Architecture

- AWS RDS PostgreSQL
- Database: `n8n_business`
- Schemas: `core`, `ai`, `meta`
- pgvector enabled
- n8n credentials:
  - `AWS RDS Postgres - Clean CRM`
  - `AWS RDS Postgres - Vector Search`

## Local Requirements

- AWS CLI authenticated
- `psql` installed
- SQL migration file:
  - `C:\Users\77\Downloads\General\n8n_helper\aws_postgres_setup\setup_n8n_business_db.sql`

On this machine, `psql` was found at:

```powershell
C:\Program Files\PostgreSQL\18\bin\psql.exe
```

## AWS Values Used

- Region: `us-east-1`
- Account: `<AWS_ACCOUNT_ID>`
- DB identifier: `n8n-business-db`
- DB name: `n8n_business`
- Master user: `db_admin`
- Instance class: `db.t4g.micro`
- Storage: `20 GB gp3`
- Port: `5432`
- Public access: enabled
- SSL: required
- Backup retention: `1 day`
- Deletion protection: enabled

## Create RDS Instance

Use the default VPC unless a private VPC has been prepared.

Create a security group allowing PostgreSQL only from:

- current admin IP
- n8n Cloud outbound IP ranges from `https://docs.n8n.io/manage-cloud/cloud-ip/`

Create the instance:

```powershell
aws rds create-db-instance `
  --db-instance-identifier n8n-business-db `
  --db-instance-class db.t4g.micro `
  --engine postgres `
  --db-name n8n_business `
  --master-username db_admin `
  --manage-master-user-password `
  --allocated-storage 20 `
  --storage-type gp3 `
  --storage-encrypted `
  --backup-retention-period 1 `
  --port 5432 `
  --publicly-accessible `
  --deletion-protection `
  --region us-east-1
```

Wait until available:

```powershell
aws rds wait db-instance-available --db-instance-identifier n8n-business-db --region us-east-1
```

Get endpoint and managed master secret:

```powershell
aws rds describe-db-instances `
  --db-instance-identifier n8n-business-db `
  --query "DBInstances[0].{Endpoint:Endpoint.Address,MasterUserSecret:MasterUserSecret.SecretArn,MasterUsername:MasterUsername}" `
  --output json
```

## Create n8n Database Roles

Generate passwords locally. Store them in Secrets Manager. Roles used:

- `n8n_clean_user`
- `n8n_vector_user`
- `n8n_admin_user`

Secrets used in the original build:

- `n8n/business-db/n8n_clean_user`
- `n8n/business-db/n8n_vector_user`
- `n8n/business-db/n8n_admin_user`

Connect as `db_admin` using the RDS-managed master secret, then create roles.

Example:

```powershell
$master = aws secretsmanager get-secret-value `
  --secret-id <MASTER_SECRET_ARN> `
  --query SecretString `
  --output text | ConvertFrom-Json

$env:PGPASSWORD = $master.password
& "C:\Program Files\PostgreSQL\18\bin\psql.exe" `
  "host=<RDS_ENDPOINT> port=5432 dbname=n8n_business user=$($master.username) sslmode=require"
```

Inside `psql`, create users with generated passwords:

```sql
create role n8n_clean_user login password '<password>';
create role n8n_vector_user login password '<password>';
create role n8n_admin_user login password '<password>';
```

## Apply Migration

Run:

```powershell
$env:PGPASSWORD = $master.password
& "C:\Program Files\PostgreSQL\18\bin\psql.exe" `
  "host=<RDS_ENDPOINT> port=5432 dbname=n8n_business user=$($master.username) sslmode=require" `
  -f "C:\Users\77\Downloads\General\n8n_helper\aws_postgres_setup\setup_n8n_business_db.sql"
```

The migration creates:

- `core` schema
- `ai` schema
- `meta` schema
- CRM/import tables
- document/vector tables
- pgvector extension
- seed `meta.data_types`
- permissions

If n8n's PGVector node creates its own table, grant this too:

```sql
grant create on schema ai to n8n_vector_user;
```

## n8n Credentials

Create two Postgres credentials in n8n.

Clean credential:

- Name: `AWS RDS Postgres - Clean CRM`
- Host: `<RDS_ENDPOINT>`
- Port: `5432`
- Database: `n8n_business`
- User: `n8n_clean_user`
- SSL: required

Vector credential:

- Name: `AWS RDS Postgres - Vector Search`
- Host: `<RDS_ENDPOINT>`
- Port: `5432`
- Database: `n8n_business`
- User: `n8n_vector_user`
- SSL: required

If n8n Cloud rejects the certificate chain, enable the non-secure/ignore SSL certificate option in the credential UI.

## Verification

Verify schemas:

```sql
select schema_name
from information_schema.schemata
where schema_name in ('core', 'ai', 'meta')
order by schema_name;
```

Verify pgvector:

```sql
select extversion from pg_extension where extname = 'vector';
```

Verify seed data:

```sql
select name from meta.data_types order by name;
```

Verify clean user cannot access vector writes:

```sql
set role n8n_clean_user;
select * from meta.data_types limit 1;
reset role;
```

Verify vector user can see vector schema:

```sql
set role n8n_vector_user;
select table_name
from information_schema.tables
where table_schema = 'ai'
order by table_name;
reset role;
```

## n8n Workflow Notes

The native n8n PGVector node writes to its own table shape. In the original AWS build, the table was:

```text
ai.n8n_vectors
```

That table is separate from the custom normalized tables:

- `ai.documents`
- `ai.document_chunks`
- `ai.document_embeddings`

Use `ai.n8n_vectors` for quick n8n-native RAG. Use the custom tables when strict SQL ownership is needed.

## Teardown

If this is an experiment, delete in this order:

1. Disable/delete n8n workflows using the RDS credentials.
2. Delete n8n credentials or rename them as inactive.
3. Delete RDS instance.
4. Delete Secrets Manager secrets.
5. Delete security group.
6. Confirm no RDS snapshots are retained unless intentionally kept.

RDS costs were roughly `$0.60/day` in the experiment, so teardown matters.
