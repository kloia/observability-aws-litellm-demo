#!/bin/bash
# Server-side read-only checks of the running stack. Non-zero exit if a check fails.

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
  echo "Checks containers, the LiteLLM health endpoint, a mock completion, optionally a"
  echo "Bedrock completion, and the collector's recent export errors. Read-only."
  echo "Collector log lines older than --since are ignored on purpose."
  echo
  echo "Options:"
  echo
  echo -e "  --dir\t\t\tDeploy directory. Default: /opt/llm-demo."
  echo -e "  --since\t\tHow far back to read collector logs. Default: 10m."
  echo -e "  --skip-bedrock\tSkip the call that reaches Bedrock."
  echo -e "  --log-file\t\tAppend all output to this file as well as the terminal."
  echo -e "  \t\t\tDefault: logs/<UTC timestamp>.log next to this script."
  echo -e "  --no-log-file\t\tTerminal only, write no log file."
  echo -e "  --help\t\tShow this help."
  echo
  echo "Example:"
  echo
  echo "  $SCRIPT_NAME --since 5m"
}

function complete {
  local readonly master_key="$1"
  local readonly model="$2"

  curl -s -m 60 -o /dev/null -w '%{http_code}' http://127.0.0.1:4000/v1/chat/completions \
    -H "Authorization: Bearer ${master_key}" -H 'Content-Type: application/json' \
    -d "{\"model\":\"${model}\",\"max_tokens\":10,\"messages\":[{\"role\":\"user\",\"content\":\"say ok\"}]}"
}

function main {
  local dir="/opt/llm-demo"
  local since="10m"
  local skip_bedrock="false"
  local log_file_arg=""
  local no_log_file="false"

  while [[ $# > 0 ]]; do
    local key="$1"

    case "$key" in
      --dir)
        dir="$2"
        shift
        ;;
      --since)
        since="$2"
        shift
        ;;
      --skip-bedrock)
        skip_bedrock="true"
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

  assert_not_empty "--dir" "$dir"
  assert_is_installed "docker"
  assert_is_installed "curl"

  init_log_file "$no_log_file" "$log_file_arg"

  cd "$dir"
  local failures=0
  local readonly master_key="$(grep '^LITELLM_MASTER_KEY=' .env | cut -d= -f2-)"
  assert_not_empty "LITELLM_MASTER_KEY in .env" "$master_key"

  local service
  for service in litellm otel-collector open-webui summarizer tool-agent; do
    if [[ "$(docker compose ps --status running --services | grep -c "^${service}$")" == "1" ]]; then
      log_info "OK    container $service running"
    else
      log_error "FAIL  container $service not running"
      failures=$((failures + 1))
    fi
  done

  local code
  code="$(curl -s -m 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:4000/health/liveliness || true)"
  if [[ "$code" == "200" ]]; then
    log_info "OK    litellm liveliness 200"
  else
    log_error "FAIL  litellm liveliness returned '$code'"
    failures=$((failures + 1))
  fi

  code="$(complete "$master_key" mock || true)"
  if [[ "$code" == "200" ]]; then
    log_info "OK    mock completion 200"
  else
    log_error "FAIL  mock completion returned '$code'"
    failures=$((failures + 1))
  fi

  if [[ "$skip_bedrock" != "true" ]]; then
    code="$(complete "$master_key" haiku || true)"
    if [[ "$code" == "200" ]]; then
      log_info "OK    bedrock (haiku) completion 200"
    else
      log_error "FAIL  bedrock (haiku) completion returned '$code'"
      failures=$((failures + 1))
    fi
  fi

  local readonly errors="$(docker compose logs --since "$since" otel-collector 2>&1 | grep -ciE 'error|failed|refused|unauthenticated' || true)"
  if [[ "$errors" == "0" ]]; then
    log_info "OK    collector: no error lines in the last $since"
  else
    log_warn "WARN  collector: $errors error-like lines in the last $since (docker compose logs --since $since otel-collector)"
    failures=$((failures + 1))
  fi

  if [[ "$failures" -gt 0 ]]; then
    log_error "$failures check(s) failed"
    exit 1
  fi

  log_info "all checks passed"
}

main "$@"
