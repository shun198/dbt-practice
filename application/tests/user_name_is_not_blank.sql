select id
from {{ ref('user_name') }}
where full_name is not null
  and btrim(full_name) = ''
