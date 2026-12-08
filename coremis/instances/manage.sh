#!/usr/bin/env bash
# Run a coreMIS instance (pwp, jobsnow or umep) from the shared mw/develop hubs.
#
# Every instance uses the same backend hub, frontend hub and venv in this project root.
# What differs per instance is set in scripts/instances/<instance>.env: its database, its
# RabbitMQ vhost (so Celery tasks never cross instances), its language pack branch and its
# ports. Everything else comes from backend/openimis-be_py/.env.
#
# Instances can run at the same time, each in its own terminal. Open each one at its own
# host name, http://<instance>.localhost:<frontend port>/front: browsers keep cookies per
# host name, not per port, so two instances on plain "localhost" would share one login.
#
# Usage:
#   scripts/instances/manage.sh <instance> [start] [--migrate] [--no-be] [--no-celery] [--no-fe]
#   scripts/instances/manage.sh <instance> manage <manage.py arguments>
#   scripts/instances/manage.sh <instance> langpack
#   scripts/instances/manage.sh <instance> stop
#
# Examples:
#   scripts/instances/manage.sh pwp                      # Django, Celery and the frontend; Ctrl-C stops all three
#   scripts/instances/manage.sh umep --migrate           # apply migrations to umepdb first
#   scripts/instances/manage.sh jobsnow manage shell     # any manage.py command against jobsdb
#   scripts/instances/manage.sh pwp manage test payroll --keepdb
#
# Environment overrides:
#   BE_PORT, FE_PORT    the instance's backend and frontend ports.
#   CELERY_CONCURRENCY  Celery worker processes (default 2).
#   LANG_PACK_DIR=path  use this language pack checkout as it is, for example one with
#                       wording changes you are testing, instead of the instance's branch.
#
# The frontend hub must read API_PROXY_TARGET (src/setupProxy.js) and
# OPENIMIS_LANGUAGE_PACK_DIR and WEBPACK_CACHE_NAME (craco.config.js).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BE_HUB="$ROOT/backend/openimis-be_py"
BE_DIR="$BE_HUB/openIMIS"
FE_HUB="$ROOT/frontend/openimis-fe_js"
LANG_PACK_REPO="$ROOT/frontend/openimis-fe-coremis_language_pack_js"
VENV="$ROOT/venv"
INSTANCES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

info() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWarning:\033[0m %s\n' "$*" >&2; }
die() { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//'
  printf 'Instances: %s\n' "$(cd "$INSTANCES_DIR" && ls *.env | sed 's/\.env$//' | tr '\n' ' ')"
  exit "${1:-1}"
}

# Internal: run one service in its own process group, logging to a file and to the
# terminal with a prefix. Called as: manage.sh __run <name> <dir> <log> <command...>
if [ "${1:-}" = "__run" ]; then
  name=$2 dir=$3 log=$4
  shift 4
  cd "$dir"
  "$@" 2>&1 | tee -a "$log" | sed -u "s/^/$(printf '%-9s' "[$name]") /"
  exit "${PIPESTATUS[0]}"
fi

# The value of KEY in the backend hub's .env, without surrounding quotes or spaces.
env_value() {
  local value
  value=$(grep -E "^$1=" "$BE_HUB/.env" | tail -1 | cut -d= -f2- || true)
  value="${value%"${value##*[![:space:]]}"}"
  value="${value#\"}"; value="${value%\"}"
  printf '%s' "$value"
}

load_instance() {
  [ -f "$BE_HUB/.env" ] || die "$BE_HUB/.env is missing."
  local be_port_override="${BE_PORT:-}" fe_port_override="${FE_PORT:-}"
  set -a
  # shellcheck disable=SC1090
  . "$INSTANCES_DIR/$instance.env"
  set +a
  BE_PORT="${be_port_override:-${BE_PORT:-}}"
  FE_PORT="${fe_port_override:-${FE_PORT:-}}"
  : "${DB_NAME:?DB_NAME is not set in $instance.env}" "${CELERY_VHOST:?}" "${LANG_PACK_BRANCH:?}"
  : "${BE_PORT:?BE_PORT is not set in $instance.env}" "${FE_PORT:?FE_PORT is not set in $instance.env}"
  FE_URL="http://$instance.localhost:$FE_PORT"

  # The instance's values win: Django's load_dotenv never overrides a variable that is already set.
  export PSQL_DB_NAME="$DB_NAME"
  export DB_TEST_NAME="${DB_TEST_NAME:-${DB_NAME}_test}"
  local broker
  broker=$(env_value CELERY_BROKER_URL)
  [ -n "$broker" ] || die "CELERY_BROKER_URL is not set in $BE_HUB/.env."
  export CELERY_BROKER_URL="${broker%/*}/$CELERY_VHOST"
  export PYTHONUNBUFFERED=1
  local origins
  origins=$(env_value CSRF_TRUSTED_ORIGINS)
  export CSRF_TRUSTED_ORIGINS="${origins:+$origins,}$FE_URL"

  # Without a running OpenSearch, every save queues an indexing task that then fails in
  # Celery, flooding the log. Turn syncing off then, unless it is set explicitly.
  OPENSEARCH_NOTE=""
  if [ -z "${OPENSEARCH_DSL_AUTOSYNC:-}" ] && [ -z "$(env_value OPENSEARCH_DSL_AUTOSYNC)" ]; then
    local search_host
    search_host=$(env_value OPENSEARCH_HOSTS); search_host=${search_host%%,*}; search_host=${search_host#*://}
    [ -n "$search_host" ] || search_host="opensearch:9200"
    [[ "$search_host" == *:* ]] || search_host="$search_host:9200"
    if ! timeout 2 bash -c "exec 3<>/dev/tcp/${search_host%%:*}/${search_host##*:}" 2>/dev/null; then
      export OPENSEARCH_DSL_AUTOSYNC=False
      OPENSEARCH_NOTE="off (nothing answers at $search_host; set OPENSEARCH_DSL_AUTOSYNC=True to force it on)"
    fi
  fi

  LOG_DIR="$ROOT/logs/$instance"
  PID_FILE="$LOG_DIR/pids"
  mkdir -p "$LOG_DIR"
}

check_database() {
  command -v psql >/dev/null || { warn "psql is not installed; not checking that $DB_NAME exists."; return; }
  local found
  found=$(PGPASSWORD="$(env_value PSQL_DB_PASSWORD)" psql -h "$(env_value PSQL_DB_HOST)" -p "$(env_value PSQL_DB_PORT)" \
    -U "$(env_value PSQL_DB_USER)" -d postgres -Atc "select 1 from pg_database where datname = '$DB_NAME'" 2>/dev/null) \
    || { warn "Could not connect to PostgreSQL to check $DB_NAME."; return; }
  [ "$found" = 1 ] || die "Database $DB_NAME does not exist."
}

# Create the instance's RabbitMQ vhost through the management API if it doesn't exist yet.
ensure_vhost() {
  local rest creds user pass host api code auth
  rest=${CELERY_BROKER_URL#*://}
  creds=${rest%%@*}; user=${creds%%:*}; pass=${creds#*:}
  host=${rest#*@}; host=${host%%/*}; host=${host%%:*}
  api="http://$host:${RABBITMQ_MGMT_PORT:-15672}/api"
  auth="$user:$pass"
  code=$(curl -s -o /dev/null -w '%{http_code}' -u "$auth" "$api/vhosts/$CELERY_VHOST" || true)
  case "$code" in
    200) ;;
    404)
      curl -fsS -o /dev/null -u "$auth" -X PUT "$api/vhosts/$CELERY_VHOST" \
        && curl -fsS -o /dev/null -u "$auth" -X PUT -H 'content-type: application/json' \
          -d '{"configure":".*","write":".*","read":".*"}' "$api/permissions/$CELERY_VHOST/$user" \
        && info "Created the RabbitMQ vhost '$CELERY_VHOST' for $user." \
        || die "Could not create the RabbitMQ vhost '$CELERY_VHOST'."
      ;;
    *) warn "Could not check the RabbitMQ vhost '$CELERY_VHOST' (management API answered '$code')." ;;
  esac
}

# Build the instance's language pack checkout; its dev server loads it from there.
# By default that is a detached worktree, frontend/openimis-fe-coremis_language_pack_js-<instance>,
# moved to the latest origin/<branch> on every start unless it has local changes or a branch
# checked out.
prepare_language_pack() {
  local dir="${LANG_PACK_DIR:-$ROOT/frontend/openimis-fe-coremis_language_pack_js-$instance}"
  dir=$(realpath -m "$dir")
  [ -d "$FE_HUB/node_modules/@openimis" ] || die "$FE_HUB/node_modules is missing: run yarn install there first."
  grep -q OPENIMIS_LANGUAGE_PACK_DIR "$FE_HUB/craco.config.js" && grep -q API_PROXY_TARGET "$FE_HUB/src/setupProxy.js" \
    || die "The frontend hub can't load a language pack or backend per instance yet (see the top of this script)."
  [ -d "$LANG_PACK_REPO/node_modules" ] || die "$LANG_PACK_REPO/node_modules is missing: run yarn install there first."

  if [ -n "${LANG_PACK_DIR:-}" ]; then
    [ -f "$dir/package.json" ] || die "LANG_PACK_DIR $dir is not a language pack checkout."
  else
    git -C "$LANG_PACK_REPO" fetch -q origin "$LANG_PACK_BRANCH" \
      || warn "Could not fetch $LANG_PACK_BRANCH; using the copy already fetched."
    if [ ! -e "$dir" ]; then
      git -C "$LANG_PACK_REPO" worktree add -q --detach "$dir" "origin/$LANG_PACK_BRANCH"
    elif ! git -C "$dir" symbolic-ref -q HEAD >/dev/null && [ -z "$(git -C "$dir" status --porcelain)" ]; then
      git -C "$dir" checkout -q --detach "origin/$LANG_PACK_BRANCH"
    else
      warn "$dir has a branch checked out or local changes; using it as it is."
    fi
  fi

  [ -e "$dir/node_modules" ] || ln -s "$LANG_PACK_REPO/node_modules" "$dir/node_modules"
  if [ ! -f "$dir/dist/index.es.js" ] \
    || [ -n "$(find "$dir/src" "$dir/package.json" -newer "$dir/dist/index.es.js" -print -quit)" ]; then
    info "Building the language pack in $dir"
    (cd "$dir" && node_modules/.bin/rollup -c --silent) || die "The language pack build failed."
  fi

  LANG_PACK_DIR_USED="$dir"
  LANG_PACK_USED="$dir ($(git -C "$dir" log -1 --format='%h %s' 2>/dev/null || echo 'not a git checkout'))"
}

port_owner() { ss -ltnpH "sport = :$1" 2>/dev/null | grep -o 'users:.*' | head -1; }
port_busy() { [ -n "$(ss -ltnH "sport = :$1" 2>/dev/null)" ]; }

running_groups() {
  [ -f "$PID_FILE" ] || return 0
  local pgid
  while read -r pgid; do
    [ -n "$pgid" ] && kill -0 -- "-$pgid" 2>/dev/null && echo "$pgid"
  done < "$PID_FILE"
  return 0
}

stop_groups() {
  local pgid groups=("$@") i
  [ ${#groups[@]} -gt 0 ] || return 0
  for pgid in "${groups[@]}"; do kill -TERM -- "-$pgid" 2>/dev/null || true; done
  for i in $(seq 1 20); do
    local alive=0
    for pgid in "${groups[@]}"; do kill -0 -- "-$pgid" 2>/dev/null && alive=1; done
    [ $alive = 0 ] && return 0
    sleep 0.5
  done
  for pgid in "${groups[@]}"; do kill -KILL -- "-$pgid" 2>/dev/null || true; done
}

python_manage() { (cd "$BE_DIR" && "$VENV/bin/python" manage.py "$@"); }

# ---------------------------------------------------------------------------------------

[ $# -ge 1 ] || usage
case "$1" in -h|--help|help) usage 0 ;; esac
instance=$1
shift
[ -f "$INSTANCES_DIR/$instance.env" ] || { warn "Unknown instance '$instance'."; usage; }
command=start
case "${1:-}" in start|manage|langpack|stop) command=$1; shift ;; esac

load_instance

case "$command" in
  manage)
    [ $# -ge 1 ] || die "Give the manage.py command, e.g. '$instance manage migrate'."
    info "manage.py $* on $DB_NAME"
    python_manage "$@"
    exit $?
    ;;
  langpack)
    prepare_language_pack
    info "Language pack: $LANG_PACK_USED"
    exit 0
    ;;
  stop)
    mapfile -t groups < <(running_groups)
    [ ${#groups[@]} -gt 0 ] || { info "$instance is not running."; rm -f "$PID_FILE"; exit 0; }
    stop_groups "${groups[@]}"
    rm -f "$PID_FILE"
    info "Stopped $instance."
    exit 0
    ;;
esac

run_be=1 run_celery=1 run_fe=1 migrate=0
for arg in "$@"; do
  case "$arg" in
    --no-be) run_be=0 ;;
    --no-celery) run_celery=0 ;;
    --no-fe) run_fe=0 ;;
    --migrate) migrate=1 ;;
    -h|--help) usage 0 ;;
    *) die "Unknown option '$arg'." ;;
  esac
