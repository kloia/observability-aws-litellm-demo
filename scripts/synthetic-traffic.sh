#!/bin/bash
# One small scenario per run for the CoolFix demo. Run from cron on the server.
# Rotates: a customer opens a ticket through the web front end, a customer asks about an error
# code, a technician asks the field assistant. All data is made up.

set -e

readonly SCRIPT_NAME="$(basename "$0")"
readonly STATE_FILE="/var/tmp/synthetic-traffic.counter"
readonly TICKET_FILE="/var/tmp/synthetic-traffic.last-ticket"
readonly LOG_FILE="/var/log/synthetic-traffic.log"
readonly WEB_URL="http://localhost:8080"
readonly TECH_URL="http://localhost:8003"

readonly TICKET_MESSAGES=(
  "Merhaba, Daikin FTXM35 klimam soğutmuyor ve E5 hatası veriyor. Adım Deniz Acar, telefonum 0555 000 00 01, adresim Kadıköy Moda Cad. 12/3. Yarın 10:00-12:00 arası uygunum."
  "Merhaba, LG S4-Q12 modelim su damlatıyor. Adım Selin Kurt, telefon 0555 000 00 02, adres Beşiktaş Barbaros Blv. 45/7. Cuma öğleden sonra evdeyim."
  "Merhaba, Samsung AR12 klimam çalışmıyor, ekranda E101 yazıyor. Ben Okan Tan, telefon 0555 000 00 03, adres Çankaya Tunalı Hilmi Cad. 8/2. Salı sabahı uygunum."
  "Merhaba, Mitsubishi MSZ-HR klimam garip ses çıkarıyor. Adım Ece Polat, telefon 0555 000 00 04, adres Karşıyaka Cemal Gürsel Cad. 21/5. Perşembe akşamı uygunum."
)
readonly CODE_MESSAGES=(
  "Daikin klimamda U4 hatası var, ne demek?"
  "LG klimamın ekranında CH05 yazıyor, ne anlama gelir?"
  "Daikin klimam A3 koduyla ötüyor, ne yapmalıyım?"
)
readonly TECH_QUESTIONS=(
  "Daikin E5 hatasında ilk neye bakmalıyım?"
  "LG CH05 hatasında hangi kontrolleri yaparım?"
  "Bu kaydın arıza bilgisini özetle ve ilk kontrol adımlarını söyle."
)

function log {
  local readonly level="$1"
  local readonly message="$2"
  local readonly timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  echo >&2 -e "${timestamp} [${level}] [${SCRIPT_NAME}] ${message}"
  echo -e "${timestamp} [${level}] [${SCRIPT_NAME}] ${message}" >> "$LOG_FILE" 2>/dev/null || true
}

function log_info { log "INFO" "$1"; }
function log_error { log "ERROR" "$1"; }

function print_usage {
  echo
  echo "Usage: $SCRIPT_NAME [OPTIONS]"
  echo
  echo "Send one small CoolFix scenario, rotating customer ticket, error-code question and technician question."
  echo
  echo "Options:"
  echo -e "  --help\t\tShow this help."
  echo
}

function post_json {
  local readonly url="$1"
  local readonly body="$2"
  curl -s -m 90 -w '\nstatus=%{http_code} time=%{time_total}s' "$url" -H 'Content-Type: application/json' -d "$body" || echo "curl failed"
}

function main {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --help) print_usage; exit 0 ;;
      *) log_error "Unrecognized argument: $1"; print_usage; exit 1 ;;
    esac
  done

  local n=0
  [[ -f "$STATE_FILE" ]] && n=$(cat "$STATE_FILE")
  echo $((n + 1)) > "$STATE_FILE"

  local resp
  case $((n % 3)) in
    0)
      local readonly msg="${TICKET_MESSAGES[$(((n / 3) % ${#TICKET_MESSAGES[@]}))]}"
      log_info "customer ticket via web"
      resp=$(post_json "$WEB_URL/api/chat" "{\"session_id\":\"sim-$(date +%s)-$n\",\"message\":\"$msg\"}")
      local ticket
      ticket=$(echo "$resp" | grep -o '"ticket_id":[0-9]*' | head -1 | cut -d: -f2 || true)
      [[ -n "$ticket" ]] && echo "$ticket" > "$TICKET_FILE"
      ;;
    1)
      local readonly msg="${CODE_MESSAGES[$(((n / 3) % ${#CODE_MESSAGES[@]}))]}"
      log_info "customer error-code question via web"
      resp=$(post_json "$WEB_URL/api/chat" "{\"session_id\":\"sim-$(date +%s)-$n\",\"message\":\"$msg\"}")
      ;;
    2)
      local readonly q="${TECH_QUESTIONS[$(((n / 3) % ${#TECH_QUESTIONS[@]}))]}"
      local ticket_json=""
      [[ -f "$TICKET_FILE" ]] && ticket_json=",\"ticket_id\":$(cat "$TICKET_FILE")"
      log_info "technician question"
      resp=$(post_json "$TECH_URL/ask" "{\"technician\":\"Mehmet Kaya\",\"question\":\"$q\"$ticket_json}")
      ;;
  esac

  log_info "$(echo "$resp" | tail -1)"
}

main "$@"
