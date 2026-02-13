-- Session B: UPDATE rows khác hoàn toàn (50000-50010)
SELECT SLEEP(1);
SELECT 'SESSION B: InnoDB - Updating rows 50000-50010...' AS info;
SET @start = NOW(6);

BEGIN;
UPDATE engine_innodb SET val = val + 1 WHERE id BETWEEN 50000 AND 50010;
COMMIT;

SET @end = NOW(6);
SELECT 'SESSION B done' AS info, TIMESTAMPDIFF(MICROSECOND, @start, @end) / 1000000 AS seconds;