done

mapfile -t already < <(running_groups)
[ ${#already[@]} -eq 0 ] || die "$instance is already running. Stop it with: scripts/instances/manage.sh $instance stop"
[ $run_be = 0 ] || ! port_busy "$BE_PORT" || die "Backend port $BE_PORT is in use ($(port_owner "$BE_PORT")). Stop that process, or set BE_PORT."
[ $run_fe = 0 ] || ! port_busy "$FE_PORT" || die "Frontend port $FE_PORT is in use ($(port_owner "$FE_PORT")). Stop that process, or set FE_PORT."

if [ $run_fe = 1 ] && ! command -v yarn >/dev/null && [ -s "${NVM_DIR:-$HOME/.nvm}/nvm.sh" ]; then
  # shellcheck disable=SC1090,SC1091
  . "${NVM_DIR:-$HOME/.nvm}/nvm.sh"
fi
[ $run_fe = 0 ] || command -v yarn >/dev/null || die "yarn is not on the PATH."

check_database
[ $run_celery = 0 ] || ensure_vhost
[ $run_fe = 0 ] || prepare_language_pack
if [ $migrate = 1 ]; then
  info "Applying migrations to $DB_NAME"
  python_manage migrate
fi

groups=()
start_service() {
  local name=$1 dir=$2 log="$LOG_DIR/$1.log" pid
  shift 2
  : > "$log"
  setsid "${BASH_SOURCE[0]}" __run "$name" "$dir" "$log" "$@" < /dev/null &
  pid=$!
  # The background child is not a process group leader, so setsid doesn't fork: it makes
  # this pid the leader of a new process group. (Reading the group with ps here can race
  # with setsid and record this script's group instead.)
  groups+=("$pid")
  printf '%s\n' "${groups[@]}" > "$PID_FILE"
}

cleanup() {
  trap - INT TERM EXIT
  echo
  info "Stopping $instance..."
  stop_groups "${groups[@]}"
  rm -f "$PID_FILE"
}
trap cleanup INT TERM EXIT

[ $run_be = 0 ] || start_service django "$BE_DIR" "$VENV/bin/python" manage.py runserver "127.0.0.1:$BE_PORT"
[ $run_celery = 0 ] || start_service celery "$BE_DIR" "$VENV/bin/celery" -A openIMIS.celery:app worker -l info -n "$instance@%h" --concurrency "${CELERY_CONCURRENCY:-2}"
[ $run_fe = 0 ] || start_service frontend "$FE_HUB" env BROWSER=none PORT="$FE_PORT" API_PROXY_TARGET="http://127.0.0.1:$BE_PORT" \
  OPENIMIS_LANGUAGE_PACK_DIR="$LANG_PACK_DIR_USED" WEBPACK_CACHE_NAME="$instance-development" yarn start
[ ${#groups[@]} -gt 0 ] || die "Nothing to start."

info "Instance:      $instance"
info "Database:      $DB_NAME (tests: $DB_TEST_NAME)"
[ $run_celery = 0 ] || info "Celery vhost:  $CELERY_VHOST"
[ $run_fe = 0 ] || info "Language pack: $LANG_PACK_USED"
[ -z "$OPENSEARCH_NOTE" ] || info "OpenSearch:    $OPENSEARCH_NOTE"
[ $run_be = 0 ] || info "Backend:       http://127.0.0.1:$BE_PORT/api"
[ $run_fe = 0 ] || info "Frontend:      $FE_URL/front"
info "Logs:          $LOG_DIR. Press Ctrl-C to stop."

# When one service stops, stop the others so a crash doesn't go unnoticed.
wait -n || true
if [ -f "$PID_FILE" ]; then
  warn "A service stopped; see the logs in $LOG_DIR."
else
  info "Stopped from another terminal."
fi
