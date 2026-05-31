# CRM Architecture Design & Evaluation (Hypothetical)

This document outlines the system architecture for a hypothetical custom CRM replacement on AWS RDS (PostgreSQL), scaling the staging-to-clean design established in [setup_n8n_business_db.sql](file:///c:/Users/77/Downloads/General/n8n_helper/aws_postgres_setup/setup_n8n_business_db.sql).

---

## 1. High-Level Architecture

```mermaid
graph TD
    Client["Client App / Forms / APIs"] -->|Webhooks| ELB["AWS Application Load Balancer"]
    ELB -->|HTTPS| WebApp["Web Application (ECS / Lambda)"]
    
    %% Ingestion Flow
    WebApp -->|1. Write Raw Payload| Redis["Redis (Amazon ElastiCache)"]
    Redis -->|2. Pull Job| Workers["Background Workers (ECS tasks)"]
    
    %% Database Interaction
    Workers -->|3. Write Ingestion Record| StagingDB[("Staging DB: core.import_records JSONB")]
    Workers -->|4. Reconcile / Dedup| CleanDB[("Core DB: core.customers & contacts")]
    Workers -->|5. Log Campaign Stats| AnalyticsDB[("Analytics DB: analytics.campaigns & stats")]
    
    %% Email Flow
    Workers -->|Create Draft / Send| GmailAPI["Gmail API (OAuth2)"]
    GmailAPI -->|Pub/Sub Event| WebApp
    
    %% Search Flow
    CleanDB -->|Search Query| WebApp
    VectorDB[("Vector DB: ai.document_embeddings pgvector")] ---|Semantic Search| WebApp
```

---

## 2. Core Decisions & ADRs

### ADR-001: Schema Topology — Single DB, Split-Schema, Staging-to-Clean (ELT) Pattern

*   **Status**: Accepted
*   **Context**: We need to process webhooks from multiple external systems (e.g., Stripe, Typeform, Calendly) with varying formats while maintaining a clean, highly structured CRM core for business logic and reporting.
*   **Decision**: 
    1.  Use a **single PostgreSQL database instance** (RDS) to avoid distributed join complexity.
    2.  Implement a **four-schema separation**:
        *   `meta`: Data types registry, ingestion metadata, validation fields.
        *   `core`: Structured tables (`customers`, `contacts`, `deals`, `interactions`) alongside a staging table `core.import_records` containing a `JSONB` column (`raw_payload`).
        *   `ai`: Vector tables for semantic notes, transcripts, and document search.
        *   `analytics`: Time-series marketing statistics, campaign spend, and conversion results.
    3.  Accept webhooks, write the raw body immediately to `core.import_records` in a `raw` state, and process it asynchronously.
*   **Alternatives Considered**:
    *   *One Master Table with Dynamic Columns*: Rejected. Causes column explosion, sparse matrix performance issues, and hard migration locks.
    *   *Multi-Database (Microservice DBs)*: Rejected. Unnecessary overhead, hard to run consistent reporting joins, requires complex 2-phase commits.
*   **Consequences**:
    *   *Positive*: Fast webhook ingestion (never blocks). Schema changes to webhooks do not break database inserts. Historic payloads are preserved for re-runs.
    *   *Negative*: Requires background processes to normalize and merge data from staging to core tables.

### ADR-002: Queue and Worker Architecture — Redis + BullMQ

*   **Status**: Accepted
*   **Context**: Webhook processing, duplicate checking, email tracking, and AI embeddings require heavy processing that cannot block HTTP request threads.
*   **Decision**: Use **Redis** (Amazon ElastiCache) as a fast job queue broker using **BullMQ** (Node.js) or Celery (Python), with containerized workers running on AWS ECS.
*   **Alternatives Considered**:
    *   *AWS SQS*: Good for simple messaging but lacks built-in support for job states, interactive task delays, priority queueing, and deduplication keys native to BullMQ.
    *   *Direct Database Queuing (e.g., SELECT ... FOR UPDATE SKIP LOCKED)*: High database lock contention under scale.
*   **Consequences**:
    *   *Positive*: Fast, reliable background processing. Decouples HTTP request/response loops from ingestion logic. Easy rate limiting for outbound APIs.
    *   *Negative*: Adds Redis to the infrastructure footprint.

### ADR-003: Unified Search Strategy — Postgres FTS + pg_trgm + pgvector

*   **Status**: Accepted
*   **Context**: CRM users need fast fuzzy search for contact names, emails, and notes, alongside semantic queries over long emails and call transcripts.
*   **Decision**: 
    1.  Use PostgreSQL **Full-Text Search (FTS)** with `tsvector` and GIN indexing for keyword matches.
    2.  Use the `pg_trgm` extension for fast substring/fuzzy typing correction.
    3.  Use the `pgvector` extension (HNSW index) for semantic searches.
*   **Alternatives Considered**:
    *   *Elasticsearch / OpenSearch*: Excellent for search-heavy systems but adds massive operational overhead, index sync lag, and cost.
*   **Consequences**:
    *   *Positive*: Single database footprint. Real-time index updates during normal transactions. Zero synchronization latency.
    *   *Negative*: Search execution shares CPU/memory bounds with the main relational operations.

---

## 3. Detailed Component Workflows

### A. Webhook Ingestion & Reconciliation (Deduplication)

When a form submission webhook hits the web app:

1.  **Ingest**: The web app validates the webhook token, writes the raw payload to the Redis queue, and returns `200 OK` (under 100ms).
2.  **Staging Save**: A worker picks up the job and inserts it into `core.import_records` as a new row:
    ```sql
    insert into core.import_records (import_id, data_type_id, external_id, raw_payload)
    values ($1, $2, $3, $4::jsonb);
    ```
3.  **Identity Resolution (Reconciliation)**:
    *   The worker checks for existing customers/contacts using structured criteria:
        1.  Check exact match on normalized email in `core.contacts` or `core.customers`.
        2.  If empty, check exact match on normalized phone number.
        3.  If a corporate email is present, match on the domain name to link to an existing `core.customers` company account.
    *   **Conflict Resolution Rule**:
        *   If contact exists: Update blank fields only. Append changes to an audit trail or write as an interaction log in `core.interactions` (e.g., "Updated address via Typeform webhook").
        *   If contact does not exist: Create new `core.customers` and `core.contacts` records.

### B. Email Ingest Pipeline

*   **Sending**:
    *   Use AWS SES API. Outbound emails are sent with custom SMTP headers:
        *   `X-CRM-Thread-ID`: Unique ID linking to the conversation/deal.
        *   `Message-ID`: Generated unique ID, saved in `core.interactions`.
    *   Embed a 1x1 transparent tracking GIF `https://crm.api/track/open/<interaction_id>.gif`.
    *   Rewrite all outbound hyperlinks to route through `https://crm.api/track/click?url=<dest>&id=<interaction_id>`.
*   **Tracking & Inbound Processing**:
    *   Set up AWS SES to receive emails for the CRM domain (e.g., `inbound.yourcrm.com`).
    *   SES writes incoming raw MIME emails to an S3 bucket and publishes a event notification to SQS.
    *   A background worker consumes from SQS, downloads the raw email from S3, and parses the MIME body:
        *   Extracts `From`, `To`, `Subject`, `Body` (HTML/Plain Text), and attachments.
        *   Resolves threading by inspecting the `In-Reply-To` and `References` headers, linking the email to the correct `core.interactions` thread.
        *   Creates a vector embedding of the email text body and writes it to `ai.document_embeddings` for semantic search.

---

## 4. Trade-Off Analysis

| Dimension | Pragmatic Path (This Design) | Enterprise Path (HubSpot/Salesforce Scale) |
| :--- | :--- | :--- |
| **Database** | RDS PostgreSQL (Split Schemas) | Microservices + Sharded DBs + OpenSearch |
| **Operational Overhead**| Low. Single DB instance, simple dockerized workers. | High. Multi-cluster maintenance, sync pipelines. |
| **Search Latency** | Fast for < 1M contacts; degrades under extreme load. | Extremely fast, highly scalable. |
| **Ingestion Cost** | Cheap (under $50/mo total for RDS + ElastiCache + ECS).| Expensive (thousands/mo for multi-service infra). |

---

## 5. Queue Comparison: Redis (BullMQ) vs. AWS SQS

While AWS SQS is a durable message queue, **Redis + BullMQ** provides a high-level job orchestration framework essential for interactive CRM processes.

### Key Operational Differences

| Feature | AWS SQS | Redis + BullMQ |
| :--- | :--- | :--- |
| **Max Delay Time** | 15 minutes | Months (infinite schedule) |
| **Job States Tracking** | None (message is in-flight or in-queue) | Explicit (`active`, `delayed`, `completed`, `failed`) |
| **Deduplication** | FIFO-only (limited throughput/complexity) | Custom job IDs (locks duplicates easily) |
| **Concurrency / Rate Limits**| Manual polling orchestration | Built-in token bucket rate-limiting |
| **Job Dependencies** | No | Yes (Parent-child job chaining) |

### Use Cases in the CRM

#### A. Delayed Outbound Sequences (Task Delays)
*   **Scenario**: A lead fills out a contact form. We want to send an automated intro email immediately, a follow-up email in 3 days, and a final check-in in 7 days.
*   **Implementation**: SQS cannot delay messages past 15 minutes. With BullMQ, when the lead is processed, we schedule two jobs with delay offsets:
    ```javascript
    // Worker schedules follow-up jobs
    await emailQueue.add('followup_1', { leadId: 123 }, { delay: 3 * 24 * 60 * 60 * 1000 });
    ```
*   **Cancellation**: If the recipient replies on day 2, we can query Redis by key (`leadId:123`) and cancel the pending `followup_1` job immediately.

#### B. API Rate-Limitation Protection
*   **Scenario**: Syncing CRM deals back to Stripe or Salesforce, or retrieving data from the Clearbit API.
*   **Implementation**: BullMQ allows setting active rate limits directly on the queue configuration:
    ```javascript
    const stripeSyncQueue = new Queue('StripeSync', {
      limiter: { max: 100, duration: 60000 } // Max 100 API calls per minute
    });
    ```
    If we ingest 5,000 webhooks at once, Redis throttles worker execution to protect our API keys from being rate-limited or blocked.

#### C. Deduplication & Concurrency Locks
*   **Scenario**: Multiple webhooks trigger from Stripe (e.g., `payment_intent.succeeded` and `customer.subscription.created`) at the exact same millisecond for the same user.
*   **Implementation**: Workers use Redis distributed locks (Redlock) or unique job IDs. By naming the job `stripe_sync:cust_12345`, BullMQ ensures only one worker processes reconciliation at a time, preventing duplicate customer creation.

---

## 6. Dynamic Schemas & Payload Reconciliation

When a new form webhook is introduced (e.g., changing headers or introducing new data types), the CRM must ingestion-protect the database while preserving all information.

```mermaid
flowchart TD
    Webhook["Incoming Webhook"] -->|Ingest Raw JSON| RawTable["core.import_records raw_payload JSONB"]
    
    RawTable -->|Worker Evaluates| LookupMeta{"Registry Match? meta.field_definitions"}
    
    LookupMeta -->|Yes| InsertClean["Write to core.customers / contacts typed columns"]
    LookupMeta -->|No| StoreStaging["Retain in raw_payload JSONB"]
    
    StoreStaging -->|CLI / Agent Review| Promote["Promote to schema: ALTER TABLE"]
```

### The Reconciliation Step-by-Step

1.  **Ingestion**: Webhook payload is saved to `core.import_records` in the `raw_payload` (JSONB) column. The transaction completes instantly.
2.  **Field Evaluation**: A background worker checks the `meta.field_definitions` for the registered data source.
3.  **The Hybrid Write**:
    *   *Mapped fields* (e.g., `first_name` -> `core.contacts.first_name`) are normalized and written to relational tables.
    *   *Unmapped fields* (e.g., `preferred_color`, `budget_limit`) remain inside the `raw_payload` JSONB column. They are still fully indexable using a Postgres GIN index:
        ```sql
        CREATE INDEX idx_raw_payload_gin ON core.import_records USING gin (raw_payload);
        ```
4.  **Promoting Fields (CLI/Agent Workflow)**:
    If we decide `budget_limit` is a permanent attribute:
    ```sql
    -- 1. Alter table
    ALTER TABLE core.customers ADD COLUMN budget numeric;
    
    -- 2. Populate existing records
    UPDATE core.customers c
    SET budget = (r.raw_payload->>'budget_limit')::numeric
    FROM core.import_records r
    WHERE c.id = r.customer_id;
    ```

### Lifespan & Notifications of Unmapped Fields

*   **Lifespan**: Unmapped fields inside `raw_payload` (JSONB) remain in the staging index **indefinitely**. They do not expire or automatically clean up, ensuring historical payloads are preserved.
*   **Notification Loop**:
    1.  The worker compares payload keys against the registered schema in `meta.field_definitions`.
    2.  If new keys are found (e.g., `card_brand` in a Stripe webhook), the worker creates an alert entry.
    3.  The system alerts the operator via Slack webhook or appends the alert to a CLI notification queue (e.g., `"⚠️ Alert: New unmapped fields detected in stripe_charge payload: [card_brand]"`).
    4.  The operator reviews unmapped fields via CLI and executes `ALTER TABLE` to promote them to formal tables if desired.

---

## 7. Email Integration & Lifecycle (Gmail API Hybrid Flow)

In this CRM setup, email runs through a **Gmail API Hybrid Flow** with OAuth2 authentication. Instead of manual terminal-only sending or direct raw inbox alerts, automated campaigns transition seamlessly to manual review via the native Gmail app, assisted by LLM drafts.

### A. Manual Gmail Send Sync (Outbound Logging)
*   **How it works**: You compose and send emails directly in the official Gmail web client or mobile application.
*   **Synchronization**:
    1.  Gmail Webhooks are configured via **Google Cloud Pub/Sub** to send push notifications when your inbox state changes (`historyChanged` event).
    2.  Your Web Application catches the Pub/Sub event, calls the Gmail API using OAuth2 tokens to fetch the newly sent message headers, and checks the recipient's address.
    3.  If the recipient matches a contact in `core.contacts`, the sent email details are logged in `core.interactions` as `email_sent`. This maintains complete relational context in your database without forcing you out of your favorite email client.

### B. Inbound Reply Matching & LLM Drafting Workflow
When a client replies to an automated campaign or sales sequence, the system runs an automated drafting agent to save you time:

```mermaid
sequenceDiagram
    participant Prospect
    participant Gmail as Gmail Webhook / PubSub
    participant Worker as Background Worker
    participant DB as PostgreSQL (RDS)
    participant LLM as Ingestion LLM Agent
    
    Prospect->>Gmail: Replies to email thread
    Gmail->>Worker: Webhook triggers ingestion
    Worker->>DB: Log reply in core.interactions
    Worker->>DB: Update deal stage to 'responded'
    Worker->>LLM: Pass full conversation history
    LLM-->>Worker: Generate suggested reply text
    Worker->>Gmail: POST /gmail/v1/users/me/drafts (Create Draft)
```

1.  **Ingestion & Link**: The incoming reply triggers the Pub/Sub webhook. The worker downloads the email, writes it to `core.interactions` (`email_received`), and updates the deal stage to `responded`.
2.  **Context Assembly**: The worker queries the database for the active thread history (your campaign email + the prospect's reply).
3.  **LLM Reply Composition**: The LLM reads the thread, drafts a context-aware personal reply, and returns it to the worker.
4.  **Gmail Draft Insertion**: The worker calls the Gmail API `POST /users/me/drafts` passing:
    *   The matching `threadId` (locking the draft directly inside the conversation thread).
    *   A structured message body with the LLM's draft at the top, followed by a divider and the quoted trail (prospect reply + original campaign email).
5.  **Review & Send**: You open Gmail (web or phone), go to **Drafts**, view the suggested reply inside the correct thread, edit/approve, and click **Send**.

---

## 8. Notes & History Management (Append-Only Model)

In traditional CRMs, notes must never overwrite existing entries. The core design system achieves this through an **append-only schema**.

### Database Model

Notes are stored as unique records in the `core.interactions` table, referencing the customer. They are never updated; new notes are simply appended.

```sql
-- Schema representation (core.interactions)
CREATE TABLE core.interactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id uuid REFERENCES core.customers(id),
  interaction_type text, -- 'note', 'email', 'call_transcript'
  summary text,          -- The actual note content
  occurred_at timestamptz DEFAULT now()
);
```

#### Fetching Notes
To reconstruct the customer timeline:
```sql
SELECT summary, occurred_at 
FROM core.interactions 
WHERE customer_id = $1 AND interaction_type = 'note'
ORDER BY occurred_at DESC;
```

#### AI Integration (The Vector Schema)
To search across these notes semantically (e.g., "Find customers who complained about pricing"):
1.  A database trigger or worker detects a new note insert.
2.  The text is indexed in `ai.documents` and chunked.
3.  The embedding is written to `ai.document_embeddings` (pgvector).

---

## 9. Workflow Automation Engine: n8n vs. AWS Native

Adding new automation workflows (e.g., sending Slack alerts, updating Stripe status) can be handled via low-code orchestration (n8n) or code-driven serverless loops (AWS).

```mermaid
graph LR
    subgraph PostgreSQL
        CDC["logical replication / triggers"]
    end

    subgraph Option A: Low-Code Workflow n8n
        CDC -->|Postgres Node Poll| n8nTrigger["n8n Workflow"]
        n8nTrigger -->|HTTP / SDK| Slack["Slack Notification"]
        n8nTrigger -->|GraphQL| Stripe["Update Stripe"]
    end

    subgraph Option B: Code-Driven Workflow AWS Native
        CDC -->|Lambda Event Source| Lambda["AWS Lambda"]
        Lambda -->|AWS SDK| EventBridge["Amazon EventBridge"]
        EventBridge -->|Rule Target| ECS["ECS Task / Worker"]
        ECS -->|API call| ExternalAPI["External Services"]
    end
```

### Orchestration Comparison

#### Option A: n8n Integration (Recommended for Velocity)
*   **How it works**: n8n queries the database or listens to a webhook. The visual canvas manages variables and links.
*   **Adding workflows**: Create a new canvas, connect it to the database credential, configure triggers based on tables (e.g., "Row inserted in `core.deals` with stage `closed_won`"), and map execution steps.
*   **Trade-off**: Extremely fast to build. However, scaling complex parallel iterations gets expensive, and visual node debugging becomes messy.

#### Option B: AWS Native Integration (Recommended for Enterprise Scaling)
*   **How it works**: PostgreSQL logical replication publishes events to **Amazon EventBridge**. Lambda functions run isolated Javascript/Python scripts in response.
*   **Adding workflows**: Write a Lambda handler, register it in your cloud template (e.g., Terraform / Serverless Framework), and subscribe it to EventBridge routing keys (e.g., `crm.deal.updated`).
*   **Trade-off**: Unlimited scale and perfect code testing. However, deployment takes longer and requires infrastructure management.

---

## 10. AWS Native Event Routing: EventBridge vs. ALB

When building code-driven workflows in AWS (Option B), it is critical to distinguish between external request handling and internal event orchestration.

### Architectural Placement

![AWS EventBridge CRM Architecture](crm_aws_architecture.png)

### Separation of Concerns

*   **Application Load Balancer (ALB)**: Handles public HTTPS traffic (e.g., webhook payloads from Stripe, client UI requests, or CLI execution). It acts as the synchronous "front door" and must return a fast response (e.g., `200 OK`) to the sender.
*   **Amazon EventBridge**: Handles internal asynchronous routing. Once the web app saves the incoming webhook, it publishes a structured event to EventBridge. EventBridge then evaluates routing rules and triggers target services (e.g., starting an ECS task or invoking a Lambda function to fetch vector embeddings) in the background without holding up the external client.

---

## 11. Marketing Data & Analytics Integration

To evaluate campaign results, ad spend, and conversion performance (what worked and what did not) without polluting the core transactional CRM tables, the database includes a dedicated `analytics` schema. This allows direct SQL joins between outbound campaigns and CRM deals in a single database footprint.

### Analytics Schema Definition

The schema separates static campaign metadata from dynamic, daily time-series statistics.

```sql
CREATE SCHEMA analytics;

-- Track campaign configurations
CREATE TABLE analytics.campaigns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  platform text, -- 'cold_email', 'google_ads', 'linkedin'
  budget numeric,
  started_at timestamptz,
  created_at timestamptz DEFAULT now()
);

-- Track daily performance logs
CREATE TABLE analytics.campaign_stats (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  campaign_id uuid REFERENCES analytics.campaigns(id) ON DELETE CASCADE,
  log_date date NOT NULL,
  spend numeric DEFAULT 0,
  clicks integer DEFAULT 0,
  impressions integer DEFAULT 0,
  conversions integer DEFAULT 0
);

-- Reference campaign in Core customer records
ALTER TABLE core.customers ADD COLUMN campaign_id uuid REFERENCES analytics.campaigns(id);
```

### Relational Query Example (Campaign ROI / ROAS)

Because these tables exist within the same PostgreSQL instance, calculating the Return on Ad Spend (ROAS) is a simple, high-performance database join:

```sql
SELECT 
    c.name AS campaign_name,
    SUM(d.value) AS total_deal_value,
    (SELECT SUM(spend) FROM analytics.campaign_stats WHERE campaign_id = c.id) AS total_spend
FROM analytics.campaigns c
LEFT JOIN core.customers cust ON cust.campaign_id = c.id
LEFT JOIN core.deals d ON d.customer_id = cust.id
GROUP BY c.id, c.name;
```
