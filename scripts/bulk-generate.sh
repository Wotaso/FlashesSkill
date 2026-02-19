#!/usr/bin/env bash
set -euo pipefail

CONFIG_PATH=""
POLL_INTERVAL_MS_ARG=""
TIMEOUT_MS_ARG=""
RESULTS_MODE_ARG=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --config)
      CONFIG_PATH="${2:-}"
      shift 2
      ;;
    --poll-interval-ms)
      POLL_INTERVAL_MS_ARG="${2:-}"
      shift 2
      ;;
    --timeout-ms)
      TIMEOUT_MS_ARG="${2:-}"
      shift 2
      ;;
    --results-mode)
      RESULTS_MODE_ARG="${2:-}"
      shift 2
      ;;
    -h|--help)
      cat <<'EOF'
Bulk generation helper for Flashes internal OpenClaw batch endpoint.

Usage:
  bulk-generate.sh --config <path-to-json> [--poll-interval-ms <ms>] [--timeout-ms <ms>] [--results-mode uploaded|base64]

Required env:
  FLASHES_API_BASE_URL
  FLASHES_INTERNAL_API_KEY
EOF
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

if [[ -z "$CONFIG_PATH" ]]; then
  echo "--config is required" >&2
  exit 1
fi

if [[ -z "${FLASHES_API_BASE_URL:-}" ]]; then
  echo "FLASHES_API_BASE_URL is required" >&2
  exit 1
fi

if [[ -z "${FLASHES_INTERNAL_API_KEY:-}" ]]; then
  echo "FLASHES_INTERNAL_API_KEY is required" >&2
  exit 1
fi

for cmd in curl jq awk; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Missing required command: $cmd" >&2
    exit 1
  fi
done

if [[ ! -f "$CONFIG_PATH" ]]; then
  echo "Config not found: $CONFIG_PATH" >&2
  exit 1
fi

if ! jq -e '.styles | type == "array"' "$CONFIG_PATH" >/dev/null 2>&1; then
  echo "Invalid config: styles must be an array" >&2
  exit 1
fi

if ! jq -e '.metadata == null or (.metadata | type == "object")' "$CONFIG_PATH" >/dev/null 2>&1; then
  echo "Invalid config: metadata must be an object when provided" >&2
  exit 1
fi

number_of_images="$(jq -r '.numberOfImages // 1' "$CONFIG_PATH")"
if [[ "$number_of_images" != "1" ]]; then
  echo "numberOfImages must be 1 for internal batch generation" >&2
  exit 1
fi

share_with_community="$(jq -r '.shareWithCommunity // false' "$CONFIG_PATH")"
base_output_dir="$(jq -r '.outputDir // "./bulk-generation-output"' "$CONFIG_PATH")"
completion_window="$(jq -r '.completionWindow // "24h"' "$CONFIG_PATH")"
output_format="$(jq -r '.outputFormat // "webp"' "$CONFIG_PATH")"
output_compression="$(jq -r '.outputCompression // 75' "$CONFIG_PATH")"
quality="$(jq -r '.quality // "medium"' "$CONFIG_PATH")"
background="$(jq -r '.background // "opaque"' "$CONFIG_PATH")"
metadata_json="$(jq -c '.metadata // null' "$CONFIG_PATH")"
poll_interval_ms="${POLL_INTERVAL_MS_ARG:-$(jq -r '.batchPollIntervalMs // 5000' "$CONFIG_PATH")}"
timeout_ms="${TIMEOUT_MS_ARG:-$(jq -r '.batchTimeoutMs // 21600000' "$CONFIG_PATH")}"
results_mode="${RESULTS_MODE_ARG:-$(jq -r '.resultsMode // "uploaded"' "$CONFIG_PATH")}"

if [[ "$completion_window" != "24h" ]]; then
  echo "completionWindow must currently be '24h'" >&2
  exit 1
fi

if [[ "$output_format" != "webp" && "$output_format" != "png" && "$output_format" != "jpeg" ]]; then
  echo "outputFormat must be one of: webp, png, jpeg" >&2
  exit 1
fi

if [[ "$quality" != "low" && "$quality" != "medium" && "$quality" != "high" && "$quality" != "auto" ]]; then
  echo "quality must be one of: low, medium, high, auto" >&2
  exit 1
fi

if [[ "$background" != "transparent" && "$background" != "opaque" && "$background" != "auto" ]]; then
  echo "background must be one of: transparent, opaque, auto" >&2
  exit 1
