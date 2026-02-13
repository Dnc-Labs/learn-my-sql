-- ============================================================
-- TEST: InnoDB Row-Level Lock
-- Chạy file này ở Session A, đồng thời chạy file khác ở Session B
-- ============================================================
-- Session A: UPDATE rows 1-10 (giữ transaction mở 10 giây)
-- Session B: UPDATE rows 50000-50010 (khác row hoàn toàn)
-- Kỳ vọng: Session B KHÔNG bị block vì InnoDB lock ở cấp ROW

SELECT 'SESSION A: InnoDB - Updating rows 1-10, holding 10 seconds...' AS info;
SET @start = NOW(6);

BEGIN;
UPDATE engine_innodb SET val = val + 1 WHERE id BETWEEN 1 AND 10;
SELECT SLEEP(10);
COMMIT;

SET @end = NOW(6);
SELECT 'SESSION A done' AS info, TIMESTAMPDIFF(MICROSECOND, @start, @end) / 1000000 AS seconds;
