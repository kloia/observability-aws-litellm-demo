#!/bin/bash
# Turn CloudWatch Transaction Search on (or back off) so X-Ray's OTLP endpoint accepts W3C trace ids.
# Dry-run unless --apply. Account-wide setting: spans go to the aws/spans log group.

set -e

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_NAME="$(basename "$0")"
readonly LOG_DIR="${SCRIPT_DIR}/logs"
readonly POLICY_NAME="TransactionSearchXRayAccess"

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

function print_usage {
  echo
  echo "Usage: $SCRIPT_NAME [OPTIONS]"
  echo
  echo "Enable CloudWatch Transaction Search: a log resource policy for X-Ray, trace segments to"
  echo "CloudWatch Logs, and 100% span indexing. Dry-run unless --apply."
  echo
  echo "Options:"
  echo
  echo -e "  --region\t\tAWS region. Optional. Default: eu-west-1."
  echo -e "  --sampling\t\tIndexing percentage 0-100. Optional. Default: 100."
  echo -e "  --apply\t\tMake the change. Without it nothing is changed."
  echo -e "  --rollback\t\tUndo: segments back to X-Ray, indexing 0%. The log policy and"
  echo -e "  \t\t\tthe aws/spans log group stay."
  echo -e "  --log-file\t\tAppend all output to this file as well as the terminal."
  echo -e "  \t\t\tDefault: logs/<UTC timestamp>.log next to this script."
  echo -e "  --no-log-file\t\tTerminal only, write no log file."
  echo
  echo "Example:"
  echo
  echo "  $SCRIPT_NAME                 # show what would change"
  echo "  $SCRIPT_NAME --apply"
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

function build_policy {
  local readonly region="$1"
  local readonly account="$2"

  cat <<POLICY
{"Version":"2012-10-17","Statement":[{"Sid":"${POLICY_NAME}","Effect":"Allow","Principal":{"Service":"xray.amazonaws.com"},"Action":"logs:PutLogEvents","Resource":["arn:aws:logs:${region}:${account}:log-group:aws/spans:*","arn:aws:logs:${region}:${account}:log-group:/aws/application-signals/data:*"],"Condition":{"ArnLike":{"aws:SourceArn":"arn:aws:xray:${region}:${account}:*"},"StringEquals":{"aws:SourceAccount":"${account}"}}}]}
POLICY
}

function show_state {
  log_info "segment destination : $(aws xray get-trace-segment-destination --query '[Destination,Status]' --output text)"
  log_info "indexing (Default)  : $(aws xray get-indexing-rules --query 'IndexingRules[?Name==`Default`].Rule.Probabilistic.DesiredSamplingPercentage' --output text)%"
}

function main {
  local region="eu-west-1"
  local sampling="100"
  local apply="false"
  local rollback="false"
  local log_file_arg=""
  local no_log_file="false"

  while [[ $# > 0 ]]; do
    local key="$1"

    case "$key" in
      --region)
        region="$2"
        shift
        ;;
      --sampling)
        sampling="$2"
        shift
        ;;
      --apply)
        apply="true"
        ;;
      --rollback)
        rollback="true"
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

  if [[ "$no_log_file" != "true" ]]; then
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
  fi

  assert_not_empty "--region" "$region"
  assert_not_empty "--sampling" "$sampling"
  assert_is_installed "aws"

  if ! [[ "$sampling" =~ ^[0-9]+$ ]] || (( sampling > 100 )); then
    log_error "--sampling must be a whole number from 0 to 100"
    exit 1
  fi

  export AWS_DEFAULT_REGION="$region"

  local account
  account=$(aws sts get-caller-identity --query Account --output text)
  assert_not_empty "account id (is the AWS session valid?)" "$account"

  log_info "region      : $region"
  log_info "mode        : $([[ "$rollback" == "true" ]] && echo rollback || echo enable)$([[ "$apply" == "true" ]] || echo ' (dry-run, pass --apply to change)')"
  log_info "state before:"
  show_state

  local destination="CloudWatchLogs"
  if [[ "$rollback" == "true" ]]; then
    destination="XRay"
    sampling="0"
  fi

  if [[ "$apply" != "true" ]]; then
    [[ "$rollback" == "true" ]] || log_info "would put log resource policy '${POLICY_NAME}' for xray.amazonaws.com on aws/spans"
    log_info "would set segment destination to ${destination}"
    log_info "would set Default indexing rule to ${sampling}%"
    return 0
  fi

  if [[ "$rollback" != "true" ]]; then
    log_info "putting log resource policy '${POLICY_NAME}'"
    aws logs put-resource-policy --policy-name "$POLICY_NAME" \
      --policy-document "$(build_policy "$region" "$account")" > /dev/null
  fi

  log_info "setting segment destination to ${destination}"
  aws xray update-trace-segment-destination --destination "$destination" > /dev/null

  log_info "setting Default indexing rule to ${sampling}%"
  aws xray update-indexing-rule --name Default \
    --rule "{\"Probabilistic\":{\"DesiredSamplingPercentage\":${sampling}}}" > /dev/null

  log_info "state after:"
  show_state
  log_warn "the destination can take a few minutes to turn ACTIVE; re-run without --apply to check"
}

main "$@"
