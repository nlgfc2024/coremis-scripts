-- Error recorded when the RMEP enrolment approval failed (task 01a21517-a7bc-...). Read-only.
SELECT u."DateUpdated", u.status, u.source_name, u.error::text AS error
FROM individual_individualdatasourceupload u
WHERE u."UUID"::text = '01a21517-a77c-736c-b6cc-2b03e86fd987';

-- Other failed enrolment approvals in the last two days
SELECT u."DateUpdated", u.source_name, left(u.error::text, 500) AS error
FROM individual_individualdatasourceupload u
WHERE u.status = 'FAIL' AND u.error::text LIKE '%Task Resolve%'
  AND u."DateUpdated" > now() - interval '2 days'
ORDER BY u."DateUpdated" DESC LIMIT 10;