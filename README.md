# coreMIS instances

`runserver.sh` runs the PWP, Jobs Now and UMEP instances from one project root containing `backend/openimis-be_py/` and `frontend/openimis-fe_js/` directories. All
three share the `mw/develop` backend hub, frontend hub and venv. Each instance has its own
database, Celery vhost, language pack and ports, so several can run at the same time.

| Instance  | Database | Celery vhost | Language pack branch | Backend | Frontend                              |
|-----------|----------|--------------|----------------------|---------|---------------------------------------|
| `pwp`     | pwpdb    | coremis      | mw/develop           | 8000    | http://pwp.localhost:3000/front       |
| `jobsnow` | jobsdb   | jobsnow      | jobs-now/develop     | 8001    | http://jobsnow.localhost:3001/front   |
| `umep`    | umepdb   | umep         | umep/develop         | 8002    | http://umep.localhost:3002/front      |

Jobs Now runs the RMEP and UPG programmes.

## Setup

On a new machine, follow [SETUP.md](SETUP.md) first. It installs everything below, step by
step, on Ubuntu 24.04 or WSL.

Clone this repository as `scripts` in the folder that holds your backend and frontend
checkouts:

```text
<project root>/
├── backend/openimis-be_py/                          backend hub, with its .env
├── frontend/openimis-fe_js/                         frontend hub, after yarn install
├── frontend/openimis-fe-coremis_language_pack_js/   language pack, after yarn install
├── venv/                                            Python venv with the backend modules
└── scripts/                                         this repository
```

```bash
cd <project root>
git clone https://github.com/nlgfc2024/coremis-scripts.git scripts
```

You also need:

- PostgreSQL with each instance's database. The connection settings come from the
  backend hub's `.env`.
- RabbitMQ with the management plugin on port 15672. The broker user in `.env` must be an
  administrator for the script to create missing vhosts; otherwise create them yourself.
- A frontend hub that supports running several instances (see
  [Frontend hub requirements](#frontend-hub-requirements)).

## Usage

```bash
scripts/runserver.sh pwp                  # Django, Celery and the frontend; Ctrl-C stops all three
scripts/runserver.sh umep --migrate       # apply the instance's migrations first
scripts/runserver.sh jobsnow --no-fe      # backend and Celery only (also --no-be, --no-celery)
scripts/runserver.sh pwp stop             # stop it from another terminal

scripts/runserver.sh jobsnow manage shell                  # any manage.py command on jobsdb
scripts/runserver.sh pwp manage test payroll --keepdb      # tests use pwpdb_test
scripts/runserver.sh umep langpack                         # only update and build the language pack
```

Each service writes to the terminal, with a `[django]`, `[celery]` or `[frontend]` prefix,
and to `logs/<instance>/<service>.log` in the project root. When one service stops, the
script stops the other two.

## Running several instances

Start each instance in its own terminal. Open each one at its own address from the table:
`pwp.localhost`, `jobsnow.localhost` or `umep.localhost`. Browsers send `*.localhost` to
your own machine.

Don't use plain `localhost` for more than one instance. Browsers share cookies across ports
on the same host, so the instances would overwrite each other's login. All the backends
share one secret key, so the other instance would still accept the wrong token: you'd be
signed in as whichever user has that name in its database.

Each instance needs memory: two instances use about 11–12 GB in total. Each Celery worker
runs 2 processes by default; set `CELERY_CONCURRENCY` to change that.

## Configuration

Each instance's settings are in `configs/<instance>.env`:

```bash
DB_NAME=jobsdb              # also used as PSQL_DB_NAME
DB_TEST_NAME=jobsdb_test    # never the real database: tests flush it
CELERY_VHOST=jobsnow        # replaces the vhost in the .env broker URL
LANG_PACK_BRANCH=jobs-now/develop
BE_PORT=8001
FE_PORT=3001
```

Everything else, such as the database user, the broker credentials and the secret key,
comes from `backend/openimis-be_py/.env`. The instance's values take precedence over it.

You can override these with environment variables:

| Variable                   | Effect                                                                          |
|----------------------------|---------------------------------------------------------------------------------|
| `BE_PORT`, `FE_PORT`       | Use other ports for this run.                                                   |
| `CELERY_CONCURRENCY`       | Number of Celery worker processes (default 2).                                  |
| `LANG_PACK_DIR`            | Use this language pack checkout as it is, e.g. one with wording you're editing. |
| `OPENSEARCH_DSL_AUTOSYNC`  | `True` keeps OpenSearch indexing on even if OpenSearch looks unreachable.       |

To add an instance, create its database, then add `configs/<name>.env` with the six settings
above. The script creates the Celery vhost on the first start.

## What the script does on start

1. Stops with an error if the database doesn't exist, if a port is in use, or if the
   instance is already running.
2. Creates the RabbitMQ vhost if it's missing, using the management API on port 15672.
3. Updates the language pack: a detached worktree of the language pack repository at
   `frontend/openimis-fe-coremis_language_pack_js-<instance>`. On each start it moves to the
   latest `origin/<branch>` and is rebuilt when its files change. If you check out a branch
   in that worktree or edit it, the script leaves it as it is.
4. Turns OpenSearch indexing off when nothing answers at `OPENSEARCH_HOSTS`. Otherwise
   every save queues an indexing task that fails in Celery and floods the log.
5. Applies migrations with `--migrate`.
6. Starts Django, Celery (worker name `<instance>@<host>`) and the frontend dev server.
   The dev server sends `/api` to the instance's backend, loads the instance's language
   pack and keeps its own webpack cache.

## Frontend hub requirements

The frontend hub (`frontend/openimis-fe_js`) must read these variables, added in
[openimis-fe_js#19](https://github.com/nlgfc2024/openimis-fe_js/pull/19). The script checks
for them and stops if they're missing:

- `API_PROXY_TARGET` in `src/setupProxy.js`: the backend the dev server sends `/api` to.
- `OPENIMIS_LANGUAGE_PACK_DIR` in `craco.config.js`: where to load the language pack from.
- `WEBPACK_CACHE_NAME` in `craco.config.js`: a separate webpack cache per dev server.

Without them set, the hub behaves as before.

## Troubleshooting

- **"Port … is in use":** the message names the process. It's often an instance started
  outside the script, or one whose terminal was closed. Stop it, or use other ports.
- **"You have N unapplied migrations" in the Django log:** start once with `--migrate`.
- **The frontend shows the wrong wording:** run `runserver.sh <instance> langpack` and check
  which commit it reports. If you edited the worktree, it's used as it is.
- **The frontend fails to compile after you change `craco.config.js`:** the change clears
  the webpack cache. If an old cache still causes trouble, delete
  `frontend/openimis-fe_js/node_modules/.cache/<instance>-development`.
- **Celery prints OpenSearch connection errors:** `OPENSEARCH_DSL_AUTOSYNC` is set to
  `True` somewhere while OpenSearch isn't running. Unset it, or start OpenSearch.
