-- Read-only verification on an isolated PostgreSQL restore. Do not repair
-- or delete data here. Missing targets are intentional unavailable links.
\set ON_ERROR_STOP on
BEGIN TRANSACTION READ ONLY;

SELECT 'record_types' AS entity, count(*) FROM record_types
UNION ALL SELECT 'record_sources', count(*) FROM record_sources
UNION ALL SELECT 'output_records', count(*) FROM output_records
UNION ALL SELECT 'summary_records', count(*) FROM summary_records
UNION ALL SELECT 'record_external_keys', count(*) FROM record_external_keys
UNION ALL SELECT 'output_record_tags', count(*) FROM output_record_tags
UNION ALL SELECT 'summary_record_tags', count(*) FROM summary_record_tags
UNION ALL SELECT 'record_links', count(*) FROM record_links
UNION ALL SELECT 'record_intent_receipts', count(*) FROM record_intent_receipts
UNION ALL SELECT 'reminder_rest_facts', count(*) FROM reminder_rest_facts;

DO $$
DECLARE bad bigint;
BEGIN
  WITH records AS (
    SELECT user_id,id,type_id,source_id,external_id,deleted_at,local_revision,source_revision,'output' AS kind
    FROM output_records
    UNION ALL
    SELECT user_id,id,type_id,source_id,external_id,deleted_at,local_revision,source_revision,'summary'
    FROM summary_records
  ), issues AS (
    SELECT 1 FROM records r LEFT JOIN record_types t
      ON t.id=r.type_id AND t.user_id=r.user_id AND t.kind=r.kind
      WHERE t.id IS NULL
    UNION ALL SELECT 1 FROM records r LEFT JOIN record_sources s
      ON s.id=r.source_id AND s.user_id=r.user_id
      WHERE r.source_id IS NOT NULL AND s.id IS NULL
    UNION ALL SELECT 1 FROM records r LEFT JOIN record_external_keys k
      ON k.user_id=r.user_id AND k.source_id=r.source_id AND k.external_id=r.external_id
      AND k.kind=r.kind AND k.record_id=r.id
      AND (k.deleted_at IS NULL)=(r.deleted_at IS NULL)
      WHERE r.source_id IS NOT NULL AND k.record_id IS NULL
    UNION ALL SELECT 1 FROM record_external_keys k LEFT JOIN records r
      ON r.user_id=k.user_id AND r.source_id=k.source_id AND r.external_id=k.external_id
      AND r.kind=k.kind AND r.id=k.record_id
      AND (k.deleted_at IS NULL)=(r.deleted_at IS NULL)
      WHERE r.id IS NULL
    UNION ALL SELECT 1 FROM output_record_tags l LEFT JOIN output_records r
      ON r.id=l.record_id LEFT JOIN tags t ON t.id=l.tag_id AND t.user_id=r.user_id
      WHERE r.id IS NULL OR t.id IS NULL OR t.deleted_at IS NOT NULL
    UNION ALL SELECT 1 FROM summary_record_tags l LEFT JOIN summary_records r
      ON r.id=l.record_id LEFT JOIN tags t ON t.id=l.tag_id AND t.user_id=r.user_id
      WHERE r.id IS NULL OR t.id IS NULL OR t.deleted_at IS NOT NULL
    UNION ALL SELECT 1 FROM record_links l LEFT JOIN records r
      ON r.kind=l.record_kind AND r.id=l.record_id AND r.user_id=l.user_id
      WHERE r.id IS NULL
    UNION ALL SELECT 1 FROM record_links l JOIN tasks t
      ON l.target_kind='task' AND t.id=l.target_id WHERE t.user_id<>l.user_id
    UNION ALL SELECT 1 FROM record_links l JOIN habits h
      ON l.target_kind='habit' AND h.id=l.target_id WHERE h.user_id<>l.user_id
    UNION ALL SELECT 1 FROM record_links l JOIN work_sessions s
      ON l.target_kind='session' AND s.id=l.target_id WHERE s.user_id<>l.user_id
    UNION ALL SELECT 1 FROM record_intent_receipts i LEFT JOIN records r
      ON r.user_id=i.user_id AND r.kind=i.kind AND r.id=i.record_id
      WHERE r.id IS NULL OR r.local_revision<i.local_revision OR r.source_revision<i.source_revision
  ) SELECT count(*) INTO bad FROM issues;
  IF bad <> 0 THEN
    RAISE EXCEPTION 'record restore integrity failed: % violations', bad;
  END IF;
END $;

DO $
DECLARE bad bigint;
BEGIN
  SELECT count(*) INTO bad FROM (
    SELECT 1 FROM reminder_rest_facts f LEFT JOIN users u ON u.id = f.user_id
      WHERE u.id IS NULL OR f.id <= 0 OR f.client_key !~ '^rest-[0-9a-f]{32}

         OR f.device_id !~ '^[0-9a-f]{64}
 OR f.duration_seconds <= 0
         OR f.ended_at <= f.started_at
         OR floor(extract(epoch FROM f.ended_at - f.started_at)) <> f.duration_seconds
    UNION ALL
    SELECT 1 FROM reminder_rest_facts GROUP BY user_id, client_key HAVING count(*) > 1
  ) issues;
  IF bad <> 0 THEN
    RAISE EXCEPTION 'rest fact restore integrity failed: % violations', bad;
  END IF;
END $;
COMMIT;