fi

if ! [[ "$output_compression" =~ ^[0-9]+$ ]] || (( output_compression < 0 || output_compression > 100 )); then
  echo "outputCompression must be an integer between 0 and 100" >&2
  exit 1
fi

if ! [[ "$poll_interval_ms" =~ ^[0-9]+$ ]] || (( poll_interval_ms <= 0 )); then
  echo "poll interval must be a positive integer in ms" >&2
  exit 1
fi

if ! [[ "$timeout_ms" =~ ^[0-9]+$ ]] || (( timeout_ms <= 0 )); then
  echo "timeout must be a positive integer in ms" >&2
  exit 1
fi

if [[ "$results_mode" != "uploaded" && "$results_mode" != "base64" ]]; then
  echo "results-mode must be one of: uploaded, base64" >&2
  exit 1
fi

timestamp="$(date +%Y%m%d-%H%M%S)"
run_dir="${base_output_dir%/}/run-$timestamp"
mkdir -p "$run_dir"

manifest_path="$run_dir/manifest.json"
requests_ndjson_path="$run_dir/prepared-requests.ndjson"
requests_json_path="$run_dir/prepared-requests.json"
create_payload_path="$run_dir/batch-create-payload.json"
create_response_path="$run_dir/batch-create-response.json"
status_response_path="$run_dir/batch-status-last.json"
results_response_path="$run_dir/batch-results-response.json"
summary_path="$run_dir/summary.json"

touch "$requests_ndjson_path"

pick_random_json() {
  local query="$1"
  local length
  length="$(jq -r "$query | length" "$CONFIG_PATH")"
  if [[ "$length" == "0" ]]; then
    echo "null"
    return 1
  fi
  local idx=$((RANDOM % length))
  jq -c "$query[$idx]" "$CONFIG_PATH"
}

pick_random_string() {
  local query="$1"
  local length
  length="$(jq -r "$query | length" "$CONFIG_PATH")"
  if [[ "$length" == "0" ]]; then
    echo ""
    return 1
  fi
  local idx=$((RANDOM % length))
  jq -r "$query[$idx]" "$CONFIG_PATH"
}

total_tasks="$(jq -r '[.styles[].prompts | length] | add // 0' "$CONFIG_PATH")"
if [[ "$total_tasks" == "0" ]]; then
  echo "No prompts found in config" >&2
  exit 1
fi

style_count="$(jq -r '.styles | length' "$CONFIG_PATH")"
completed=0
request_counter=0

echo "Preparing bulk generation: $total_tasks tasks"
echo "Output directory: $run_dir"
echo "Result mode: $results_mode"
echo "Poll interval: ${poll_interval_ms}ms"
echo "Timeout: ${timeout_ms}ms"

for ((style_idx=0; style_idx<style_count; style_idx++)); do
  style_id="$(jq -r ".styles[$style_idx].styleId" "$CONFIG_PATH")"
  prompt_count="$(jq -r ".styles[$style_idx].prompts | length" "$CONFIG_PATH")"

  if [[ "$prompt_count" == "0" ]]; then
    continue
  fi

  for ((prompt_idx=0; prompt_idx<prompt_count; prompt_idx++)); do
    completed=$((completed + 1))
    request_counter=$((request_counter + 1))
    prompt="$(jq -r ".styles[$style_idx].prompts[$prompt_idx]" "$CONFIG_PATH")"
    color_style_id="$(pick_random_json ".styles[$style_idx].colorStyles")"
    size="$(pick_random_string ".styles[$style_idx].sizes")"
    aspect_ratio="$(pick_random_json ".styles[$style_idx].aspectRatios")"
    custom_id="oc_${timestamp}_${request_counter}"

    if [[ -z "$size" ]]; then
      echo "Style $style_id has empty sizes[]; skipping prompt: $prompt" >&2
      continue
    fi

    request_line="$(
      jq -n \
        --arg prompt "$prompt" \
        --arg customId "$custom_id" \
        --arg size "$size" \
        --argjson style "$style_id" \
        --argjson colorStyleId "$color_style_id" \
        --argjson aspectRatio "$aspect_ratio" \
        --argjson numberOfImages "$number_of_images" \
        --argjson shareWithCommunity "$share_with_community" \
        '{
          customId: $customId,
          prompt: $prompt,
          aspectRatio: $aspectRatio,
          style: $style,
          colorStyleId: $colorStyleId,
          size: $size,
          numberOfImages: $numberOfImages,
          shareWithCommunity: $shareWithCommunity
        }'
    )"

    echo "[$completed/$total_tasks] prepared customId=$custom_id style=$style_id size=$size prompt=\"$prompt\""
    echo "$request_line" >> "$requests_ndjson_path"
  done
