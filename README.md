# astrafy-thc-dbt

[![dbt CI](https://github.com/GavinReid82/astrafy-thc-dbt/actions/workflows/ci.yml/badge.svg)](https://github.com/GavinReid82/astrafy-thc-dbt/actions/workflows/ci.yml)
[![dbt deploy](https://github.com/GavinReid82/astrafy-thc-dbt/actions/workflows/deploy.yml/badge.svg)](https://github.com/GavinReid82/astrafy-thc-dbt/actions/workflows/deploy.yml)

dbt project for Part 2 of the Astrafy take-home challenge. It transforms `bigquery-public-data.crypto_bitcoin_cash.transactions` into:

1. **Staging:** the last three months of transactions.
2. **Mart:** per-address balance figures over that window, excluding every address involved in a coinbase transaction.

GitHub Actions builds and tests the project on every pull request and deploys it on merge to `main`. The infrastructure (project, datasets, service account, keyless auth) lives in [`astrafy-thc-terraform`](https://github.com/GavinReid82/astrafy-thc-terraform).

## Three things to know first

1. **The source data stops in May 2024** (newest transaction `2024-05-13 23:57:05 UTC`). "The last three months" from *today* would be empty, so the window is measured back from the **newest data**, which the project looks up at run time.
2. **"Current balance" is delivered as the *net balance change over the window*.** A true on-chain balance needs the full history (~147 GB per run, vs ~4 GB here). The columns are named for what they hold, e.g. `net_balance_change_satoshis`, and values can be negative.
3. **"Coinbase" = coinbase *transactions*** (`is_coinbase = true`): the block-reward transactions that create new coins, i.e. miners. Not the exchange, which can't be identified from on-chain data.

## Models

```
bigquery-public-data.crypto_bitcoin_cash.transactions   (~1 TB, partitioned by month)
        │  only Feb 13 → May 13 2024 partitions + needed columns read (3.6 GiB)
        ▼
stg_crypto_bitcoin_cash__transactions   one row per transaction (6.3M rows)
        │  unnest inputs/outputs → address movements, exclude coinbase addresses
        ▼
address_balances                        one row per address (5.7M rows)
```

### `stg_crypto_bitcoin_cash__transactions` (dataset `staging`)
- **Grain:** one row per transaction, as in the source.
- **Columns:** `transaction_hash`, `block_timestamp`, `block_timestamp_month`, `is_coinbase`, and `inputs` / `outputs` reduced to `addresses` + `value`. BigQuery bills per column read, including nested fields, so this reads 3.6 GiB instead of ~20 GB for `SELECT *`.
- **The window, with two filters:**
  - `block_timestamp_month` (the partition column) with **constant** dates: BigQuery skips every month outside the window **before reading**. This is what keeps the cost down.
  - `block_timestamp`: trims to **exactly** three months, `(end − 3 months, end]`.

### `address_balances` (dataset `marts`)

| Column | Meaning |
|---|---|
| `address` | Bitcoin Cash address (unique) |
| `received_satoshis` | Value of outputs paid to the address in the window |
| `sent_satoshis` | Value of earlier outputs the address spent in the window |
| `net_balance_change_satoshis` | received − sent; **negative** if it spent more than it received in the window |
| `net_balance_change_bch` | The same in BCH (1 BCH = 100,000,000 satoshis) |
| `transaction_count` | Distinct transactions involving the address |
| `window_start`, `window_end` | The period the figures cover |

Bitcoin Cash has no account balances: each transaction spends earlier outputs (inputs) and creates new ones (outputs), so received/sent are sums over outputs/inputs per address.

**Results (window 2024-02-13 → 2024-05-13):**
- 5,669,897 addresses.
- **1,102,027 (19%) negative:** these spent coins received before the window, which is why the column isn't called `balance`.
- 76% exactly zero: received and passed on everything, typically because wallets send change to a new address.
- 4,480 coinbase (miner) addresses excluded.

## Why it's cheap: looking up the window first

The obvious filter `WHERE block_timestamp >= (SELECT MAX(block_timestamp) …) - 3 months` scans the **whole 1 TB table** (measured with a dry run), because BigQuery can only skip partitions when the filter is known before the query runs. A subquery's result isn't.

So `macros/get_window_bounds.sql` looks the dates up first:
1. Newest partition from `INFORMATION_SCHEMA.PARTITIONS` (metadata, 10 MB).
2. `MAX(block_timestamp)` within **that one partition** (a few MB).
3. Start = end − 3 calendar months.

The model receives these as constants. To pin the window for a reproducible run:

```bash
dbt build --vars '{window_end_timestamp: "2024-05-13 23:57:05"}'
```

There is also a guardrail: `maximum_bytes_billed` (50 GB) in `profiles.yml` makes any query that would bill more fail instead of running.

## Tests

`dbt build` runs these after each model it depends on. A failure stops later models from being built.

| Test | Protects |
|---|---|
| `unique` / `not_null` on `transaction_hash` | Staging grain |
| `assert_one_address_per_input_output` | Each value is credited to exactly one address. True for all 24.5M outputs in the window; if it ever fails, the attribution rule needs deciding |
| `unique` / `not_null` on `address`, `not_null` on `net_balance_change_satoshis` | Mart grain |
| `assert_no_coinbase_addresses_in_mart` | Requirement: no address that took part in a coinbase transaction |

## Environments and CI/CD

| Target | Writes to | Used by |
|---|---|---|
| `dev` | `ci_staging`, `ci_marts` | local runs |
| `ci` | `ci_staging`, `ci_marts` | `.github/workflows/ci.yml`: every PR (opened / new commit / reopened) |
| `prod` | `staging`, `marts` | `.github/workflows/deploy.yml`: push to `main` |

- **Unreviewed code never touches production.** PRs write to the CI datasets; production changes only on merge, so production reflects `main`. `macros/generate_schema_name.sql` maps targets to datasets. dbt never creates datasets; Terraform does, which keeps the service account's permissions narrow.
- **`dbt build`, not just `dbt run`.** `build` = `run` + `test` in dependency order, so a failing staging test stops the mart from being built on bad data.
- **No keys.** Workflows authenticate with Workload Identity Federation: GitHub's signed OIDC token is exchanged for a ~1-hour token as the Terraform-created `dbt-runner` service account.
- **One CI run at a time** (`concurrency`), because PRs share the CI datasets.

### GitHub repository variables (from `terraform output` in the Terraform repo)

| Variable | Value |
|---|---|
| `GCP_PROJECT_ID` | `astrafy-thc-gr` |
| `GCP_SERVICE_ACCOUNT` | `dbt-runner@astrafy-thc-gr.iam.gserviceaccount.com` |
| `GCP_WORKLOAD_IDENTITY_PROVIDER` | `projects/12627426771/locations/global/workloadIdentityPools/github/providers/github-oidc` |

They're variables, not secrets, because none of them grants access on its own.

## Running locally

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt               # dbt-core 1.12.8 + dbt-bigquery 1.12.5, pinned exactly
gcloud auth application-default login
export DBT_PROFILES_DIR=.
dbt build                                     # target dev → ci_* datasets
```

## Key decisions

The full reasoning, alternatives and trade-offs are in [`docs/decisions.md`](docs/decisions.md). In short:

| Decision | Choice |
|---|---|
| Window anchor | Newest data, looked up from metadata; constants so partitions are pruned |
| Window definition | Exactly 3 calendar months back from the newest transaction |
| "Current balance" | Net change over the window, named honestly |
| Coinbase | `is_coinbase` transactions, both sides, within the window |
| Staging shape | Source grain, only needed columns |
| dbt version | dbt Core v1 (`dbt-core`, as the brief says), pinned exactly |
| CI command | `dbt build` |
| CI isolation | `ci_*` datasets for PRs, deploy on merge |

## Limitations and next steps

- **True all-time balances:** backfill once (~147 GB), then an `incremental` model that adds only new partitions, reprocessing a few recent days in case of chain reorganisations.
- **Coinbase exclusion is window-scoped:** a miner rewarded only before the window isn't excluded.
- **Per-PR datasets** (instead of shared CI datasets) for a larger team; **slim CI** (`state:modified+ --defer`) once there are many models.
- **Separate service accounts** for CI (writes only `ci_*`) and deploy (writes production).
- **Pin actions to commit SHAs** instead of major tags, for supply-chain safety.
- **Atomic deploys:** today a failed mart test after a successful staging build leaves the new staging alongside the old mart.
