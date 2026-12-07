{#
    Staging: the last three months of bitcoin_cash transactions.

    Grain: one row per transaction, like the source (decision D-14).
    Only the columns the mart needs are selected. BigQuery bills per column
    read, including fields inside nested records, so this reads ~4 GB rather
    than ~20 GB for SELECT *.

    Two date filters (decision D-13):
      - block_timestamp_month (the partition column, as constants):
        BigQuery skips every month outside the window BEFORE reading. This
        is what keeps the cost down.
      - block_timestamp: trims the first included month to exactly three
        months. This is for accuracy.
#}

{% set window = get_window_bounds() %}

with source as (

    select * from {{ source('crypto_bitcoin_cash', 'transactions') }}
    where block_timestamp_month between date '{{ window.start_month }}' and date '{{ window.end_month }}'
      and block_timestamp >  timestamp '{{ window.start_ts }}'
      and block_timestamp <= timestamp '{{ window.end_ts }}'

)

select
    `hash`                as transaction_hash,
    block_timestamp,
    block_timestamp_month,
    is_coinbase,
    -- Keep only addresses and value from each input / output.
    array(select as struct i.addresses, i.value from unnest(inputs) as i)  as inputs,
    array(select as struct o.addresses, o.value from unnest(outputs) as o) as outputs
from source
