# Bài 4: Invisible Index & Descending Index — Quản lý index an toàn

## Mục tiêu

Hiểu cách dùng Invisible Index để test xoá index mà không thật sự xoá, và Hash Index / Adaptive Hash Index trong InnoDB.

---

## Lý thuyết

### Vấn đề: Xoá index trong production

Bạn có bảng `orders` với **5 index**. DBA nghi ngờ 1 index không được dùng → muốn xoá để giảm write overhead.

```
┌─────────────────────────────────────────────────────┐
│             XOÁ INDEX = RỦI RO CAO                  │
│                                                     │
│  Nếu xoá nhầm index đang được dùng:                │
│  → Query từ 10ms tăng lên 30 giây                   │
│  → App timeout, user không dùng được                │
│  → Thêm lại index trên bảng 100M rows = vài tiếng  │
│                                                     │
│  Nếu KHÔNG xoá index thừa:                          │
│  → Mỗi INSERT/UPDATE phải cập nhật index thừa      │
│  → Tốn storage, chậm write                         │
│                                                     │
│  → CẦN CÁCH TEST AN TOÀN TRƯỚC KHI XOÁ            │
└─────────────────────────────────────────────────────┘
```

### Giải pháp: Invisible Index (MySQL 8.0+)

```
┌─────────────────────────────────────────────────────┐
│            INVISIBLE INDEX WORKFLOW                  │
│                                                     │
│  Bước 1: Ẩn index                                  │
│  ALTER TABLE orders ALTER INDEX idx_xxx INVISIBLE;  │
│  → Optimizer KHÔNG thấy index này nữa              │
│  → Nhưng index VẪN ĐƯỢC DUY TRÌ (update khi write)│
│                                                     │
│  Bước 2: Monitor 1-7 ngày                          │
│  → Kiểm tra slow query log                         │
│  → Nếu KHÔNG có slow query mới → index thật sự thừa│
│  → Nếu CÓ slow query mới → index vẫn cần          │
│                                                     │
│  Bước 3a: An toàn → XOÁ index                      │
│  DROP INDEX idx_xxx ON orders;                      │
│                                                     │
│  Bước 3b: Cần thiết → BẬT LẠI ngay lập tức        │
│  ALTER TABLE orders ALTER INDEX idx_xxx VISIBLE;    │
│  → Khôi phục NGAY, không cần rebuild!              │
└─────────────────────────────────────────────────────┘
```

So sánh với cách cũ:
- **DROP INDEX** → nếu sai, phải `CREATE INDEX` lại (rebuild từ đầu, rất chậm trên bảng lớn)
- **INVISIBLE** → nếu sai, chỉ cần `VISIBLE` lại (tức thì, vì index vẫn được maintain)

---

## Thực hành

### Bước 1: Xem index hiện tại trên bảng orders

```sql
SHOW INDEX FROM orders;
-- Ghi lại tất cả index hiện có
```

### Bước 2: Tạo thêm 1 index "nghi ngờ thừa"

```sql
-- Giả sử ai đó tạo index này lâu rồi, không ai biết có được dùng không
ALTER TABLE orders ADD INDEX idx_total_amount (total_amount);

-- Verify index mới
SHOW INDEX FROM orders WHERE Key_name = 'idx_total_amount';
-- → Visible: YES
```

### Bước 3: Ẩn index

```sql
-- Ẩn index khỏi optimizer
ALTER TABLE orders ALTER INDEX idx_total_amount INVISIBLE;

-- Verify
SHOW INDEX FROM orders WHERE Key_name = 'idx_total_amount';
-- → Visible: NO
```

### Bước 4: Test query có bị ảnh hưởng không

```sql
-- Query dùng total_amount
EXPLAIN SELECT * FROM orders WHERE total_amount > 5000;
-- → type: ALL (full scan) — optimizer KHÔNG thấy idx_total_amount

-- Nhưng nếu ÉP dùng:
EXPLAIN SELECT * FROM orders USE INDEX (idx_total_amount) WHERE total_amount > 5000;
-- → ERROR hoặc warning — không thể dùng invisible index

-- Query khác không liên quan:
EXPLAIN SELECT * FROM orders WHERE user_id = 100 AND status = 'shipped';
-- → Vẫn dùng idx_user_status_created bình thường
```

### Bước 5: Kiểm tra unused index bằng sys schema

```sql
-- Tìm index KHÔNG ĐƯỢC DÙNG từ lần restart gần nhất
SELECT
    object_schema,
    object_name AS table_name,
    index_name
FROM performance_schema.table_io_waits_summary_by_index_usage
WHERE index_name IS NOT NULL
    AND object_schema = 'sandbox'
    AND count_star = 0
ORDER BY object_name, index_name;

-- Hoặc dùng sys schema (tiện hơn):
SELECT * FROM sys.schema_unused_indexes
WHERE object_schema = 'sandbox';
```