done

jq -s '.' "$requests_ndjson_path" > "$requests_json_path"
prepared_count="$(jq -r 'length' "$requests_json_path")"
if [[ "$prepared_count" == "0" ]]; then
  echo "No valid requests prepared from config" >&2
  exit 1
fi
echo "Prepared requests: $prepared_count"

jq -n \
  --slurpfile requests "$requests_json_path" \
  --arg completionWindow "$completion_window" \
  --arg outputFormat "$output_format" \
  --argjson outputCompression "$output_compression" \
  --arg quality "$quality" \
  --arg background "$background" \
  --argjson metadata "$metadata_json" \
  '{
    requests: $requests[0],
    completionWindow: $completionWindow,
    outputFormat: $outputFormat,
    outputCompression: $outputCompression,
    quality: $quality,
    background: $background
  } + (if $metadata == null then {} else { metadata: $metadata } end)' > "$create_payload_path"

echo "Submitting OpenAI batch via internal endpoint..."
create_response="$(
  curl -sS -X POST "${FLASHES_API_BASE_URL%/}/api/v1/internal/tattoo/bulk-generate" \
    -H "Content-Type: application/json" \
    -H "x-internal-api-key: ${FLASHES_INTERNAL_API_KEY}" \
    --data-binary "@${create_payload_path}"
)"

if ! echo "$create_response" | jq -e . >/dev/null 2>&1; then
  echo "$create_response" > "$run_dir/create-response.raw.txt"
  echo "Batch creation failed: non-JSON response" >&2
  exit 1
fi

echo "$create_response" > "$create_response_path"

create_success="$(jq -r '.success // false' "$create_response_path")"
if [[ "$create_success" != "true" ]]; then
  echo "Batch creation failed: $(jq -r '.error // "unknown error"' "$create_response_path")" >&2
  exit 1
fi

batch_id="$(jq -r '.batch.id // empty' "$create_response_path")"
if [[ -z "$batch_id" ]]; then
  echo "Batch creation failed: missing batch id" >&2
  exit 1
fi

echo "Batch created: $batch_id"

poll_sleep_seconds="$(awk "BEGIN { printf \"%.3f\", $poll_interval_ms / 1000 }")"
timeout_seconds=$((timeout_ms / 1000))
start_epoch="$(date +%s)"
terminal_status=0

while true; do
  status_response="$(
    curl -sS -X GET "${FLASHES_API_BASE_URL%/}/api/v1/internal/tattoo/bulk-generate/${batch_id}" \
      -H "x-internal-api-key: ${FLASHES_INTERNAL_API_KEY}"
  )"

  if ! echo "$status_response" | jq -e . >/dev/null 2>&1; then
    echo "Failed to parse status response; retrying..." >&2
    sleep "$poll_sleep_seconds"
    continue
  fi

  echo "$status_response" > "$status_response_path"
  status_success="$(jq -r '.success // false' "$status_response_path")"
  if [[ "$status_success" != "true" ]]; then
    echo "Failed to fetch batch status: $(jq -r '.error // "unknown error"' "$status_response_path")" >&2
    sleep "$poll_sleep_seconds"
    continue
  fi

  batch_status="$(jq -r '.batch.status // "unknown"' "$status_response_path")"
  completed_count="$(jq -r '.batch.requestCounts.completed // 0' "$status_response_path")"
  failed_count="$(jq -r '.batch.requestCounts.failed // 0' "$status_response_path")"
  total_count="$(jq -r '.batch.requestCounts.total // 0' "$status_response_path")"
  echo "Batch status: $batch_status (${completed_count}+${failed_count}/${total_count})"

  case "$batch_status" in
    completed|failed|expired|cancelled)
      terminal_status=1
      break
      ;;
  esac

  elapsed_seconds=$(( $(date +%s) - start_epoch ))
  if (( elapsed_seconds >= timeout_seconds )); then
    echo "Timeout reached while waiting for batch completion (${timeout_ms}ms)" >&2
    exit 1
  fi

  sleep "$poll_sleep_seconds"
