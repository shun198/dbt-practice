{{ config(enabled=target.name == 'ddia') }}

with expected as (
    select 'evt-null-account'::text as event_id,
           'missing account_id'::text as rejection_reason
    union all
    select null::text, 'missing event_id'::text
), actual as (
    select event_id, rejection_reason
    from {{ ref('practice_event_rejections') }}
), missing as (
    select * from expected
    except
    select * from actual
), unexpected as (
    select * from actual
    except
    select * from expected
)

select 'missing' as difference, * from missing
union all
select 'unexpected' as difference, * from unexpected