### Bước 6: Tìm redundant index (index thừa vì đã bị index khác cover)

```sql
SELECT * FROM sys.schema_redundant_indexes
WHERE table_schema = 'sandbox';
```

**Ví dụ redundant:**
```
Index A: (user_id, status, created_at)
Index B: (user_id)

→ Index B là REDUNDANT vì Index A đã cover (user_id) rồi
  (left-most prefix rule)
→ An toàn xoá Index B
```

### Bước 7: Bật lại hoặc xoá

```sql
-- Nếu cần bật lại (tức thì):
ALTER TABLE orders ALTER INDEX idx_total_amount VISIBLE;

-- Nếu chắc chắn không cần → xoá:
ALTER TABLE orders DROP INDEX idx_total_amount;
```

---

## Hash Index & Adaptive Hash Index

### Hash Index (Memory Engine)

Hash Index chỉ hỗ trợ **exact match** (`=`), không hỗ trợ range (`>`, `<`, `BETWEEN`):

```
┌──────────────────────────────────────────────┐
│           HASH INDEX                         │
│                                              │
│  email: "alice@test.com"                     │
│    → hash("alice@test.com") = 7392           │
│    → Truy cập trực tiếp bucket 7392          │
│    → O(1) — nhanh nhất có thể               │
│                                              │
│  Nhưng:                                      │
│  WHERE email > 'alice@test.com'              │
│  → Hash KHÔNG giữ thứ tự → KHÔNG dùng được  │
│                                              │
│  So sánh:                                    │
│  ┌──────────┬──────────┬───────────┐         │
│  │          │ B-Tree   │ Hash      │         │
│  ├──────────┼──────────┼───────────┤         │
│  │ = (exact)│ O(log n) │ O(1) ✨   │         │
│  │ > < range│ O(log n) │ ❌        │         │
│  │ ORDER BY │ ✅       │ ❌        │         │
│  │ prefix   │ ✅       │ ❌        │         │
│  └──────────┴──────────┴───────────┘         │
└──────────────────────────────────────────────┘
```

> Hash Index chỉ dùng được với **MEMORY engine**. InnoDB **KHÔNG** cho phép tạo Hash Index thủ công.

### Adaptive Hash Index (AHI) — InnoDB tự quản lý

InnoDB có cơ chế **tự động** tạo hash index cho các page được truy cập thường xuyên:

```sql
-- Xem AHI status
SHOW ENGINE INNODB STATUS;
-- Tìm section: INSERT BUFFER AND ADAPTIVE HASH INDEX

-- Xem có bật không
SHOW VARIABLES LIKE 'innodb_adaptive_hash_index';
-- → ON (mặc định)
```

**Đặc điểm AHI:**
- InnoDB **tự quyết định** tạo/xoá — bạn không can thiệp được
- Tăng tốc cho exact lookup queries được lặp nhiều lần
- Tốn thêm RAM (nằm trong Buffer Pool)
- Có thể gây contention trên hệ thống write-heavy → một số DBA tắt: `SET GLOBAL innodb_adaptive_hash_index = OFF`

---

## Kết luận

### Invisible Index — Workflow production

```
Nghi ngờ index thừa
      ↓
sys.schema_unused_indexes → xác nhận không dùng
      ↓
ALTER INDEX ... INVISIBLE → ẩn đi
      ↓
Monitor 1-7 ngày (slow query log, performance)
      ↓
    ┌─────────────┬──────────────┐
    │ Không có     │ Có slow      │
    │ slow query   │ query mới    │
    ↓              ↓              │
DROP INDEX      ALTER INDEX      │
(xoá vĩnh viễn) VISIBLE         │
                (bật lại ngay)   │
```

### Production Notes

1. **Invisible Index vẫn tốn storage và write overhead** — nó chỉ ẩn khỏi optimizer, MySQL vẫn update index khi INSERT/UPDATE
2. **Dùng `sys.schema_unused_indexes`** để tìm index không dùng — nhưng cẩn thận: index có thể chỉ dùng 1 lần/ngày cho batch job
3. **Dùng `sys.schema_redundant_indexes`** để tìm index bị overlap — an toàn xoá nhất
4. **Adaptive Hash Index** — hầu hết trường hợp để mặc định ON. Chỉ tắt nếu monitor thấy AHI contention cao
5. **Trước khi xoá index trong production**: luôn INVISIBLE trước → monitor → mới xoá

---

## Câu hỏi suy ngẫm

1. Bạn có bảng `users` 10M rows với 8 index. Sếp yêu cầu giảm write latency. Quy trình từng bước để xác định index nào nên xoá?

2. Tại sao Invisible Index vẫn tốn write overhead? Nếu mục đích chỉ là test, tại sao MySQL không "pause" việc maintain index khi invisible?
