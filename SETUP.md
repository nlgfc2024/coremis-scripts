# Setting up a new machine for coreMIS

This guide takes a new Windows PC with WSL to the point where you can run the PWP,
Jobs Now and UMEP instances with `scripts/runserver.sh`, alone or together. It assumes
Ubuntu 24.04 in WSL 2. On a native Ubuntu 24.04 machine, skip step 1.

How to use the script once everything is installed is in [README.md](README.md).

Allow about two hours. Most of that time goes on downloads and the first frontend build.

| Step | What you set up |
|------|-----------------|
| 1 | WSL: Ubuntu, systemd, memory |
| 2 | System packages |
| 3 | Node.js and yarn |
| 4 | PostgreSQL |
| 5 | RabbitMQ |
| 6 | The repositories |
| 7 | The backend: venv, modules and `.env` |
| 8 | The frontend: hub and language pack |
| 9 | The three databases |
| 10 | First start of each instance |

In the commands below, replace `<db password>` and `<broker password>` with passwords
you choose. Use only letters and digits for the broker password: it goes into a URL.

## 1. Prepare WSL

**In Windows PowerShell, run as administrator:**

```powershell
wsl --install -d Ubuntu-24.04
```

Restart Windows if it asks you to. Then open Ubuntu from the Start menu and create your
Linux user.

**Give WSL enough memory.** By default WSL gets half of the PC's memory, and one instance
uses about 6 GB, so two use 11–12 GB. Create `%UserProfile%\.wslconfig` in Windows, for example
`C:\Users\<you>\.wslconfig`, with:

```ini
[wsl2]
memory=16GB
swap=8GB
```

Set `memory` to what your PC can spare. With 16 GB of RAM in total, set about 12GB and plan
to run one instance at a time.

**Turn on systemd** so that PostgreSQL and RabbitMQ start with WSL. In Ubuntu:

```bash
printf '[boot]\nsystemd=true\n' | sudo tee /etc/wsl.conf
```

**Restart WSL** so both settings take effect. In PowerShell:

```powershell
wsl --shutdown
```

Open Ubuntu again and check that systemd is running. The command should print `systemd`:

```bash
ps -p 1 -o comm=
```

> Keep everything in the Linux file system, for example under `~/projects`. Don't use
> `/mnt/c/...`: the frontend dev server is very slow there and misses file changes.

## 2. Install system packages

```bash
sudo apt update && sudo apt upgrade -y
sudo apt install -y git curl build-essential \
  python3.12 python3.12-venv python3.12-dev libpq-dev unixodbc-dev \
  postgresql postgresql-client rabbitmq-server \
  iproute2 util-linux coreutils
```

The script itself uses `curl`, `ss` (from iproute2), `setsid` (from util-linux), `timeout`
and `realpath` (from coreutils), and `psql`.

**Let the frontend dev server watch enough files.** Without this it can stop with
`ENOSPC: System limit for number of file watchers reached`:

```bash
echo 'fs.inotify.max_user_watches=524288' | sudo tee /etc/sysctl.d/60-inotify.conf
sudo sysctl --system
```

## 3. Install Node.js and yarn

