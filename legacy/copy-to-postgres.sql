\set ON_ERROR_STOP on
SET search_path TO public;
SET session_replication_role = replica;
DO $$
DECLARE
    target_table record;
    column_names text;
    source_values text;
    truncate_tables text;
BEGIN
    SELECT string_agg(format('public.%I', tablename), ', ')
      INTO truncate_tables
      FROM pg_tables
     WHERE schemaname = 'public' AND tablename <> 'db_migrations';
    EXECUTE 'TRUNCATE TABLE ' || truncate_tables || ' RESTART IDENTITY CASCADE';

    FOR target_table IN
        SELECT tablename FROM pg_tables
         WHERE schemaname = 'public' AND tablename <> 'db_migrations'
    LOOP
        IF to_regclass(format('mattermost.%I', target_table.tablename)) IS NOT NULL THEN
            SELECT string_agg(format('%I', target_column.attname), ', ' ORDER BY target_column.attnum),
                   string_agg(format('%I::text::%s', target_column.attname,
                                     format_type(target_column.atttypid, target_column.atttypmod)),
                              ', ' ORDER BY target_column.attnum)
              INTO column_names, source_values
              FROM pg_attribute target_column
              JOIN pg_attribute source_column
                ON source_column.attrelid = to_regclass(format('mattermost.%I', target_table.tablename))
               AND source_column.attname = target_column.attname
               AND source_column.attnum > 0 AND NOT source_column.attisdropped
             WHERE target_column.attrelid = to_regclass(format('public.%I', target_table.tablename))
               AND target_column.attnum > 0 AND NOT target_column.attisdropped
               AND target_column.attgenerated = '';
            IF column_names IS NOT NULL THEN
                EXECUTE format('INSERT INTO public.%I (%s) SELECT %s FROM mattermost.%I',
                               target_table.tablename, column_names, source_values, target_table.tablename);
            END IF;
        END IF;
    END LOOP;
END $$;
UPDATE public.fileinfo AS file
   SET channelid = post.channelid
  FROM public.posts AS post
 WHERE file.postid = post.id
   AND (file.channelid IS NULL OR file.channelid = '');
SET session_replication_role = origin;
DROP SCHEMA mattermost CASCADE;
ALTER DATABASE mattermost SET search_path TO public;
