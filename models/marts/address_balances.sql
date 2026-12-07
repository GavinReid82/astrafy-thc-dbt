{#
    Mart: per-address net balance change over the staging window, excluding
    any address involved in a coinbase transaction.

    Grain: one row per address.

    IMPORTANT: this is NOT an address's true on-chain balance (decision D-06).
    Staging holds only the last three months, so the figures are the net flow
    of value during that window: received minus spent. It can be negative when
    coins received before the window are spent inside it. A true balance needs
    the full history (~147 GB per run); see the README.

    Bitcoin Cash has no account balances. Each transaction spends earlier
    outputs (its inputs) and creates new ones (its outputs), so per address:
        received = sum of output values paid to the address
        sent     = sum of input values spent from the address
        net      = received - sent

    Coinbase exclusion (decision D-07): a coinbase transaction is the block-
    reward transaction that creates new coins (is_coinbase = true). Any address
    on either side of one within the window is excluded. In practice these are
    miners: coinbase inputs carry no addresses (verified: 0 across 15,000).
#}

with transactions as (

    select * from {{ ref('stg_crypto_bitcoin_cash__transactions') }}

),

-- One row per address per input/output: value received (+) or spent (-).
address_movements as (

    select
        t.transaction_hash,
        t.is_coinbase,
        address,
        'sent' as direction,
        i.value as value_satoshis
    from transactions as t,
        unnest(t.inputs) as i,
        unnest(i.addresses) as address

    union all

    select
        t.transaction_hash,
        t.is_coinbase,
        address,
        'received' as direction,
        o.value as value_satoshis
    from transactions as t,
        unnest(t.outputs) as o,
        unnest(o.addresses) as address

),

coinbase_addresses as (

    select distinct address
    from address_movements
    where is_coinbase

),

per_address as (

    select
        address,
        sum(if(direction = 'received', value_satoshis, 0))  as received_satoshis,
        sum(if(direction = 'sent', value_satoshis, 0))      as sent_satoshis,
        count(distinct transaction_hash)                    as transaction_count
    from address_movements
    group by address

),

window_bounds as (

    select
        min(block_timestamp) as window_start,
        max(block_timestamp) as window_end
    from transactions

)

select
    p.address,
    p.received_satoshis,
    p.sent_satoshis,
    p.received_satoshis - p.sent_satoshis                       as net_balance_change_satoshis,
    -- 1 BCH = 100,000,000 satoshis
    (p.received_satoshis - p.sent_satoshis) / 100000000         as net_balance_change_bch,
    p.transaction_count,
    w.window_start,
    w.window_end
from per_address as p
cross join window_bounds as w
-- Anti-join rather than NOT IN: NOT IN returns no rows at all if the
-- subquery contains a NULL.
where not exists (
    select 1
    from coinbase_addresses as c
    where c.address = p.address
)