Install nvm, the Node version manager. The current install command is in the
[nvm README](https://github.com/nvm-sh/nvm#installing-and-updating). At the time of writing
it was:

```bash
curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh | bash
```

Close and reopen the terminal, then install Node 24 and yarn:

```bash
nvm install 24
nvm alias default 24
npm install -g yarn
node --version   # v24.x
yarn --version   # 1.22.x
```

## 4. Set up PostgreSQL

Start PostgreSQL and create a database user for coreMIS. This guide calls the user
`coremis`; any name works. The user needs to be a superuser on your machine, for two
reasons: it must create the `postgres-json-schema` extension, and Django creates and drops
the test databases with it.

```bash
sudo systemctl enable --now postgresql
sudo -u postgres createuser --superuser --pwprompt coremis   # enter <db password>
```

Save the password in `~/.pgpass` so that `psql`, `createdb` and `pg_restore` don't ask for
it each time:

```bash
echo '127.0.0.1:5432:*:coremis:<db password>' >> ~/.pgpass
chmod 600 ~/.pgpass
psql -h 127.0.0.1 -U coremis -d postgres -c 'select version()'
```

**Install the `postgres-json-schema` extension.** openIMIS validates JSON fields with it. It
is plain SQL, so copying its two files into PostgreSQL's extension folder is enough:

```bash
git clone --depth=1 https://github.com/gavinwahl/postgres-json-schema.git /tmp/postgres-json-schema
sudo install -m 644 /tmp/postgres-json-schema/postgres-json-schema.control \
  /tmp/postgres-json-schema/postgres-json-schema--*.sql \
  /usr/share/postgresql/16/extension/
```

If `psql --version` shows a version other than 16, change `16` in the path to match.

## 5. Set up RabbitMQ

Celery uses RabbitMQ. Each instance has its own virtual host (vhost), so tasks never cross
instances. The script creates the vhosts through RabbitMQ's management API, which needs the
management plugin and a broker user with the `administrator` tag.

```bash
sudo systemctl enable --now rabbitmq-server
sudo rabbitmq-plugins enable rabbitmq_management
sudo rabbitmqctl add_user coremis '<broker password>'
sudo rabbitmqctl set_user_tags coremis administrator
```

Check that the management API answers. The command should print `"name":"coremis"`:

```bash
curl -s -u 'coremis:<broker password>' http://localhost:15672/api/whoami
```

Leave the `guest` user as it is. You don't need to create the vhosts `coremis`, `jobsnow` and
`umep`: the script creates each one, with permissions for the broker user, the first time the
instance starts.

## 6. Clone the repositories

`coremis-scripts` is private, so you need access to the `nlgfc2024` GitHub organisation.
Sign in to GitHub from WSL first, with either an SSH key or the GitHub CLI
(`sudo apt install gh`, then `gh auth login`).

Create the project root and clone into it. The script expects exactly this layout:

```bash
mkdir -p ~/projects/coremis/backend ~/projects/coremis/frontend
cd ~/projects/coremis

git clone -b mw/develop https://github.com/nlgfc2024/openimis-be_py.git backend/openimis-be_py
git clone -b mw/develop https://github.com/nlgfc2024/openimis-fe_js.git frontend/openimis-fe_js
git clone https://github.com/nlgfc2024/openimis-fe-coremis_language_pack_js.git frontend/openimis-fe-coremis_language_pack_js
git clone https://github.com/nlgfc2024/coremis-scripts.git scripts
```

You end up with:

```text
~/projects/coremis/
├── backend/openimis-be_py/                          backend hub
├── frontend/openimis-fe_js/                         frontend hub
├── frontend/openimis-fe-coremis_language_pack_js/   language pack
└── scripts/                                         this repository
```

Both hubs must be on `mw/develop`. That is the branch the instances run from, and it pins
every module to its `mw/develop` branch. You don't check out each instance's language pack
branch yourself. The script makes a separate copy for each instance, called a worktree, from
the branch in `configs/<instance>.env`.

## 7. Set up the backend

**Create the venv** in the project root. It must be called `venv`:

```bash
cd ~/projects/coremis
python3.12 -m venv venv
source venv/bin/activate
pip install --upgrade pip
```

**Install openIMIS and its modules.** These are the same commands CI runs. They install
every module at the version `openimis.json` pins:

```bash
cd ~/projects/coremis/backend/openimis-be_py/script
pip install -r ../requirements.txt
python modules-requirements.py ../openimis.json > modules-requirements.txt
pip install -r modules-requirements.txt
```

**Create the backend's `.env`:**

```bash
cd ~/projects/coremis/backend/openimis-be_py
cp .env.example .env
```

Edit `.env` and set or add these values:

```ini
PSQL_DB_USER=coremis
PSQL_DB_PASSWORD=<db password>
PSQL_DB_HOST=127.0.0.1
PSQL_DB_PORT=5432
DB_DEFAULT=postgresql
MODE=DEV

CELERY_BROKER_URL=amqp://coremis:<broker password>@localhost:5672/coremis
CELERY_ACCEPT_CONTENT=json
CELERY_TASK_SERIALIZER=json
SCHEDULER_AUTOSTART=True

OPENSEARCH_HOSTS=localhost:9200
```

Leave the other values as they are. You don't need to set these:

- **`DB_NAME` and `DB_TEST_NAME`:** the script sets them per instance from `configs/<instance>.env`.
- **The vhost at the end of `CELERY_BROKER_URL`:** the script replaces it with the instance's vhost.
- **`CSRF_TRUSTED_ORIGINS`:** the script adds the instance's address, such as `http://pwp.localhost:3000`.
- **OpenSearch:** you don't need to run it. If nothing answers at `OPENSEARCH_HOSTS`, the
  script turns indexing off.

## 8. Set up the frontend

**The frontend hub.** `yarn load-config` writes the modules pinned in `openimis.json` into
`package.json`, and `yarn install` then downloads them. Both can take a while.

```bash
cd ~/projects/coremis/frontend/openimis-fe_js
yarn load-config
yarn install
```

`yarn load-config` changes `package.json`. That is expected: don't commit the change.

**The language pack:**

```bash
cd ~/projects/coremis/frontend/openimis-fe-coremis_language_pack_js
yarn install
```

The script builds each instance's language pack itself, so you don't need to run
`yarn build`.

## 9. Create the databases

Each instance has its own database:

| Instance  | Database |
|-----------|----------|
| `pwp`     | `pwpdb`  |
| `jobsnow` | `jobsdb` |
| `umep`    | `umepdb` |

There are two ways to get them:

- **A. Restore a copy from the team.** Use this to work with real coreMIS data: programmes,
  locations, roles and module settings.
- **B. Build empty databases.** These have only openIMIS's demo data, with none of
  the coreMIS programmes or settings. They are enough to check that everything runs.

### A. Restore a copy from the team

Ask the team for a recent dump of each database. Restore it under the instance's database
name:

```bash
createdb -h 127.0.0.1 -U coremis pwpdb
# A custom-format dump (.dump or .backup):
pg_restore -h 127.0.0.1 -U coremis -d pwpdb --no-owner --no-privileges pwpdb.dump
# A plain SQL dump (.sql):
psql -h 127.0.0.1 -U coremis -d pwpdb -q -f pwpdb.sql
```

Do the same for `jobsdb` and `umepdb`. The dump may come from an older version than the
code you cloned. Starting each instance with `--migrate` (step 10) brings it up to date.

### B. Build empty databases

Migrations don't create openIMIS's base tables, such as `tblUsers`. Load those first from
openIMIS's PostgreSQL scripts, and add the JSON-schema extension:

```bash
git clone --depth=1 --branch=develop https://github.com/openimis/database_postgresql.git /tmp/database_postgresql
cd /tmp/database_postgresql
bash concatenate_files.sh   # writes output/fullDemoDatabase.sql and output/EmptyDatabase.sql

for db in pwpdb jobsdb umepdb; do
  createdb -h 127.0.0.1 -U coremis "$db"
  psql -h 127.0.0.1 -U coremis -d "$db" -q -f output/fullDemoDatabase.sql
  psql -h 127.0.0.1 -U coremis -d "$db" -c 'CREATE EXTENSION IF NOT EXISTS "postgres-json-schema"'
done
```

Then apply the migrations, with the scheduler off. If `SCHEDULER_AUTOSTART=True` is set while
a database is still empty, the migrations fail with
`relation "django_apscheduler_djangojob" does not exist`.

```bash
cd ~/projects/coremis
for instance in pwp jobsnow umep; do
  SCHEDULER_AUTOSTART=False scripts/runserver.sh "$instance" manage migrate --noinput
done
```

Each one takes several minutes. Then sign in with openIMIS's demo administrator: user
`Admin`, password `admin123`. Change that password if anyone else can reach your machine.

## 10. Start the instances

Start one instance first, with `--migrate`, to apply any migrations its database is missing:

```bash
cd ~/projects/coremis
scripts/runserver.sh pwp --migrate
```

On this first start the script:

- checks that `pwpdb` exists;
- creates the RabbitMQ vhost `coremis`;
- creates and builds the language pack worktree
  `frontend/openimis-fe-coremis_language_pack_js-pwp`;
- starts Django, Celery and the frontend dev server.

The first frontend build takes several minutes. Wait for `[frontend]` to report
`Compiled successfully` or `webpack compiled`.

Then open **http://pwp.localhost:3000/front** in a browser on Windows. WSL forwards
`localhost` ports to Windows, and browsers send any `*.localhost` address to your own machine.

To run the other instances, open a new terminal for each one:

```bash
scripts/runserver.sh jobsnow --migrate   # http://jobsnow.localhost:3001/front
scripts/runserver.sh umep --migrate      # http://umep.localhost:3002/front
```

After the first start you only need `--migrate` when you pull code with new migrations.
To stop an instance, press Ctrl-C in its terminal, or from another terminal run
`scripts/runserver.sh <instance> stop`. Each service's log is in `logs/<instance>/`.

> Always open each instance at its own address: `pwp.localhost`, `jobsnow.localhost` or
> `umep.localhost`, never plain `localhost`. Instances on plain `localhost` share login
> cookies and sign you in as the wrong user. [README.md](README.md#running-several-instances)
> explains why.

## Checking a new machine

Each of these should succeed before you start an instance:

```bash
systemctl is-active postgresql rabbitmq-server                        # active, active
psql -h 127.0.0.1 -U coremis -d postgres -Atc 'select datname from pg_database' | grep -E 'pwpdb|jobsdb|umepdb'
curl -s -o /dev/null -w '%{http_code}\n' -u 'coremis:<broker password>' http://localhost:15672/api/whoami   # 200
~/projects/coremis/venv/bin/python -c 'import core, social_protection; print("backend ok")'
ls ~/projects/coremis/frontend/openimis-fe_js/node_modules/@openimis | head -3
ls ~/projects/coremis/frontend/openimis-fe-coremis_language_pack_js/node_modules | head -3
```

## Troubleshooting

| What you see | What to do |
|--------------|------------|
| `Database pwpdb does not exist.` | Create it (step 9). The name must match `DB_NAME` in `configs/<instance>.env`. |
| `Could not connect to PostgreSQL to check pwpdb.` | Check that PostgreSQL is running (`systemctl status postgresql`) and that `PSQL_DB_*` in `.env` are right. |
| `Could not check the RabbitMQ vhost … ('000')` | RabbitMQ isn't running, or the management plugin is off (step 5). |
| `Could not check the RabbitMQ vhost … ('401')` | The broker user or password in `CELERY_BROKER_URL` is wrong. |
| `Could not create the RabbitMQ vhost` | The broker user isn't an administrator: `sudo rabbitmqctl set_user_tags coremis administrator`. |
| `… node_modules is missing: run yarn install there first.` | Run step 8 in the folder it names. |
| `yarn is not on the PATH.` | Open a new terminal after installing nvm, or run `nvm use 24`. |
| `relation "tblUsers" does not exist` during migrate | The database was created without openIMIS's base tables. Load them as in step 9B. |
| `relation "django_apscheduler_djangojob" does not exist` | Run that first migrate with `SCHEDULER_AUTOSTART=False` (step 9B). |
| `msr_etl: failed to register scheduled tasks` in the Django log | Harmless on an empty database (step 9B): the ETL schedule isn't configured there. |
| `extension "postgres-json-schema" is not available` | Install the extension's files (step 4). |
| `ENOSPC: System limit for number of file watchers reached` | Raise the file-watch limit (step 2). |
| The frontend dev server or WSL stops without an error | WSL ran out of memory. Raise `memory` in `.wslconfig` (step 1), or run fewer instances. |
| PostgreSQL or RabbitMQ isn't running after WSL restarts | systemd is off. See step 1, or start them with `sudo systemctl start postgresql rabbitmq-server`. |
| You're signed in as the wrong user | You opened two instances on plain `localhost`. Use the `<instance>.localhost` addresses. |

[README.md](README.md#troubleshooting) covers problems with the script itself: ports in use,
the wrong language pack wording and webpack cache errors.
