#!/bin/bash
# Server-side: measure latency through LiteLLM for a model (use mock to isolate proxy overhead).

set -e

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_NAME="$(basename "$0")"
readonly LOG_DIR="${SCRIPT_DIR}/logs"

# Set in main once --log-file is known. Empty means terminal only.
LOG_FILE=""

function log {
  local readonly level="$1"
  local readonly message="$2"
  local readonly timestamp=$(date +"%Y-%m-%d %H:%M:%S")
  local readonly line="${timestamp} [${level}] [$SCRIPT_NAME] ${message}"

  >&2 echo -e "$line"

  if [[ -n "$LOG_FILE" ]]; then
    echo -e "$line" >> "$LOG_FILE"
  fi
}

function log_info {
  local readonly message="$1"
  log "INFO" "$message"
}

function log_warn {
  local readonly message="$1"
  log "WARN" "$message"
}

function log_error {
  local readonly message="$1"
  log "ERROR" "$message"
}

function assert_not_empty {
  local readonly arg_name="$1"
  local readonly arg_value="$2"

  if [[ -z "$arg_value" ]]; then
    log_error "The value for '$arg_name' cannot be empty"
    print_usage
    exit 1
  fi
}

function assert_is_installed {
  local readonly name="$1"

  if [[ ! $(command -v ${name}) ]]; then
    log_error "The binary '$name' is required by this script but is not installed or in the system's PATH."
    exit 1
  fi
}

function init_log_file {
  local readonly no_log_file="$1"
  local readonly log_file_arg="$2"

  if [[ "$no_log_file" == "true" ]]; then
    return 0
  fi

  local candidate=""
  if [[ -n "$log_file_arg" ]]; then
    candidate="$log_file_arg"
  else
    mkdir -p "$LOG_DIR"
    candidate="${LOG_DIR}/$(date -u +"%Y%m%dT%H%M%SZ").log"
  fi

  if ! touch "$candidate" 2>/dev/null; then
    log_error "cannot write to log file '$candidate'"
    exit 1
  fi

  LOG_FILE="$candidate"
  log_info "log file    : $LOG_FILE"
}

function print_usage {
  echo
  echo "Usage: $SCRIPT_NAME [OPTIONS]"
  echo
  echo "Sends N chat completions with C in flight and prints avg/p50/p95/p99 total time"
  echo "and the error count. With --model mock Bedrock is not called, so the numbers are"
  echo "the proxy plus telemetry overhead only."
  echo
  echo "Options:"
  echo
  echo -e "  --model\t\tModel name from litellm/config.yaml. Default: mock."
  echo -e "  --requests\t\tTotal requests. Default: 200."
  echo -e "  --concurrency\t\tParallel requests. Default: 10."
  echo -e "  --dir\t\t\tDeploy directory. Default: /opt/llm-demo."
  echo -e "  --log-file\t\tAppend all output to this file as well as the terminal."
  echo -e "  \t\t\tDefault: logs/<UTC timestamp>.log next to this script."
  echo -e "  --no-log-file\t\tTerminal only, write no log file."
  echo -e "  --help\t\tShow this help."
  echo
  echo "Example:"
  echo
  echo "  $SCRIPT_NAME --model mock --requests 500 --concurrency 20"
}

function main {
  local model="mock"
  local requests="200"
  local concurrency="10"
  local dir="/opt/llm-demo"
  local log_file_arg=""
  local no_log_file="false"

  while [[ $# > 0 ]]; do
    local key="$1"

    case "$key" in
      --model)
        model="$2"
        shift
        ;;
      --requests)
        requests="$2"
        shift
        ;;
      --concurrency)
        concurrency="$2"
        shift
        ;;
      --dir)
        dir="$2"
        shift
        ;;
      --log-file)
        log_file_arg="$2"
        shift
        ;;
      --no-log-file)
        no_log_file="true"
        ;;
      --help)
        print_usage
        exit
        ;;
      *)
        log_error "Unrecognized argument: $key"
        print_usage
        exit 1
        ;;
    esac

    shift
  done

  assert_not_empty "--model" "$model"
  assert_is_installed "curl"
  assert_is_installed "awk"
  assert_is_installed "xargs"

  init_log_file "$no_log_file" "$log_file_arg"

  local readonly master_key="$(grep '^LITELLM_MASTER_KEY=' "${dir}/.env" | cut -d= -f2-)"
  assert_not_empty "LITELLM_MASTER_KEY in ${dir}/.env" "$master_key"

  local readonly out="$(mktemp)"
  local readonly body="{\"model\":\"${model}\",\"max_tokens\":20,\"messages\":[{\"role\":\"user\",\"content\":\"say ok\"}]}"

  log_info "model=${model} requests=${requests} concurrency=${concurrency}"

  export master_key body
  seq 1 "$requests" | xargs -P "$concurrency" -I{} \
    curl -s -m 120 -o /dev/null -w '%{http_code} %{time_total}\n' \
    http://127.0.0.1:4000/v1/chat/completions \
    -H "Authorization: Bearer ${master_key}" -H 'Content-Type: application/json' \
    -d "$body" > "$out"

  local readonly errors="$(awk '$1 != 200 {n++} END {print n+0}' "$out")"
  local readonly stats="$(awk '$1 == 200 {print $2}' "$out" | sort -n | awk '
    function pct(q,   i) {
      i = int(NR * q)
      if (i < NR * q) i++
      if (i < 1) i = 1
      return a[i]
    }
    { a[NR] = $1; s += $1 }
    END {
      if (NR == 0) { print "no successful requests"; exit }
      printf "n=%d avg=%.3fs p50=%.3fs p95=%.3fs p99=%.3fs", NR, s / NR, pct(0.50), pct(0.95), pct(0.99)
    }')"

  log_info "result      : ${stats}"
  log_info "errors      : ${errors}"
  rm -f "$out"

  if [[ "$errors" != "0" ]]; then
    exit 1
  fi
}

main "$@"
