-- Requirement B3: no address that took part in a coinbase transaction in the
-- window may appear in the mart. Returns any that slipped through.
with coinbase_addresses as (
    select distinct address
    from {{ ref('stg_crypto_bitcoin_cash__transactions') }} as t,
        unnest(array_concat(
            array(select a from unnest(t.inputs) as i, unnest(i.addresses) as a),
            array(select a from unnest(t.outputs) as o, unnest(o.addresses) as a)
        )) as address
    where t.is_coinbase
)
select b.address
from {{ ref('address_balances') }} as b
join coinbase_addresses as c using (address)