done

if (( terminal_status != 1 )); then
  echo "Batch polling ended unexpectedly" >&2
  exit 1
fi

echo "Fetching batch results..."
max_results_attempts=30
results_attempt=0

while true; do
  results_attempt=$((results_attempt + 1))
  results_response="$(
    curl -sS -X GET "${FLASHES_API_BASE_URL%/}/api/v1/internal/tattoo/bulk-generate/${batch_id}/results?mode=${results_mode}&outputFormat=${output_format}" \
      -H "x-internal-api-key: ${FLASHES_INTERNAL_API_KEY}"
  )"

  if ! echo "$results_response" | jq -e . >/dev/null 2>&1; then
    if (( results_attempt >= max_results_attempts )); then
      echo "Failed to parse results response after ${results_attempt} attempts" >&2
      exit 1
    fi
    sleep "$poll_sleep_seconds"
    continue
  fi

  echo "$results_response" > "$results_response_path"
  results_success="$(jq -r '.success // false' "$results_response_path")"
  if [[ "$results_success" == "true" ]]; then
    break
  fi

  results_error="$(jq -r '.error // ""' "$results_response_path")"
  if [[ "$results_error" == "Batch output is not ready yet" && "$results_attempt" -lt "$max_results_attempts" ]]; then
    sleep "$poll_sleep_seconds"
    continue
  fi

  echo "Failed to fetch batch results: $results_error" >&2
  exit 1
done

jq -n \
  --argfile create "$create_response_path" \
  --argfile results "$results_response_path" \
  '
  ($results.successful // []) as $successful
  | ($results.failed // []) as $failed
  | ($successful | map({key: .customId, value: .}) | from_entries) as $successfulById
  | ($failed | map({key: .customId, value: .}) | from_entries) as $failedById
  | ($create.requestMappings // []) as $mappings
  | [
      $mappings[] as $req
      | ($successfulById[$req.customId]) as $ok
      | ($failedById[$req.customId]) as $ko
      | if $ok != null then
          {
            success: true,
            customId: $req.customId,
            prompt: $req.prompt,
            style: $req.style,
            colorStyleId: $req.colorStyleId,
            size: $req.size,
            aspectRatio: $req.aspectRatio,
            shareWithCommunity: $req.shareWithCommunity,
            requestId: $ok.requestId,
            statusCode: $ok.statusCode,
            usage: $ok.usage,
            image: $ok.image
          }
        elif $ko != null then
          {
            success: false,
            customId: $req.customId,
            prompt: $req.prompt,
            style: $req.style,
            colorStyleId: $req.colorStyleId,
            size: $req.size,
            aspectRatio: $req.aspectRatio,
            shareWithCommunity: $req.shareWithCommunity,
            requestId: $ko.requestId,
            statusCode: $ko.statusCode,
            errorCode: $ko.errorCode,
            error: $ko.error
          }
        else
          {
            success: false,
            customId: $req.customId,
            prompt: $req.prompt,
            style: $req.style,
            colorStyleId: $req.colorStyleId,
            size: $req.size,
            aspectRatio: $req.aspectRatio,
            shareWithCommunity: $req.shareWithCommunity,
            error: "No output entry for customId"
          }
        end
    ]' > "$manifest_path"

jq -n \
  --argfile create "$create_response_path" \
  --argfile status "$status_response_path" \
  --argfile results "$results_response_path" \
  --arg manifestPath "$manifest_path" \
  '{
    batchId: ($create.batch.id // null),
    status: ($status.batch.status // null),
    mode: ($results.mode // null),
    totalRequests: ($create.requestMappings | length),
    successfulRequests: (($results.successful // []) | length),
    failedRequests: (($results.failed // []) | length),
    manifestPath: $manifestPath,
    outputFiles: {
      createPayload: "'$create_payload_path'",
      createResponse: "'$create_response_path'",
      statusLast: "'$status_response_path'",
      resultsResponse: "'$results_response_path'"
    }
  }' > "$summary_path"

success_count="$(jq -r '[.[] | select(.success == true)] | length' "$manifest_path")"
failure_count="$(jq -r '[.[] | select(.success != true)] | length' "$manifest_path")"

echo
echo "Bulk generation finished"
echo "Batch ID: $batch_id"
echo "Success: $success_count"
echo "Failed:  $failure_count"
echo "Manifest: $manifest_path"
echo "Summary:  $summary_path"
