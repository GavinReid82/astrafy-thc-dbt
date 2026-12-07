-- Every input and output in the window has exactly one address.
-- The mart credits each value to its address; if an input/output ever had
-- several addresses (or none), that attribution would need a rule (D-06).
-- Returns the offending rows; the test passes when it returns none.
select transaction_hash, 'input' as side, array_length(i.addresses) as n
from {{ ref('stg_crypto_bitcoin_cash__transactions') }}, unnest(inputs) as i
where array_length(i.addresses) != 1 or i.addresses is null
union all
select transaction_hash, 'output', array_length(o.addresses)
from {{ ref('stg_crypto_bitcoin_cash__transactions') }}, unnest(outputs) as o
where array_length(o.addresses) != 1 or o.addresses is null
