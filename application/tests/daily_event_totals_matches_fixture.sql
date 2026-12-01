{{ config(enabled=target.name == 'ddia') }}

{% set expect_late_event = var("expect_late_event", false) %}
{% set include_old_late_event = var("include_old_late_event", false) %}

with expected as (
    select *
    from (
        values
            {% if expect_late_event %}
                ('acct-a', date '2026-01-08', 3, 12),
            {% else %}
                ('acct-a', date '2026-01-08', 2, 8),
            {% endif %}
            ('acct-b', date '2026-01-09', 1, 7),
            ('acct-a', date '2026-01-10', 1, 10)
            {% if include_old_late_event %}
                , ('acct-a', date '2026-01-02', 1, 100)
            {% endif %}
    ) as expected_rows(account_id, event_date, event_count, total_amount)
), actual as (
    select account_id, event_date, event_count, total_amount
    from {{ ref('daily_event_totals') }}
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
