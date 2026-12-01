{{
    config(
        materialized='incremental',
        incremental_strategy='delete+insert',
        unique_key=['account_id', 'event_date']
    )
}}
{% set ingested_through = var("ingested_through", "9999-12-31 23:59:59") %}
{% if ingested_through is not string %}
  {% do exceptions.raise_compiler_error("ingested_through must use YYYY-MM-DD HH:MM:SS") %}
{% endif %}
{% set parsed_ingested_through = modules.datetime.datetime.strptime(
    ingested_through, "%Y-%m-%d %H:%M:%S"
) %}
{% set normalized_ingested_through = parsed_ingested_through.strftime("%Y-%m-%d %H:%M:%S") %}
{% if normalized_ingested_through != ingested_through %}
  {% do exceptions.raise_compiler_error("ingested_through must use YYYY-MM-DD HH:MM:SS") %}
{% endif %}

with eligible_events as (
    select
        account_id,
        event_date,
        event_amount
    from {{ ref('practice_events') }}
    where event_id is not null
      and account_id is not null
      and event_date is not null
      and event_amount is not null
      and ingested_at <= timestamp '{{ normalized_ingested_through }}'
      {% if is_incremental() %}
      and event_date >= (
          select coalesce(max(event_date) - 6, date '1900-01-01')
          from {{ this }}
      )
      {% endif %}
)

select
    account_id,
    event_date,
    count(*) as event_count,
    sum(event_amount) as total_amount
from eligible_events
group by account_id, event_date
