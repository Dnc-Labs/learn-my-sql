# Bài 2: InnoDB vs MyISAM — Lock Behavior

## Storage Engine là gì?

Storage Engine quyết định **cách MySQL lưu trữ data** và **cách xử lý concurrent access**.
MySQL cho phép mỗi bảng dùng engine khác nhau. Nhưng production → luôn dùng InnoDB.

## So sánh InnoDB vs MyISAM

| Đặc điểm | InnoDB | MyISAM |
|---|---|---|
| Lock level | **Row-level** | **Table-level** |
| Transaction (ACID) | Có | Không |
| Crash recovery | Có (redo log / WAL) | Không — data có thể corrupt |
| Foreign key | Có | Không |
| `COUNT(*)` không WHERE | Phải scan (chậm) | Trả ngay (lưu sẵn metadata) |
| Fulltext index | Có (từ MySQL 5.6) | Có |
| Mặc định | Từ MySQL 5.5+ | Trước MySQL 5.5 |

## Row-level lock vs Table-level lock

### InnoDB — Row-level lock

```
Session A: UPDATE orders SET ... WHERE id = 1;    → lock row id=1
Session B: UPDATE orders SET ... WHERE id = 9999;  → ✅ OK ngay (row khác)
Session C: UPDATE orders SET ... WHERE id = 1;     → ❌ Chờ (cùng row)
```

InnoDB chỉ lock **đúng rows đang thao tác**. Các rows khác hoàn toàn tự do.

### MyISAM — Table-level lock

```
Session A: UPDATE orders SET ... WHERE id = 1;     → lock CẢ BẢNG
Session B: UPDATE orders SET ... WHERE id = 9999;   → ❌ Chờ (bảng bị lock)
Session C: SELECT * FROM orders WHERE id = 5;       → ❌ Chờ (write lock block cả read)
```

MyISAM lock **toàn bộ bảng** khi write. Mọi session khác (kể cả read) đều phải chờ.

## Thí nghiệm thực hành

### Setup

```sql
CREATE TABLE engine_innodb (
  id INT AUTO_INCREMENT PRIMARY KEY,
  val INT NOT NULL,
  data VARCHAR(100)
) ENGINE=InnoDB;

CREATE TABLE engine_myisam (
  id INT AUTO_INCREMENT PRIMARY KEY,
  val INT NOT NULL,
  data VARCHAR(100)
) ENGINE=MyISAM;

-- Insert 100K rows
SET SESSION cte_max_recursion_depth = 200000;

INSERT INTO engine_innodb (val, data)
WITH RECURSIVE nums AS (
  SELECT 1 AS n UNION ALL SELECT n+1 FROM nums WHERE n < 100000
)
SELECT n, CONCAT('row-', n) FROM nums;

INSERT INTO engine_myisam (val, data)
WITH RECURSIVE nums AS (
  SELECT 1 AS n UNION ALL SELECT n+1 FROM nums WHERE n < 100000
)
SELECT n, CONCAT('row-', n) FROM nums;
```

### Test InnoDB (2 tab trong Workbench)

**Tab 1:**
```sql
BEGIN;
UPDATE engine_innodb SET val = val + 1 WHERE id BETWEEN 1 AND 10;
-- DỪNG — chưa commit
```

**Tab 2:**
```sql
-- Update rows KHÁC → xong ngay
UPDATE engine_innodb SET val = val + 1 WHERE id BETWEEN 50000 AND 50010;

-- Update CÙNG rows → bị block, chờ Tab 1 commit
UPDATE engine_innodb SET val = val + 1 WHERE id BETWEEN 1 AND 10;
```

**Tab 1:**
```sql
COMMIT;  -- Tab 2 tự động chạy xong
```

### Test MyISAM (2 tab trong Workbench)

**Tab 1:**
```sql
-- SLEEP(1) mỗi row → giữ table lock ~10s
UPDATE engine_myisam
SET val = val + 1, data = CONCAT(data, IF(SLEEP(1), '', ''))
WHERE id BETWEEN 1 AND 10;
```

**Tab 2 (chạy ngay khi Tab 1 đang chạy):**
```sql
-- Update rows KHÁC nhưng VẪN bị block!
UPDATE engine_myisam SET val = val + 1 WHERE id BETWEEN 50000 AND 50010;
```

### Kết quả

```
InnoDB:  Session B update rows khác → ✅ 0.06s (ngay lập tức)
MyISAM:  Session B update rows khác → ❌ ~8s (chờ table lock)
```

## COUNT(*) — Lợi thế duy nhất của MyISAM

```sql
SELECT COUNT(*) FROM engine_myisam;   -- Trả ngay: O(1), đọc metadata
SELECT COUNT(*) FROM engine_innodb;   -- Phải scan: O(n), đếm từng row
```

### Tại sao InnoDB không lưu sẵn count?

Vì **MVCC** — mỗi transaction có thể "thấy" số rows khác nhau:

```
Transaction A (bắt đầu 10:00): thấy 100,000 rows
Transaction B (10:01): INSERT 1 row → commit → thật sự 100,001 rows
Transaction A (vẫn chạy): SELECT COUNT(*) → vẫn phải trả 100,000
```

Không có 1 con số đúng cho tất cả transactions → phải scan.

### Giải pháp cho COUNT nhanh trong production

- Redis cache: `INCR/DECR` khi INSERT/DELETE
- Summary table: bảng riêng lưu count, update bằng trigger
- Approximate: `SHOW TABLE STATUS LIKE 'table_name'` → cột `Rows` (ước tính)

## Kết luận

> **Production luôn dùng InnoDB.** MyISAM không có transaction, không crash-safe,
> table lock làm nghẽn concurrent writes. MySQL 8.0 đã chuyển cả system tables sang InnoDB.
> MyISAM chỉ còn giá trị lịch sử.
