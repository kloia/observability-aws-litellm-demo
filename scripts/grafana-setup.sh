#!/bin/bash
# Add the AMP and X-Ray data sources and import the dashboards into the Grafana workspace. Dry-run unless --apply.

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
  echo "Creates a short-lived Grafana service account and token with the AWS CLI, adds the"
  echo "Amazon Managed Prometheus and X-Ray data sources, imports every dashboards/grafana-*.json, then deletes the"
  echo "service account (its token goes with it). The token is never printed."
  echo "Dry-run unless --apply."
  echo
  echo "Options:"
  echo
  echo -e "  --workspace-id\t\tGrafana workspace id (terraform output grafana_workspace_id). Required."
  echo -e "  --amp-endpoint\t\tAMP query endpoint (terraform output amp_endpoint). Required."
  echo -e "  --region\t\t\tAWS region. Default: eu-west-1."
  echo -e "  --dashboards-dir\t\tFolder with grafana-*.json dashboards. Default: dashboards/."
  echo -e "  --install-xray-plugin\tTurn plugin management on, install the X-Ray data source plugin, turn it off again."
  echo -e "  --apply\t\t\tActually change the workspace."
  echo -e "  --log-file\t\tAppend all output to this file as well as the terminal."
  echo -e "  \t\t\tDefault: logs/<UTC timestamp>.log next to this script."
  echo -e "  --no-log-file\t\tTerminal only, write no log file."
  echo -e "  --help\t\tShow this help."
  echo
  echo "Example:"
  echo
  echo "  $SCRIPT_NAME --workspace-id g-0123456789 --amp-endpoint https://aps-workspaces.eu-west-1.amazonaws.com/workspaces/ws-xxx/ --apply"
}

function grafana_api {
  local readonly token="$1"
  local readonly method="$2"
  local readonly url="$3"
  local readonly body="$4"

  # The token goes in through stdin, so it never shows up in the process list.
  printf 'header = "Authorization: Bearer %s"\n' "$token" | curl -s -m 30 -K - -X "$method" "$url" \
    -H 'Content-Type: application/json' ${body:+-d "$body"}
}

# The workspace blocks plugin installs by default (pluginAdminEnabled=false); it is on only for the install.
function set_plugin_admin {
  local readonly region="$1"
  local readonly workspace_id="$2"
  local readonly enabled="$3"

  aws --region "$region" grafana update-workspace-configuration --workspace-id "$workspace_id" \
    --configuration "{\"plugins\":{\"pluginAdminEnabled\":${enabled}}}"

  local status=""
  for i in $(seq 1 30); do
    sleep 10
    status="$(aws --region "$region" grafana describe-workspace --workspace-id "$workspace_id" \
      --query workspace.status --output text)"
    if [[ "$status" == "ACTIVE" ]]; then
      log_info "pluginAdminEnabled=${enabled}, workspace ACTIVE"
      return 0
    fi
  done

  log_error "workspace did not return to ACTIVE after the configuration change (status $status)"
  return 1
}

function install_xray_plugin {
  local readonly token="$1"
  local readonly base="$2"
  local readonly region="$3"
  local readonly workspace_id="$4"

  set_plugin_admin "$region" "$workspace_id" true
  local reply
  reply="$(grafana_api "$token" POST "${base}/api/plugins/grafana-x-ray-datasource/install" '{}')"
  log_info "x-ray plugin install: $(echo "$reply" | jq -r '.message // "no message"')"
  set_plugin_admin "$region" "$workspace_id" false
}

function upsert_datasource {
  local readonly token="$1"
  local readonly base="$2"
  local readonly name="$3"
  local readonly body="$4"

  local existing_uid
  existing_uid="$(grafana_api "$token" GET "${base}/api/datasources/name/${name}" "" | jq -r '.uid // empty')"

  local reply
  if [[ -n "$existing_uid" ]]; then
    reply="$(grafana_api "$token" PUT "${base}/api/datasources/uid/${existing_uid}" "$body")"
  else
    reply="$(grafana_api "$token" POST "${base}/api/datasources" "$body")"
  fi
  log_info "data source ${name}: $(echo "$reply" | jq -r '.message // "no message"')"
}

