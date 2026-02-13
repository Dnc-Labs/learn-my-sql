-- Seed 100K rows vào cả 2 bảng bằng batch insert (nhanh hơn row-by-row 100x)
-- Technique: dùng số từ information_schema để generate rows, không cần loop

SET SESSION cte_max_recursion_depth = 200000;

INSERT INTO engine_innodb (val, data)
WITH RECURSIVE nums AS (
  SELECT 1 AS n
  UNION ALL
  SELECT n + 1 FROM nums WHERE n < 100000
)
SELECT n, CONCAT('row-', n) FROM nums;

INSERT INTO engine_myisam (val, data)
WITH RECURSIVE nums AS (
  SELECT 1 AS n
  UNION ALL
  SELECT n + 1 FROM nums WHERE n < 100000
)
SELECT n, CONCAT('row-', n) FROM nums;

SELECT 'engine_innodb' AS tbl, COUNT(*) AS cnt FROM engine_innodb
UNION ALL
SELECT 'engine_myisam', COUNT(*) FROM engine_myisam;
