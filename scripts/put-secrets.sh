#!/bin/bash
# Store the Instana OTLP endpoint and agent key, and a LiteLLM master key, in SSM Parameter Store. Dry-run unless --apply.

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
  echo "Writes /<prefix>/instana-otlp-endpoint, /<prefix>/instana-agent-key and"
  echo "/<prefix>/litellm-master-key as SSM parameters. The agent key is read from an"
  echo "environment variable so it never appears in argv or shell history."
  echo "The master key is generated once and left alone if it already exists."
  echo "Dry-run unless --apply is given."
  echo
  echo "Options:"
  echo
  echo -e "  --instana-endpoint\t\tInstana OTLP host:port, e.g. otlp-<env>-saas.instana.io:4317. Required."
  echo -e "  --key-env\t\t\tName of the env var holding the agent key. Default: INSTANA_AGENT_KEY."
  echo -e "  --prefix\t\t\tSSM path prefix. Default: /obs-164."
  echo -e "  --region\t\t\tAWS region. Default: eu-west-1."
  echo -e "  --apply\t\t\tActually write the parameters."
  echo -e "  --log-file\t\tAppend all output to this file as well as the terminal."
  echo -e "  \t\t\tDefault: logs/<UTC timestamp>.log next to this script."
  echo -e "  --no-log-file\t\tTerminal only, write no log file."
  echo -e "  --help\t\tShow this help."
  echo
  echo "Example:"
  echo
  echo "  read -rs INSTANA_AGENT_KEY && export INSTANA_AGENT_KEY"
  echo "  $SCRIPT_NAME --instana-endpoint otlp-<env>-saas.instana.io:4317 --apply"
}

function put_param {
  local readonly region="$1"
  local readonly name="$2"
  local readonly value="$3"

  aws --region "$region" ssm put-parameter --name "$name" --type SecureString \
    --overwrite --value "$value" > /dev/null
}

function param_exists {
  local readonly region="$1"
  local readonly name="$2"

  aws --region "$region" ssm get-parameter --name "$name" > /dev/null 2>&1
}

function main {
  local endpoint=""
  local key_env="INSTANA_AGENT_KEY"
  local prefix="/obs-164"
  local region="eu-west-1"
  local apply="false"
  local log_file_arg=""
  local no_log_file="false"

  while [[ $# > 0 ]]; do
    local key="$1"

    case "$key" in
      --instana-endpoint)
        endpoint="$2"
        shift
        ;;
      --key-env)
        key_env="$2"
        shift
        ;;
      --prefix)
        prefix="$2"
        shift
        ;;
      --region)
        region="$2"
        shift
        ;;
      --apply)
        apply="true"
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

  assert_not_empty "--instana-endpoint" "$endpoint"
  assert_not_empty "--key-env" "$key_env"
  assert_is_installed "aws"
  assert_is_installed "openssl"

  if [[ "$apply" == "true" ]]; then
    init_log_file "$no_log_file" "$log_file_arg"
  fi

  local readonly agent_key="${!key_env}"
  assert_not_empty "env var $key_env" "$agent_key"

  log_info "region      : $region"
  log_info "prefix      : $prefix"
  log_info "endpoint    : $endpoint"
  log_info "agent key   : read from \$$key_env (${#agent_key} chars)"

  if [[ "$apply" != "true" ]]; then
    log_info "DRY RUN: would write ${prefix}/instana-otlp-endpoint and ${prefix}/instana-agent-key"
    if param_exists "$region" "${prefix}/litellm-master-key"; then
      log_info "DRY RUN: ${prefix}/litellm-master-key exists and would be kept"
    else
      log_info "DRY RUN: would generate ${prefix}/litellm-master-key"
    fi
    log_info "re-run with --apply to write"
    return 0
  fi

  put_param "$region" "${prefix}/instana-otlp-endpoint" "$endpoint"
  log_info "wrote ${prefix}/instana-otlp-endpoint"

  put_param "$region" "${prefix}/instana-agent-key" "$agent_key"
  log_info "wrote ${prefix}/instana-agent-key"

  if param_exists "$region" "${prefix}/litellm-master-key"; then
    log_info "${prefix}/litellm-master-key already exists, kept"
  else
    put_param "$region" "${prefix}/litellm-master-key" "sk-$(openssl rand -hex 24)"
    log_info "generated ${prefix}/litellm-master-key"
  fi

  log_info "done"
}

main "$@"
