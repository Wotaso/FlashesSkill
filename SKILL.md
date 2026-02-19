---
name: flashes-openclaw-tiktok
description: Use this when generating tattoo designs from OpenClaw via Flashes internal backend endpoints (machine-to-machine, no Supabase user token).
metadata: {"openclaw":{"emoji":"🎬","requires":{"bins":["curl","jq"],"env":["FLASHES_API_BASE_URL","FLASHES_INTERNAL_API_KEY"]}}}
---

# Flashes OpenClaw TikTok Generator

Use this skill for calling Flashes internal tattoo generation API from OpenClaw.

## Endpoints

- `POST /api/v1/internal/tattoo/generate`
- `POST /api/v1/internal/tattoo/generate-uploaded` (returns uploaded URL in `image.url`)
- `POST /api/v1/internal/tattoo/bulk-generate`
- `GET /api/v1/internal/tattoo/bulk-generate/:batchId`
- `GET /api/v1/internal/tattoo/bulk-generate/:batchId/results`
- `POST /api/v1/internal/tattoo/bulk-generate/:batchId/cancel`

This route is intended for trusted server-to-server automation and bypasses user quota checks.

## Workflow

1. Batch rule:
- Pro TikTok Slideshow soll es eine Bulk Request für alle Images von allen Slides der Slideshow in einer Bulk Request geben.

2. Choose endpoint mode:
- Single response with base64 image: `/generate`
- Single response with uploaded URL: `/generate-uploaded`
- High-volume jobs: `/bulk-generate` + status/results endpoints

3. Build valid payloads:
- Use `references/flashes-payloads.md` for required fields and validation.
- Include `numberOfImages: 1` for `/generate-uploaded` and `/bulk-generate`.
- Add header `x-internal-api-key: $FLASHES_INTERNAL_API_KEY` on every request.

4. Execute and read responses:
- `/generate`: read `images[0].data` (base64)
- `/generate-uploaded`: read `image.url`, `image.path`, `image.etag`
- `/bulk-generate`: read `batch.id` and `requestMappings`
- `/bulk-generate/:batchId`: read `batch.status` + `requestCounts`
- `/bulk-generate/:batchId/results`: read `successful[]` and `failed[]` keyed by `customId`

5. Handle async batch flow:
- Poll status until terminal state: `completed | failed | expired | cancelled`
- Then call `.../results` and map results back via `customId`

## Required Env Vars

- `FLASHES_API_BASE_URL` (example: `https://api.flashes.app`)
- `FLASHES_INTERNAL_API_KEY` (must match backend `INTERNAL_API_KEY`)

## Security Rules

- Never use `SUPABASE_SERVICE_ROLE_KEY` from OpenClaw.
- Never print the full internal API key in logs/output.
- Prefer running OpenClaw from allowlisted VPS IPs.
- Do not expose `/api/v1/internal/*` to public clients.

## Command Template

```bash
curl -sS -X POST "$FLASHES_API_BASE_URL/api/v1/internal/tattoo/generate-uploaded" \
  -H "Content-Type: application/json" \
  -H "x-internal-api-key: $FLASHES_INTERNAL_API_KEY" \
  -d '{
    "prompt": "minimalist twin koi fish",
    "aspectRatio": 1.0,
    "style": 3,
    "colorStyleId": 0,
    "size": "medium",
    "numberOfImages": 1,
    "shareWithCommunity": true
  }' | jq .
```

For payload fields, constraints, and response shapes, read:
- `references/flashes-payloads.md`
- `references/style-id-map.json` (ID -> style name map)

## Bulk Generation (Script)

Use `scripts/bulk-generate.sh` for batch runs compatible with the backend bulk config shape.

```bash
skills/flashes-openclaw-tiktok/scripts/bulk-generate.sh \
  --config skills/flashes-openclaw-tiktok/assets/bulk-config.example.json
```

The script:
- Loads one config file with `styles[].prompts`, `colorStyles`, `sizes`, `aspectRatios`.
- Chooses random `colorStyleId`, `size`, and `aspectRatio` per prompt (same behavior as backend bulk script).
- Submits a single OpenAI-backed internal batch via `/api/v1/internal/tattoo/bulk-generate`.
- Polls batch status until completion and fetches results.
- Saves a merged run manifest JSON keyed by `customId`.
