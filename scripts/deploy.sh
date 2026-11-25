#!/bin/bash
# Ship the repo to the demo server over SSM and (re)start the compose stack. Dry-run unless --apply.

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

readonly MAX_PAYLOAD_BYTES=90000

function print_usage {
  echo
  echo "Usage: $SCRIPT_NAME [OPTIONS]"
  echo
  echo "Packs docker-compose.yml, litellm/, otel/, apps/ and scripts/ into a tarball,"
  echo "sends it to the server with SSM Run Command, renders .env from SSM parameters"
  echo "and runs docker compose up. No SSH, no inbound port. Dry-run unless --apply."
  echo
  echo "Options:"
  echo
  echo -e "  --instance-id\t\tServer instance id (terraform output instance_id). Required."
  echo -e "  --env-name\t\tenvironment attribute on telemetry. Default: demo."
  echo -e "  --region\t\tAWS region. Default: eu-west-1."
  echo -e "  --prefix\t\tSSM path prefix. Default: /obs-164."
  echo -e "  --apply\t\tActually send and start the stack."
  echo -e "  --log-file\t\tAppend all output to this file as well as the terminal."
  echo -e "  \t\t\tDefault: logs/<UTC timestamp>.log next to this script."
  echo -e "  --no-log-file\t\tTerminal only, write no log file."
  echo -e "  --help\t\tShow this help."
  echo
  echo "Example:"
  echo
  echo "  $SCRIPT_NAME --instance-id i-0123456789abcdef0 --apply"
}

function wait_for_command {
  local readonly region="$1"
  local readonly command_id="$2"
  local readonly instance_id="$3"
  local status=""

  for i in $(seq 1 90); do
    status="$(aws --region "$region" ssm get-command-invocation --command-id "$command_id" \
      --instance-id "$instance_id" --query Status --output text 2>/dev/null || echo Pending)"
    case "$status" in
      Success)
        return 0
        ;;
      Failed|Cancelled|TimedOut)
        return 1
        ;;
    esac
    sleep 10
  done

  log_error "timed out waiting for command $command_id"
  return 1
}

function main {
  local instance_id=""
  local env_name="demo"
  local region="eu-west-1"
  local prefix="/obs-164"
  local apply="false"
  local log_file_arg=""
  local no_log_file="false"

  while [[ $# > 0 ]]; do
    local key="$1"

    case "$key" in
      --instance-id)
        instance_id="$2"
        shift
        ;;
      --env-name)
        env_name="$2"
        shift
        ;;
      --region)
        region="$2"
        shift
        ;;
      --prefix)
        prefix="$2"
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

  assert_not_empty "--instance-id" "$instance_id"
  assert_is_installed "aws"
  assert_is_installed "jq"
  assert_is_installed "tar"
  assert_is_installed "base64"

  init_log_file "$no_log_file" "$log_file_arg"

  local readonly repo_root="$(cd "$SCRIPT_DIR/.." && pwd)"
  local readonly tarball="$(mktemp /tmp/llm-demo.XXXXXX.tgz)"

  tar czf "$tarball" -C "$repo_root" \
    --exclude='scripts/logs' --exclude='__pycache__' --exclude='.DS_Store' \
    --exclude='node_modules' --exclude='apps/coolfix-web/static/otel.js' \
    docker-compose.yml litellm otel apps scripts

  local readonly payload="$(base64 < "$tarball" | tr -d '\n')"
  local readonly size="${#payload}"
  rm -f "$tarball"

  log_info "instance    : $instance_id ($region)"
  log_info "payload     : ${size} bytes base64 (limit ${MAX_PAYLOAD_BYTES})"

  if [[ "$size" -gt "$MAX_PAYLOAD_BYTES" ]]; then
    log_error "payload too large for one SSM command; trim the repo or switch to S3"
    exit 1
  fi

  if [[ "$apply" != "true" ]]; then
    log_info "DRY RUN: would unpack to /opt/llm-demo, render .env (environment=${env_name}), docker compose up -d --build"
    log_info "re-run with --apply to deploy"
    return 0
  fi

  local readonly script="set -e
mkdir -p /opt/llm-demo
echo '${payload}' | base64 -d | tar xz -C /opt/llm-demo
chown -R ubuntu:ubuntu /opt/llm-demo
cd /opt/llm-demo
./scripts/render-env.sh --dir /opt/llm-demo --prefix ${prefix} --region ${region} --env-name ${env_name} --no-log-file
docker compose up -d --build --remove-orphans
docker compose ps"

  local readonly params="$(jq -n --arg s "$script" '{commands: [$s]}')"
  local command_id
  command_id="$(aws --region "$region" ssm send-command --instance-ids "$instance_id" \
    --document-name AWS-RunShellScript --timeout-seconds 900 \
    --parameters "$params" --query Command.CommandId --output text)"

  log_info "command id  : $command_id"

  if wait_for_command "$region" "$command_id" "$instance_id"; then
    log_info "deploy succeeded"
  else
    log_error "deploy failed, output follows"
  fi

  aws --region "$region" ssm get-command-invocation --command-id "$command_id" \
    --instance-id "$instance_id" --query '[StandardOutputContent,StandardErrorContent]' --output text \
    | tail -40 >&2

  local readonly final="$(aws --region "$region" ssm get-command-invocation --command-id "$command_id" \
    --instance-id "$instance_id" --query Status --output text)"
  if [[ "$final" != "Success" ]]; then
    exit 1
  fi
}

main "$@"
