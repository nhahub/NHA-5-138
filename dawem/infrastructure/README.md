# Dawem Infrastructure (AWS CDK)

Serverless AWS infrastructure for **Dawem** (internally still named `streakly` in stack and resource names) built with **AWS CDK (TypeScript)** targeting region **`eu-north-1`**.

## Architecture Overview

100% Serverless (no VPC or NAT Gateways to minimize operational overhead and idle cost):

| Layer | AWS Service | Key Configuration |
|---|---|---|
| **Identity** | Amazon Cognito | User Pool (`email` sign-in, SRP auth) + Public `MobileClient` |
| **API** | API Gateway (HTTP API v2) | Cognito JWT Authorizer, CORS (`GET, POST, PUT, DELETE`), Throttling (50 burst / 25 RPS), JSON Access Logs (30-day retention) |
| **Compute** | AWS Lambda (26 Node.js functions + 1 Python AI service) | Node.js 24 (`esbuild` bundled) + Python 3.12 (`DawemAiService` FastAPI via `Mangum` + HTTPS Function URL), X-Ray Active Tracing, Least-Privilege IAM, 30-day CloudWatch Log Groups |
| **Database** | Amazon DynamoDB | Single-table (`PK`/`SK` + `GSI1`), `PAY_PER_REQUEST`, Streams (`NEW_IMAGE`), PITR enabled in `prod` |
| **Storage** | Amazon S3 | Private `LearningFiles` bucket (`BLOCK_ALL`, `SSE-S3`, `enforceSSL: true`); dawem-ai reads uploads from it via `POST /files/index-s3` |
| **Async & Scheduling** | DynamoDB Streams, SQS, EventBridge | Filtered Stream -> `StreamConsumer` -> SQS `StreamDlq` (14-day retention, `enforceSSL: true`); EventBridge 15-min `ReminderSchedule` |
| **Observability** | CloudWatch & SNS | `Streakly-<stage>` Dashboard, 4 CloudWatch Alarms, SNS `AlertsTopic` (`enforceSSL: true`) |
| **Security & Policy** | `cdk-nag` | `AwsSolutionsChecks` executed on `cdk synth` via `validateScope` |

## Prerequisites

- **Node.js 24** (`node -v`)
- **AWS CLI v2** configured for account/region (`eu-north-1`)
- Dependencies installed in both `backend/` and `infrastructure/`:

```bash
cd dawem/backend && npm ci
cd ../infrastructure && npm ci
```

## AI service (`DawemAiService` Lambda + proxy routes)

`DawemAiService` deploys `dawem/dawem-ai` as a serverless **Python 3.12 Lambda** exposed via an **HTTPS Function URL** (`AiServiceUrl` stack output, 120 s timeout, 1024 MB memory, `EMBEDDER_BACKEND=gemini`, `STORAGE_BACKEND=aws` persisting user accounts/state and indexed RAG chunks durably in **DynamoDB + S3**). Supply LLM keys at deploy time via environment variables (`GEMINI_API_KEY`, optional `GROQ_API_KEY` / `OPENROUTER_API_KEY`) or GitHub Actions Secrets — never commit keys to Git.

`/files/index`, `/files/index-s3`, `/files/index-notes`, `GET /files`, `DELETE /files/{fileId}`,
`/plans/generate`, `/quizzes/generate` and `/quizzes/{quizId}/submit` are Node.js Lambda proxies to `DawemAiService`
(`backend/functions/ai/handler.ts`), wired automatically to `DawemAiService`'s Function URL (or overridden via `-c aiServiceUrl=...`). The `AiConfigured` stack output shows whether an AI key or override URL was supplied. See the root `README.md` for the full flow.
