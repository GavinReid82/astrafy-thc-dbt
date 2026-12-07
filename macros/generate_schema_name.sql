{#
    Decides which BigQuery dataset a model is written to (decision D-04).

    dbt's default joins the target's schema and the model's custom schema,
    e.g. "ci" + "staging" -> "ci_staging". That is what we want for dev and ci.
    For prod we want the plain production datasets ("staging", "marts"), so the
    custom schema is used on its own.

    | target   | +schema  | dataset      |
    |----------|----------|--------------|
    | dev / ci | staging  | ci_staging   |
    | dev / ci | marts    | ci_marts     |
    | prod     | staging  | staging      |
    | prod     | marts    | marts        |

    All four datasets are created by Terraform; dbt never creates datasets,
    which keeps the service account's permissions narrow (D-03).
#}
{% macro generate_schema_name(custom_schema_name, node) -%}
    {%- if custom_schema_name is none -%}
        {{ target.schema }}
    {%- elif target.name == 'prod' -%}
        {{ custom_schema_name | trim }}
    {%- else -%}
        {{ target.schema }}_{{ custom_schema_name | trim }}
    {%- endif -%}
{%- endmacro %}
