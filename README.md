# Distributed AI Inference System (Multi-VM RPC Deployment)

This repository deploys a cross-language inference mesh across AWS VMs in a private subnet, then exposes inference through a public JSON HTTP API.

## What is deployed

- `engine` VM (private subnet): runs the iii engine.
- `model-worker` VM (private subnet): Python worker hosting `distilgpt2` (with `sshleifer/tiny-gpt2` fallback).
- `caller-worker` VM (private subnet): TypeScript worker orchestrating RPC calls.
- `state-worker` VM (private subnet): TypeScript worker storing inference history.
- `api-gateway` VM (public subnet): FastAPI JSON endpoint (`/v1/infer`, `/v1/history`).

Only `api-gateway` has a public IP. All workers and the engine are private-only.

## Architecture Diagram

```text
                         Internet
                             |
                             v
                 +-------------------------+
                 |  API Gateway VM         |
                 |  Public Subnet          |
                 |  :8080 (HTTP JSON API)  |
                 +-----------+-------------+
                             |
                             | ws://engine:49134 (private RPC)
                             v
                 +-------------------------+
                 |  Engine VM              |
                 |  Private Subnet         |
                 |  iii engine             |
                 +-----+-----------+-------+
                       |           |
         RPC trigger   |           | RPC trigger
     inference::generate|           | state::append_history / get_history
                       v           v
            +----------------+  +----------------+
            | Caller Worker  |  | State Worker   |
            | TypeScript VM  |  | TypeScript VM  |
            +--------+-------+  +----------------+
                     |
                     | RPC trigger model::infer
                     v
            +----------------+
            | Model Worker   |
            | Python VM      |
            | distilgpt2     |
            +----------------+
```

## JSON API

The API gateway now also serves a lightweight browser UI at:

- `GET /` (inference form + history viewer)

### `POST /v1/infer`

Request JSON:

```json
{
  "prompt": "Write one line about edge computing.",
  "max_new_tokens": 32,
  "temperature": 0.35
}
```

Response JSON (example):

```json
{
  "request_id": "f3f9d4b0-70cb-44f7-8f42-d0b81c4a31d3",
  "prompt": "Write one line about edge computing.",
  "completion": " ...",
  "generated_text": "Write one line about edge computing. ...",
  "model_id": "distilgpt2",
  "model_latency_ms": 742.19
}
```

### `GET /v1/history?limit=20`

Returns the latest inference records from `state-worker`.

## Exact curl command

Replace `<API_PUBLIC_IP>` with Terraform output `api_gateway_public_ip`.

```bash
curl -X POST "http://<API_PUBLIC_IP>:8080/v1/infer" \
  -H "Content-Type: application/json" \
  -d '{
    "prompt": "Explain distributed inference in one sentence.",
    "max_new_tokens": 32,
    "temperature": 0.35
  }'
```

## Deploy on Render

This repository includes a Render Blueprint at `render.yaml` that deploys:

- 1 private service: `distributed-ai-engine` (iiidev engine image)
- 3 background workers: `model`, `caller`, `state`
- 1 web service: `distributed-ai-api`

### Steps

1. Push this repository to GitHub (already done if you're reading this from your repo).
2. In Render Dashboard, click **New +** -> **Blueprint**.
3. Select this repository and branch (`main`).
4. Confirm `render.yaml` is detected at repo root.
5. Click **Apply** / **Deploy Blueprint**.
6. After deploy succeeds, open the `distributed-ai-api` service URL.

### Notes

- The blueprint uses `starter` plans because Render free plans don't support private services and background workers.
- First model boot may take time while `distilgpt2` downloads.
- State history is persisted on a small disk attached to `distributed-ai-state-worker`.
- API health endpoint is `/health`.

## Redeploy From Scratch (Fresh AWS Account)

1. Install prerequisites: Terraform, AWS CLI, and an AWS key pair.
2. Fork/push this repo so EC2 can clone it.
3. Copy `infra/aws/terraform.tfvars.example` to `infra/aws/terraform.tfvars`.
4. Fill in:
   - `key_name`
   - `allowed_ssh_cidr`
   - `repo_url` (your fork URL)
   - optional `repo_ref`
5. Deploy:

```bash
cd infra/aws
terraform init
terraform apply
```

6. Wait for cloud-init/bootstrap to complete on all VMs (first run downloads model + dependencies).
7. Get endpoint:

```bash
terraform output api_endpoint
```

8. Run smoke test from this repo root:

```bash
./scripts/smoke-test.sh "http://<API_PUBLIC_IP>:8080"
```

9. Teardown when done:

```bash
cd infra/aws
terraform destroy
```

## Infrastructure-as-code scope

`infra/aws` provisions:

- VPC
- Public subnet (API gateway)
- Private subnet (engine + workers)
- Internet gateway + NAT gateway
- Route tables
- Security groups
- 5 EC2 instances (engine, 3 workers, API gateway)

## Deployment/configuration scope

- `scripts/bootstrap-*.sh` install dependencies and start role-specific services.
- `systemd/*.service` runs engine/workers/gateway as managed services.
- Worker code:
  - `workers/model-worker` (Python)
  - `workers/caller-worker` (TypeScript)
  - `workers/state-worker` (TypeScript)
- Public API:
  - `api-gateway/app.py`

## Production hardening (before real production)

- Put an ALB + TLS (ACM cert) in front of API gateway; remove direct instance exposure.
- Lock `allowed_ssh_cidr` to a bastion or remove SSH and use SSM Session Manager only.
- Add IAM instance profiles with least privilege and block IMDSv1.
- Move persistent history from local JSON to managed durable storage (RDS/DynamoDB).
- Add structured logging, centralized metrics, tracing, and alerting (CloudWatch + alarms).
- Pin artifact versions and add CI for `terraform validate`, linting, and integration tests.
- Add autoscaling groups / health checks for self-healing.

## If the model were 100x larger

- Move model serving to GPU nodes (or managed inference service) and separate from control-plane workers.
- Introduce model sharding, quantization, and warm pools to control latency and memory pressure.
- Use batching/queueing (e.g., SQS + worker pool) and backpressure at the API layer.
- Add request routing by model/version and canary rollout for upgrades.
- Use shared artifact/model cache and immutable model images to reduce cold start times.
- Split state + metadata stores from inference path to keep hot path lean.
