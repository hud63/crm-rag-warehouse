# Chrome Walkthrough: AWS RDS Postgres for n8n

This file now reflects the live walkthrough I performed in the Chrome extension-backed browser session, not just a planned path.

## Browser surface used

- Chrome browser target type: `extension`
- Profile label reported by the browser runtime: `Your Chrome`
- This was not the in-app browser.

## Live pages opened

- RDS database detail page:
  `https://us-east-1.console.aws.amazon.com/rds/home?region=us-east-1#database:id=n8n-business-db;is-cluster=false`
- Secrets Manager list:
  `https://us-east-1.console.aws.amazon.com/secretsmanager/listsecrets?region=us-east-1`
- Secret detail page visited:
  `n8n/business-db/n8n_clean_user`

## What was verified live in Chrome

From the RDS database detail page for `n8n-business-db`:

- Status: `Available`
- Class: `db.t4g.micro`
- Engine: `PostgreSQL`
- Region and AZ: `us-east-1d`
- DB identifier: `n8n-business-db`
- Endpoint: `<RDS_ENDPOINT>`
- Port: `5432`
- Database name in the connection snippet: `n8n_business`
- Master credentials ARN:
  `arn:aws:secretsmanager:us-east-1:<AWS_ACCOUNT_ID>:secret:rds!db-00b2674d-dee9-40b2-a57b-0cc454aa8d83-5zzrkW`
- Security group shown on the page:
  `n8n-business-db-sg (sg-05695e6d4f04d4f7c)`

From the Secrets Manager list page:

- `n8n/business-db/n8n_admin_user`
- `n8n/business-db/n8n_vector_user`
- `n8n/business-db/n8n_clean_user`

From the `n8n/business-db/n8n_clean_user` detail page:

- The secret exists.
- The `Retrieve secret value` button is present.
- The secret ARN shown matches:
  `arn:aws:secretsmanager:us-east-1:<AWS_ACCOUNT_ID>:secret:n8n/business-db/n8n_clean_user-4KMXla`

## Exact walkthrough steps

1. Open the RDS database detail page for `n8n-business-db`.
2. Stay on `Connectivity & security`.
3. Confirm the instance is `Available`.
4. Confirm the endpoint is `<RDS_ENDPOINT>`.
5. Confirm the connection snippet references port `5432` and database `n8n_business`.
6. Open Secrets Manager in a new tab.
7. Confirm the three n8n role secrets are present.
8. Open `n8n/business-db/n8n_clean_user`.
9. Use `Retrieve secret value` only when you are ready to paste the password into n8n.

## n8n credentials to create

Credential 1:

- Name: `AWS RDS Postgres - Clean CRM`
- Host: `<RDS_ENDPOINT>`
- Port: `5432`
- Database: `n8n_business`
- User: `n8n_clean_user`
- Password: from the `n8n/business-db/n8n_clean_user` secret
- SSL: required

Credential 2:

- Name: `AWS RDS Postgres - Vector Search`
- Host: `<RDS_ENDPOINT>`
- Port: `5432`
- Database: `n8n_business`
- User: `n8n_vector_user`
- Password: from the `n8n/business-db/n8n_vector_user` secret
- SSL: required

## First n8n test queries

```sql
select *
from meta.data_types
order by name;
```

```sql
insert into core.customers (
  company_name,
  contact_name,
  email,
  source,
  status
)
values ($1, $2, $3, $4, 'lead')
returning *;
```

```sql
select id, company_name, email, created_at
from core.customers
order by created_at desc
limit 10;
```

## Node mapping

- Use the normal Postgres node with `AWS RDS Postgres - Clean CRM` for `core.*`.
- Use the PGVector Vector Store node with `AWS RDS Postgres - Vector Search` for `ai.*`.
