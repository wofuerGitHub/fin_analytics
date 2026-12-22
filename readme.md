# Financial Analytics

A MySQL-backed collection of Python workers for security valuation, portfolio analysis, and risk metrics. The workers read market, fundamental, and portfolio data from a shared database, calculate analytics with pandas, NumPy, and SciPy, and upsert the results into reporting tables.

> [!IMPORTANT]
> This project is research software, not financial advice. Validate the calculations and source data before using any output to make investment decisions.

## What it does

| Worker | Purpose | Main output |
| --- | --- | --- |
| `assetevaluation.py` | Projects EPS using several growth models and estimates future values and implied returns | `eps_analyzed_raw`, `eps_analyzed` |
| `board.py` | Calculates historical and current valuation ratios over a configurable lookback period | `validation_board` |
| `correlation.py` | Calculates one-year performance, volatility, Sharpe ratio, and pairwise return correlation | Configured correlation table |
| `optimization.py` | Compares current holdings with the active security universe and calculates general portfolio allocations | `validation_optimization` |
| `optimization_2.py` | Optimizes an existing portfolio using Sharpe ratio, earnings yield, and book-to-price ratio | `my_portfolio_calculated`, `my_portfolio_overview` |
| `pvs.py` | Calculates annualized performance, volatility, and Sharpe ratio for periods from 1 to 10 years | Configured PVS table |
| `stress_test.py` | Reports the worst rolling three-year drawdown for the current portfolio | Console output only |

The primary workers finish one calculation cycle, wait for the configured `delay`, and then exit. The Docker configuration uses `restart: always` to start the next cycle.

## Requirements

- Python 3.11 or later
- MySQL 8
- Docker with Compose v2, if using the containerized setup
- Existing quote and fundamental data in the source tables; the schema dump creates the database objects but does not populate market data

## Repository layout

```text
.
├── config.json                         # Database, table, logging, and worker settings
├── requirements.txt                    # Pinned Python dependencies
├── docker_analyze_*                    # One Dockerfile per analytics worker
├── docker_start_up.sh                  # Image build and Compose startup helper
└── src
    ├── docker
    │   ├── docker-compose_database.yml # MySQL service
    │   └── docker-compose_analytics.yml# Analytics services
    ├── mysql
    │   └── db_structure_20260711.sql   # MySQL schema and views
    └── python
        ├── mylib                       # Database, logging, and finance helpers
        └── *.py                        # Analytics workers
```

Files prefixed with `old_` are retained for reference and are not part of the current runtime.

## Quick start with local Python

### 1. Create and activate a virtual environment

```bash
python3.11 -m venv .venv
source .venv/bin/activate
python -m pip install --upgrade pip
python -m pip install -r requirements.txt
```

### 2. Start MySQL

The Compose file expects an external volume and network:

```bash
docker volume create fin_db_vol
docker network create default_network
docker compose -f src/docker/docker-compose_database.yml up -d
```

MySQL is exposed only on `127.0.0.1:3311`. The development root password in the Compose file is `fin`; change it before exposing or deploying the database.

### 3. Import the schema

```bash
docker exec -i fin_db mysql -uroot -pfin < src/mysql/db_structure_20260711.sql
```

Create the application account used by the checked-in `config.json`:

```bash
docker exec -it fin_db mysql -uroot -pfin
```

Then run:

```sql
CREATE USER IF NOT EXISTS 'fin'@'%' IDENTIFIED BY 'fin';
GRANT ALL PRIVILEGES ON fin.* TO 'fin'@'%';
FLUSH PRIVILEGES;
```

### 4. Load source data

At minimum, the workers expect data in these tables:

- `_reference_map`: symbol metadata and activation flags
- `eur_ts_quote`: dated prices and price-derived fields
- `eur_fun`: dated fundamental data
- `my_portfolio`: positions, required by the portfolio workers

The exact source and target names are controlled by `config.json`.

### 5. Run a worker

Run commands from the repository root because workers load `config.json` using a relative path:

```bash
python src/python/pvs.py
python src/python/correlation.py
python src/python/board.py
python src/python/optimization.py
python src/python/optimization_2.py
python src/python/assetevaluation.py
```

Asset evaluation optionally accepts an ISO date to evaluate only data available up to that date:

```bash
python src/python/assetevaluation.py 2026-06-30
```

The standalone drawdown report can be run with:

```bash
python src/python/stress_test.py
```

To stop a worker during its configured wait, press <kbd>Ctrl</kbd>+<kbd>C</kbd>.

## Configuration

All active workers read the `analytics` object in `config.json`.

