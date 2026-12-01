{{ config(enabled=target.name == 'ddia') }}

select
    account_id,
    event_date
from {{ ref('daily_event_totals') }}
group by account_id, event_date
having count(*) > 1