function main {
  local workspace_id=""
  local amp_endpoint=""
  local region="eu-west-1"
  local dashboards_dir="${SCRIPT_DIR}/../dashboards"
  local install_plugin="false"
  local apply="false"
  local log_file_arg=""
  local no_log_file="false"

  while [[ $# > 0 ]]; do
    local key="$1"

    case "$key" in
      --workspace-id)
        workspace_id="$2"
        shift
        ;;
      --amp-endpoint)
        amp_endpoint="$2"
        shift
        ;;
      --region)
        region="$2"
        shift
        ;;
      --dashboards-dir)
        dashboards_dir="$2"
        shift
        ;;
      --install-xray-plugin)
        install_plugin="true"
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

  assert_not_empty "--workspace-id" "$workspace_id"
  assert_not_empty "--amp-endpoint" "$amp_endpoint"
  assert_is_installed "aws"
  assert_is_installed "curl"
  assert_is_installed "jq"

  local dashboards=("$dashboards_dir"/grafana-*.json)
  if [[ ! -f "${dashboards[0]}" ]]; then
    log_error "no grafana-*.json dashboards in: $dashboards_dir"
    exit 1
  fi

  if [[ "$apply" == "true" ]]; then
    init_log_file "$no_log_file" "$log_file_arg"
  fi

  local readonly endpoint="$(aws --region "$region" grafana describe-workspace --workspace-id "$workspace_id" \
    --query workspace.endpoint --output text)"
  assert_not_empty "workspace endpoint" "$endpoint"
  local readonly base="https://${endpoint}"
  local readonly amp_url="${amp_endpoint%/}"

  log_info "workspace   : $workspace_id ($base)"
  log_info "data source : AMP-obs164 -> $amp_url (SigV4, workspace role)"
  log_info "data source : XRay-obs164 -> X-Ray in $region (workspace role)"
  log_info "dashboards  : ${#dashboards[@]} file(s) from $dashboards_dir"

  if [[ "$apply" != "true" ]]; then
    log_info "DRY RUN: would create a 15-minute token, add the data sources, import the dashboards, delete the service account"
    log_info "re-run with --apply to change the workspace"
    return 0
  fi

  local sa_id
  sa_id="$(aws --region "$region" grafana create-workspace-service-account --workspace-id "$workspace_id" \
    --grafana-role ADMIN --name "obs164-setup-$(date -u +%H%M%S)" --query id --output text)"
  log_info "created service account $sa_id"

  local token
  token="$(aws --region "$region" grafana create-workspace-service-account-token --workspace-id "$workspace_id" \
    --service-account-id "$sa_id" --name setup --seconds-to-live 900 --query serviceAccountToken.key --output text)"
  assert_not_empty "service account token" "$token"

  if [[ "$install_plugin" == "true" ]]; then
    install_xray_plugin "$token" "$base" "$region" "$workspace_id"
  fi

  local readonly ds_body="$(jq -n --arg url "$amp_url" --arg region "$region" '{
    name: "AMP-obs164", type: "prometheus", access: "proxy", url: $url, isDefault: true,
    jsonData: {httpMethod: "POST", sigV4Auth: true, sigV4AuthType: "default", sigV4Region: $region, timeInterval: "60s"}}')"

  # timeInterval 60s matches the export interval; at the default 15s, rate() windows hold one sample and draw nothing.
  # "default" is the AWS SDK credential chain, which in Managed Grafana is the workspace role.
  # "workspace-iam-role" is rejected ("invalid auth type") by this Grafana version.
  upsert_datasource "$token" "$base" "AMP-obs164" "$ds_body"

  # A fixed uid lets dashboards point at this data source by uid.
  local readonly xray_body="$(jq -n --arg region "$region" '{
    name: "XRay-obs164", type: "grafana-x-ray-datasource", access: "proxy", uid: "xray-obs164",
    jsonData: {authType: "default", defaultRegion: $region}}')"
  upsert_datasource "$token" "$base" "XRay-obs164" "$xray_body"

  local dashboard
  for dashboard in "${dashboards[@]}"; do
    local dash_body
    dash_body="$(jq '{dashboard: ., overwrite: true, folderId: 0}' "$dashboard")"
    local dash_reply
    dash_reply="$(grafana_api "$token" POST "${base}/api/dashboards/db" "$dash_body")"
    log_info "dashboard $(basename "$dashboard"): $(echo "$dash_reply" | jq -r '.status // .message // "no status"') $(echo "$dash_reply" | jq -r '.url // ""')"
  done

  aws --region "$region" grafana delete-workspace-service-account --workspace-id "$workspace_id" \
    --service-account-id "$sa_id" > /dev/null
  log_info "deleted service account $sa_id (its token goes with it)"
}

main "$@"