```json
{
  "analytics": {
    "file": {
      "log": "./fin_analytics.log"
    },
    "database": {
      "host": "127.0.0.1",
      "port": "3311",
      "schema": "fin",
      "user": "fin",
      "password": "fin",
      "ssl": false
    }
  }
}
```

Each worker section defines its source and target tables, selected columns, unique keys used for upserts, and its delay in seconds. Database writes use MySQL `INSERT ... ON DUPLICATE KEY UPDATE`, so the configured key list must match a primary or unique key in the target table.

For an SSL connection, add `ssl_ca`, `ssl_cert`, and `ssl_key` to the database object and set `ssl` to `true`.

Do not commit production credentials. Keep a private local configuration or inject a mounted `config.json` when deploying containers.

### Schema compatibility note

The checked-in configuration targets `validation_correlation_2` and `validation_pvs_2`, while the included schema dump defines `validation_correlation` and `validation_pvs`. Before running those two workers, either change the corresponding `table_target` values in `config.json` or create matching target tables in MySQL.

## Running the analytics with Docker

Build the images from the repository root:

```bash
docker build -f docker_analyze_assetevaluation -t fin_analytics_assetevaluation:latest .
docker build -f docker_analyze_board -t fin_analytics_board:latest .
docker build -f docker_analyze_correlation -t fin_analytics_correlation:latest .
docker build -f docker_analyze_optimization_1 -t fin_analytics_optimization_1:latest .
docker build -f docker_analyze_optimization_2 -t fin_analytics_optimization_2:latest .
docker build -f docker_analyze_pvs -t fin_analytics_pvs:latest .
```

Before starting the analytics Compose stack, edit the two bind mounts in `src/docker/docker-compose_analytics.yml` to use absolute paths on your machine:

```yaml
volumes:
  - '/absolute/path/to/fin_analytics/config.json:/code/config.json:ro'
  - '/absolute/path/to/fin_analytics/fin_analytics.log:/code/fin_analytics.log'
```

Create the log file and start the services:

```bash
touch fin_analytics.log
docker compose --project-name fin -f src/docker/docker-compose_analytics.yml up -d
docker compose --project-name fin -f src/docker/docker-compose_analytics.yml logs -f
```

The analytics stack uses host networking. With the provided database settings, this is intended for a Linux Docker host where MySQL is reachable at `127.0.0.1:3311`. On Docker Desktop, host-network behavior varies by version; local Python is the simplest development path, or change the networking and database host to suit the platform.

The current `docker_start_up.sh` references Dockerfiles under `src/docker/`, although the Dockerfiles are stored in the repository root, and it does not build the board image. Use the explicit build commands above unless the helper is updated.

## Server deployment

`deploy.sh` maintains a clean server-side checkout, pulls the selected branch with a fast-forward-only update, builds the worker images, recreates the containers, and checks that they started without restarting.

Prepare the deployment directory once:

```bash
sudo mkdir -p /home/docker/fin_analytics
sudo chown "$USER" /home/docker/fin_analytics
cp config.json /home/docker/fin_analytics/config.json
```

Keep the deployment configuration outside the cloned repository. Then copy `deploy.sh` to the server and deploy all workers:

```bash
./deploy.sh
```

Deploy only one worker by passing its Compose service name:

```bash
./deploy.sh fin_analytics_assetevaluation
```

The following variables customize the deployment:

| Variable | Default |
| --- | --- |
| `ANALYTICS_DEPLOY_ROOT` | `/home/docker/fin_analytics` |
| `ANALYTICS_REPO_URL` | `https://github.com/wofuerGitHub/fin_analytics.git` |
| `ANALYTICS_DEPLOY_BRANCH` | `main` |

The script deliberately refuses to update a checkout with uncommitted changes or one on a different branch. Before recreating a service, it removes an exact-name legacy container only when that container does not belong to the expected `fin` Compose project. For a private repository, set `ANALYTICS_REPO_URL` to an authenticated SSH or HTTPS URL.

## Outputs and logs

- Progress and calculation details are printed to standard output.
- Lifecycle and error messages are appended to the file configured by `analytics.file.log`.
- Result rows are upserted into their configured MySQL target tables.
- `assetevaluation.py` can create plots when `analytics.assetevaluation.plot_chart` is enabled.

## Development notes

There is currently no automated test suite. Before changing calculation logic, test against a copy of the database and compare affected output tables. A lightweight syntax check for the Python sources is:

```bash
python -m compileall -q src/python
```

Some database operations catch broad exceptions and only write to the log. When a worker appears to stop without a traceback, inspect `fin_analytics.log` and the container logs first.

## License

Released under the [MIT License](LICENSE).
