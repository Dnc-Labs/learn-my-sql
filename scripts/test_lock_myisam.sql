-- ============================================================
-- TEST: MyISAM Table-Level Lock
-- Session A: UPDATE rows 1-10 (giữ lock 10 giây)
-- ============================================================

SELECT 'SESSION A: MyISAM - Updating rows 1-10, holding 10 seconds...' AS info;
SET @start = NOW(6);

-- MyISAM không có transaction, nhưng UPDATE tự động lấy table write lock
-- Dùng trick: UPDATE với SLEEP để giữ lock lâu
UPDATE engine_myisam SET val = val + 1, data = CONCAT(data, IF(SLEEP(1), '', '')) WHERE id BETWEEN 1 AND 10;

SET @end = NOW(6);
SELECT 'SESSION A done' AS info, TIMESTAMPDIFF(MICROSECOND, @start, @end) / 1000000 AS seconds;
