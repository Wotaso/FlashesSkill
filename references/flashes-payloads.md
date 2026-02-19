# Flashes Internal API Payloads

## Endpoints

- `POST /api/v1/internal/tattoo/generate`
  Returns base64 image data (`images[].data`) like the normal app route.
- `POST /api/v1/internal/tattoo/generate-uploaded`
  Waits for Cloudflare R2 upload and returns a public image URL in `image.url`.
  This is the preferred endpoint for bulk automation pipelines.
- `POST /api/v1/internal/tattoo/bulk-generate`
  Creates a server-side OpenAI batch from many requests.
- `GET /api/v1/internal/tattoo/bulk-generate/:batchId`
  Returns batch status and request counts.
- `GET /api/v1/internal/tattoo/bulk-generate/:batchId/results?mode=uploaded|base64`
  Returns successful and failed items once output is ready.

All endpoints require:

- Header: `Content-Type: application/json`
- Header: `x-internal-api-key: <INTERNAL_API_KEY>`

## Request Body

```json
{
  "prompt": "minimalist twin koi fish",
  "aspectRatio": 1.0,
  "style": 3,
  "colorStyleId": 0,
  "size": "medium",
  "numberOfImages": 1,
  "referenceImage": "data:image/png;base64,...",
  "shareWithCommunity": true
}
```

## Validation Rules

- `prompt`: string, 3-500 chars
- `aspectRatio`: `null`, `1.0`, `1.5`, or `~0.6667`
- `style`: integer, must be one of:
  `1,2,3,4,5,6,7,8,9,12,13,14,15,17,18,19,20,21,22,23`
- `colorStyleId`: `0` (black & white) or `1` (colorful)
- `size`: `"mini" | "small" | "medium" | "large"`
- `numberOfImages`: `1..4` for `/generate`, but must be `1` for `/generate-uploaded` and `/bulk-generate`
- `shareWithCommunity`: boolean

## Style ID Mapping

Use these style IDs when building payloads/configs:

- `1`  -> `American Traditional`
- `2`  -> `Dotwork`
- `3`  -> `Japanese`
- `4`  -> `Tribal`
- `5`  -> `Realism`
- `6`  -> `Watercolor`
- `7`  -> `Outline`
- `8`  -> `Fine Line`
- `9`  -> `New School`
- `12` -> `Dark Art`
- `13` -> `Chicano`
- `14` -> `Illustrative`
- `15` -> `Micro Realism`
- `17` -> `Blackwork`
- `18` -> `Neo-Traditional`
- `19` -> `Minimal`
- `20` -> `Single Line`
- `21` -> `Geometric`
- `22` -> `Mandala`
- `23` -> `Gothic`

Programmatic map file:
- `references/style-id-map.json`

## Response Shape (Uploaded URL Route)

```json
{
  "success": true,
  "prompt": "minimalist twin koi fish",
  "image": {
    "url": "https://cdbucket.flashes.app/community-designs/hq/....webp",
    "path": "hq/....webp",
    "etag": "abc123",
    "width": 1024,
    "height": 1024,
    "aspectRatio": 1,
    "mimeType": "image/webp"
  }
}
```

## Bulk Config Shape

```json
{
  "styles": [
    {
      "styleId": 1,
      "prompts": ["tiny dagger with rose", "minimal swallow"],
      "colorStyles": [0, 1],
      "sizes": ["small", "medium"],
      "aspectRatios": [1, 1.5, 0.6666666667]
    }
  ],
  "numberOfImages": 1,
  "shareWithCommunity": true,
  "completionWindow": "24h",
  "outputFormat": "webp",
  "outputCompression": 75,
  "quality": "medium",
  "background": "opaque",
  "batchPollIntervalMs": 5000,
  "batchTimeoutMs": 21600000,
  "resultsMode": "uploaded",
  "outputDir": "./bulk-generation-output"
}
```
