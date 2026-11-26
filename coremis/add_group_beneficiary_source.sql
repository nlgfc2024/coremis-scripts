-- Jobs Now: route household beneficiary (GroupBeneficiaryService) tasks to task group 202612496.
-- The task group form cannot offer this source (no frontend module contributes it), so set it here.
-- Writes; run once. Safe to re-run: it adds the source only if missing and routes only unrouted tasks.
BEGIN;

UPDATE tasks_management_taskgroup
SET "Json_ext" = jsonb_set(coalesce("Json_ext", '{}'::jsonb), '{task_sources}',
                           coalesce("Json_ext" -> 'task_sources', '[]'::jsonb) || '["GroupBeneficiaryService"]'::jsonb),
    "DateUpdated" = now()
WHERE code = '202612496' AND NOT "isDeleted"
  AND NOT coalesce("Json_ext" -> 'task_sources', '[]'::jsonb) ? 'GroupBeneficiaryService';

-- Tasks created before the source was added never reached a group; route them as the backend would have.
UPDATE tasks_management_task t
SET task_group_id = tg."UUID", status = 'ACCEPTED', "DateUpdated" = now()
FROM tasks_management_taskgroup tg
WHERE tg.code = '202612496' AND NOT tg."isDeleted"
  AND t.source = 'GroupBeneficiaryService' AND t.task_group_id IS NULL
  AND t.status = 'RECEIVED' AND NOT t."isDeleted";

SELECT code, "Json_ext" -> 'task_sources' ? 'GroupBeneficiaryService' AS has_group_beneficiary_source
FROM tasks_management_taskgroup WHERE code = '202612496';
SELECT t.status, count(*) AS group_beneficiary_tasks FROM tasks_management_task t
JOIN tasks_management_taskgroup tg ON tg."UUID" = t.task_group_id
WHERE tg.code = '202612496' AND t.source = 'GroupBeneficiaryService' AND NOT t."isDeleted"
GROUP BY t.status;

COMMIT;