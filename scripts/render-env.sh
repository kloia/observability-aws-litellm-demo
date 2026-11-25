#!/bin/bash
# Server-side: build .env for docker compose from SSM Parameter Store (instance role).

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
  echo "Reads the demo parameters from SSM with the instance role and writes"
  echo "<dir>/.env with mode 600. Run on the server."
  echo
  echo "Options:"
  echo
  echo -e "  --dir\t\t\tDeploy directory. Default: /opt/llm-demo."
  echo -e "  --prefix\t\tSSM path prefix. Default: /obs-164."
  echo -e "  --region\t\tAWS region. Default: eu-west-1."
  echo -e "  --env-name\t\tValue of the environment attribute on all telemetry. Default: demo."
  echo -e "  --log-file\t\tAppend all output to this file as well as the terminal."
  echo -e "  \t\t\tDefault: logs/<UTC timestamp>.log next to this script."
  echo -e "  --no-log-file\t\tTerminal only, write no log file."
  echo -e "  --help\t\tShow this help."
  echo
  echo "Example:"
  echo
  echo "  $SCRIPT_NAME --env-name staging"
}

function get_param {
  local readonly region="$1"
  local readonly name="$2"

  aws --region "$region" ssm get-parameter --name "$name" --with-decryption \
    --query Parameter.Value --output text
}

function main {
  local dir="/opt/llm-demo"
  local prefix="/obs-164"
  local region="eu-west-1"
  local env_name="demo"
  local log_file_arg=""
  local no_log_file="false"

  while [[ $# > 0 ]]; do
    local key="$1"

    case "$key" in
      --dir)
        dir="$2"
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
      --env-name)
        env_name="$2"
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

  assert_not_empty "--dir" "$dir"
  assert_is_installed "aws"

  init_log_file "$no_log_file" "$log_file_arg"

  local endpoint
  local agent_key
  local master_key
  endpoint="$(get_param "$region" "${prefix}/instana-otlp-endpoint")"
  agent_key="$(get_param "$region" "${prefix}/instana-agent-key")"
  master_key="$(get_param "$region" "${prefix}/litellm-master-key")"
  local amp_url
  amp_url="$(get_param "$region" "${prefix}/amp-remote-write-url")"

  assert_not_empty "${prefix}/instana-otlp-endpoint" "$endpoint"
  assert_not_empty "${prefix}/instana-agent-key" "$agent_key"
  assert_not_empty "${prefix}/litellm-master-key" "$master_key"
  assert_not_empty "${prefix}/amp-remote-write-url" "$amp_url"

  # Stable, so a redeploy never changes the password of the existing database volume.
  local readonly db_password="$(printf '%s' "$master_key" | sha256sum | cut -c1-32)"

  local readonly coolfix_db_password="$(printf 'coolfix:%s' "$master_key" | sha256sum | cut -c1-32)"

  # The Instana agent (host network) binds the host's own address, not the Docker gateway.
  local readonly host_ip="$(hostname -I | awk '{print $1}')"
  assert_not_empty "host ip" "$host_ip"

  umask 077
  {
    echo "AWS_REGION=${region}"
    echo "DEPLOY_ENV=${env_name}"
    echo "LITELLM_MASTER_KEY=${master_key}"
    echo "INSTANA_OTLP_ENDPOINT=${endpoint}"
    echo "INSTANA_AGENT_KEY=${agent_key}"
    echo "HOST_IP=${host_ip}"
    echo "POSTGRES_PASSWORD=${db_password}"
    echo "COOLFIX_DB_PASSWORD=${coolfix_db_password}"
    echo "AMP_REMOTE_WRITE_URL=${amp_url}"
  } > "${dir}/.env"

  log_info "wrote ${dir}/.env (mode 600), environment=${env_name}, endpoint=${endpoint}"
}

main "$@"
