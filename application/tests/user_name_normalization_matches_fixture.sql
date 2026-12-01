with inputs(name_case, first_name, last_name, expected_full_name) as (
    values
        ('complete', 'Ada', 'Lovelace', 'Ada Lovelace'),
        ('first only', 'Ada', null::text, 'Ada'),
        ('both missing', null::text, null::text, null::text),
        ('whitespace only', '  ', ' ', null::text)
), actual as (
    select
        name_case,
        {{ normalize_person_name('first_name', 'last_name') }} as full_name,
        expected_full_name
    from inputs
)

select name_case
from actual
where full_name is distinct from expected_full_name
