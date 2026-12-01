{% macro normalize_person_name(first_name, last_name) %}
nullif(btrim(concat_ws(' ', {{ first_name }}, {{ last_name }})), '')
{% endmacro %}
