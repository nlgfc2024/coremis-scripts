#!/usr/bin/env bash
# Export an openIMIS instance's active configuration for a UAT readiness check.
#
# Run from the openimis-dist_dkr folder on the server (it reads DB_USER and DB_NAME from .env).
# Writes uat-config_<instance>_<timestamp>.sql:
#   1. every active ModuleConfiguration row as an INSERT ... ON CONFLICT upsert (re-runnable)
#   2. the programme set-up kept outside module configuration, as SQL comments:
#      benefit plans, payment plans and task groups (executor counts only, no user names)
#
# The file holds whatever the configurations hold, including source credentials (e.g. msr_etl).
# Keep it local; do not commit it or share it in chat.
set -euo pipefail

INSTANCE="${1:-instance}"
set -a; [ -f .env ] && . ./.env; set +a
OUT="uat-config_${INSTANCE}_$(date +%Y%m%d-%H%M).sql"
PSQL=(docker compose exec -T db psql -U "${DB_USER:-IMISuser}" -d "${DB_NAME:-IMIS}" -At -v ON_ERROR_STOP=1)

"${PSQL[@]}" > "$OUT" <<'SQL'
SELECT '-- Module configurations (active), exported ' || now()::text;
SELECT format(
  'INSERT INTO "core_ModuleConfiguration" (id, module, layer, version, config, is_exposed, is_disabled_until) VALUES (%L, %L, %L, %L, %L, %L, NULL) ON CONFLICT (id) DO UPDATE SET module = EXCLUDED.module, layer = EXCLUDED.layer, version = EXCLUDED.version, config = EXCLUDED.config, is_exposed = EXCLUDED.is_exposed, is_disabled_until = NULL;',
  id, module, layer, version, config, is_exposed)
FROM "core_ModuleConfiguration"
WHERE is_disabled_until IS NULL OR is_disabled_until < now()
ORDER BY layer, module;

SELECT '';
SELECT '-- Benefit plans (not deleted): code | name | type | valid from-to | max_beneficiaries | json_ext | beneficiary_data_schema properties';
SELECT format('-- %s | %s | %s | %s to %s | %s | %s | %s',
  code, name, type, "DateValidFrom"::date, coalesce("DateValidTo"::date::text, 'open'), coalesce(max_beneficiaries::text, '-'),
  coalesce("Json_ext"::text, '{}'),
  coalesce((beneficiary_data_schema::jsonb -> 'properties')::text, '{}'))
FROM social_protection_benefitplan
WHERE NOT "isDeleted"
ORDER BY code;

SELECT '';
SELECT '-- Payment plans (not deleted): code | name | benefit plan | valid from-to | calculation | calculation_rule parameters';
SELECT format('-- %s | %s | %s | %s to %s | %s | %s',
  pp."Code", pp."Name", coalesce(bp.code, pp."BenefitPlanID"::text), pp."DateValidFrom"::date, coalesce(pp."DateValidTo"::date::text, 'open'), pp."calculationUUID",
  coalesce((pp."Json_ext"::jsonb -> 'calculation_rule')::text, '{}'))
FROM "tblPaymentPlan" pp
LEFT JOIN social_protection_benefitplan bp ON bp."UUID"::text = pp."BenefitPlanID"::text
WHERE NOT pp."isDeleted"
ORDER BY bp.code, pp."Code";

SELECT '';
SELECT '-- Task groups (active): code | completion_policy | json_ext (task_sources) | executors';
SELECT format('-- %s | %s | %s | %s executor(s)',
  tg.code, tg.completion_policy, coalesce(tg."Json_ext"::text, '{}'),
  (SELECT count(*) FROM tasks_management_taskexecutor te WHERE te.task_group_id = tg."UUID" AND NOT te."isDeleted"))
FROM tasks_management_taskgroup tg
WHERE NOT tg."isDeleted"
ORDER BY tg.code;
SQL

echo "Wrote $OUT ($(grep -c '^INSERT' "$OUT") module configurations)"
