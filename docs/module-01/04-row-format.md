# Bài 4: Row Format — Cách InnoDB lưu data trong Page

## Row Format là gì?

InnoDB lưu data theo page (16KB). Row Format quyết định **cách rows được sắp xếp bên trong mỗi page**.

4 loại row format:

| Format | Mô tả | Dùng khi |
|---|---|---|
| **DYNAMIC** | Mặc định MySQL 8.0. Cột lớn → chỉ lưu 20-byte pointer inline | Hầu hết mọi trường hợp |
| **COMPACT** | Cột lớn → lưu 768 bytes đầu inline + overflow pointer | Legacy, trước MySQL 5.7 |
| **COMPRESSED** | Nén data → tiết kiệm disk, tốn CPU | Read-heavy, disk-limited |
| **REDUNDANT** | Format cũ nhất, tương thích ngược | Không ai dùng nữa |

## Overflow Page — khi row quá lớn cho 1 page

Mỗi page chỉ có 16KB. Khi cột VARCHAR/TEXT/BLOB chứa data lớn → không vừa page chính → InnoDB dùng **overflow page**.

```
COMPACT format:
┌──────── Page chính ─────────┐     ┌── Overflow Page ──┐
│ [id] [768 bytes inline]    │────▶│ phần còn lại      │
│      [768 bytes inline]    │────▶│ phần còn lại      │
│      [768 bytes inline]    │────▶│ phần còn lại      │
└─────────────────────────────┘     └───────────────────┘
  → 768 bytes/cột inline = page chính lớn

DYNAMIC format:
┌──────── Page chính ─────────┐     ┌── Overflow Page ──┐
│ [id] [20-byte pointer]     │────▶│ TOÀN BỘ data     │
│      [20-byte pointer]     │────▶│ TOÀN BỘ data     │
│      [20-byte pointer]     │────▶│ TOÀN BỘ data     │
└─────────────────────────────┘     └───────────────────┘
  → 20 bytes/cột inline = page chính nhỏ gọn
```

## Khi nào khác biệt rõ rệt?

```
Query KHÔNG đọc cột lớn (SELECT id, COUNT(*)):
  → DYNAMIC page chính nhỏ → nhiều rows/page → scan ít pages → nhanh hơn ✅

Query CẦN đọc cột lớn (SELECT col1):
  → Cả 2 đều phải đọc overflow → khác biệt nhỏ
  → COMPACT thậm chí nhỉnh hơn (768 bytes inline sẵn, ít overflow read hơn)
```

Khác biệt thấy rõ khi:
- Bảng có **hàng triệu rows**
- Data **lớn hơn Buffer Pool** → DYNAMIC cache được nhiều rows hơn trong cùng RAM

## Thí nghiệm thực hành

### Setup

```sql
CREATE TABLE multi_dynamic (
  id INT AUTO_INCREMENT PRIMARY KEY,
  col1 VARCHAR(4000),
  col2 VARCHAR(4000),
  col3 VARCHAR(4000),
  col4 VARCHAR(4000)
) ENGINE=InnoDB ROW_FORMAT=DYNAMIC;

CREATE TABLE multi_compact (
  id INT AUTO_INCREMENT PRIMARY KEY,
  col1 VARCHAR(4000),
  col2 VARCHAR(4000),
  col3 VARCHAR(4000),
  col4 VARCHAR(4000)
) ENGINE=InnoDB ROW_FORMAT=COMPACT;

SET SESSION cte_max_recursion_depth = 10000;

INSERT INTO multi_dynamic (col1, col2, col3, col4)
WITH RECURSIVE nums AS (
  SELECT 1 AS n UNION ALL SELECT n+1 FROM nums WHERE n < 5000
)
SELECT REPEAT('A', 3000), REPEAT('B', 3000), REPEAT('C', 3000), REPEAT('D', 3000)
FROM nums;

INSERT INTO multi_compact (col1, col2, col3, col4)
WITH RECURSIVE nums AS (
  SELECT 1 AS n UNION ALL SELECT n+1 FROM nums WHERE n < 5000
)
SELECT REPEAT('A', 3000), REPEAT('B', 3000), REPEAT('C', 3000), REPEAT('D', 3000)
FROM nums;
```

### So sánh size

```sql
ANALYZE TABLE multi_dynamic;
ANALYZE TABLE multi_compact;

SELECT TABLE_NAME, ROW_FORMAT, TABLE_ROWS,
  ROUND(DATA_LENGTH / 1024 / 1024, 2) AS data_mb,
  ROUND(AVG_ROW_LENGTH) AS avg_row_bytes
FROM information_schema.TABLES
WHERE TABLE_SCHEMA = 'sandbox' AND TABLE_NAME LIKE 'multi_%'
ORDER BY TABLE_NAME;
```

### So sánh tốc độ (chạy 2 lần, so sánh lần 2 = warm)

```sql
-- Lần 1 (cold)
SELECT COUNT(*) FROM multi_dynamic WHERE id > 0;
SELECT COUNT(*) FROM multi_compact WHERE id > 0;

-- Lần 2 (warm — so sánh lần này mới công bằng)
SELECT COUNT(*) FROM multi_dynamic WHERE id > 0;
SELECT COUNT(*) FROM multi_compact WHERE id > 0;
```

### Kết quả thực tế (5000 rows, 196MB)

| | Data size | Warm scan time |
|---|---|---|
| DYNAMIC | 196.56 MB | ~0.008s |
| COMPACT | 196.56 MB | ~0.007s |

→ Khác biệt nhỏ vì dataset nhỏ, nằm gọn trong Buffer Pool.

## MySQL Row Size Limit

```
Giới hạn: 65,535 bytes tổng tất cả cột VARCHAR/CHAR trong 1 row

VARCHAR(10000) × utf8mb4 = 10000 × 4 = 40,000 bytes potential
→ 4 cột × VARCHAR(10000) = 160,000 bytes → VƯỢT giới hạn → Error 1118

Giải pháp:
  - Giảm size: VARCHAR(4000) × 4 = 64,000 < 65,535 ✅
  - Dùng TEXT thay VARCHAR: TEXT không tính vào giới hạn 65,535
```

## Benchmark tips

```
1. Luôn chạy query NHIỀU LẦN, so sánh warm vs warm (lần 2+)
2. Query chạy ĐẦU TIÊN luôn chậm hơn (cold cache) — không phải vấn đề thật
3. Đổi thứ tự chạy để loại trừ cache bias
4. Khác biệt row format thấy rõ ở scale lớn (triệu rows, data > Buffer Pool)
```

## Kết luận

> Giữ mặc định **DYNAMIC** — tốt cho hầu hết trường hợp.
> Chỉ cân nhắc COMPRESSED nếu cần tiết kiệm disk và workload chủ yếu read.
> Không bao giờ dùng REDUNDANT. COMPACT chỉ gặp ở hệ thống cũ.
