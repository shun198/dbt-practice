select
    event_id,
    case
        when event_id is null then 'missing event_id'
        when account_id is null then 'missing account_id'
        when event_date is null then 'missing event_date'
        when ingested_at is null then 'missing ingested_at'
        when event_amount is null then 'missing event_amount'
    end as rejection_reason
from {{ ref('practice_events') }}
where event_id is null
   or account_id is null
   or event_date is null
   or ingested_at is null
   or event_amount is null
