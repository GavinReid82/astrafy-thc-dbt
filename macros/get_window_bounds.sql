{#
    Returns the bounds of the "last three months" window (decisions D-05, D-13).

    Why a macro and not a subquery in the model:
    BigQuery only skips partitions when the filter on the partition column is
    known BEFORE the query runs (a constant). A filter computed by a subquery,
    e.g. `>= (SELECT MAX(block_timestamp) ...)`, is not, so BigQuery would scan
    the whole ~1 TB table (measured with a dry run). This macro looks the dates
    up first, cheaply, and the model receives them as constants.

    Lookups (only at execution time; `dbt parse` gets placeholders):
      1. Newest partition, from INFORMATION_SCHEMA.PARTITIONS (metadata, 10 MB).
      2. MAX(block_timestamp) within that one partition only (a few MB).
      3. Window start = end - 3 calendar months.

    Set the `window_end_timestamp` var to pin the end and skip lookups 1-2.

    Returns a dict of strings:
      start_ts, end_ts       'YYYY-MM-DD HH:MM:SS' (UTC)
      start_month, end_month 'YYYY-MM-DD' (first day of month; partition values)
#}
{% macro get_window_bounds() %}

    {% if not execute %}
        {{ return({
            'start_ts': '1970-01-01 00:00:00', 'end_ts': '1970-01-01 00:00:00',
            'start_month': '1970-01-01', 'end_month': '1970-01-01'
        }) }}
    {% endif %}

    {% set source_table = source('crypto_bitcoin_cash', 'transactions') %}
    {% set pinned_end = var('window_end_timestamp', none) %}

    {% if pinned_end %}
        {% set end_expr = "timestamp('" ~ pinned_end ~ "')" %}
    {% else %}
        {# 1. Newest partition from metadata. partition_id is 'YYYYMMDD'. #}
        {% set latest_partition_sql %}
            select format_date('%Y-%m-%d', parse_date('%Y%m%d', max(partition_id)))
            from `{{ source_table.database }}.{{ source_table.schema }}.INFORMATION_SCHEMA.PARTITIONS`
            where table_name = '{{ source_table.identifier }}'
              and partition_id not in ('__NULL__', '__UNPARTITIONED__')
        {% endset %}
        {% set latest_month = run_query(latest_partition_sql).columns[0].values()[0] %}

        {# 2. Newest transaction, reading only the newest partition. #}
        {% set end_expr %}
            (select max(block_timestamp) from {{ source_table }}
             where block_timestamp_month = date '{{ latest_month }}')
        {% endset %}
    {% endif %}

    {# 3. Window start = end - 3 calendar months. TIMESTAMP_SUB has no MONTH
       unit, so the arithmetic is done on DATETIME (UTC). #}
    {% set bounds_sql %}
        with w as (
            select
                {{ end_expr }} as end_ts
        )
        select
            format_timestamp('%Y-%m-%d %H:%M:%S', timestamp(datetime_sub(datetime(end_ts), interval 3 month))) as start_ts,
            format_timestamp('%Y-%m-%d %H:%M:%S', end_ts) as end_ts,
            format_date('%Y-%m-%d', date_trunc(date(datetime_sub(datetime(end_ts), interval 3 month)), month)) as start_month,
            format_date('%Y-%m-%d', date_trunc(date(end_ts), month)) as end_month
        from w
    {% endset %}
    {% set row = run_query(bounds_sql).rows[0] %}

    {% set bounds = {
        'start_ts': row['start_ts'], 'end_ts': row['end_ts'],
        'start_month': row['start_month'], 'end_month': row['end_month']
    } %}
    {{ log("3-month window: " ~ bounds['start_ts'] ~ " -> " ~ bounds['end_ts'] ~ " (partitions " ~ bounds['start_month'] ~ " -> " ~ bounds['end_month'] ~ ")", info=true) }}
    {{ return(bounds) }}

{% endmacro %}
