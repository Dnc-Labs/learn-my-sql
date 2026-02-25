# Bài 3: Composite Index & Left-most Prefix Rule

## Mục tiêu

Hiểu cách Composite Index hoạt động, quy tắc Left-most Prefix, và cách MySQL optimizer xử lý thứ tự WHERE.

---

## Lý thuyết

### Composite Index là gì?

Index trên **nhiều cột** gộp lại. Production thường query theo nhiều điều kiện cùng lúc:

```sql
WHERE user_id = 1 AND status = 'paid' AND created_at > '2024-01-01'
```

→ Tạo Composite Index:

```sql
INDEX idx_user_status_created (user_id, status, created_at)
```

### Thứ tự sắp xếp trong Composite Index

Thứ tự cột trong index quyết định cách B+Tree sắp xếp:

```
B+Tree Leaf nodes — sắp xếp: user_id → status → created_at

┌──────────┬──────────┬─────────────┬────────┐
│ user_id  │ status   │ created_at  │ PK(id) │
├──────────┼──────────┼─────────────┼────────┤
│ 1        │ paid     │ 2024-01-05  │ 1023   │
│ 1        │ paid     │ 2024-03-10  │ 892    │
│ 1        │ pending  │ 2024-02-15  │ 445    │
│ 1        │ pending  │ 2024-06-20  │ 2301   │
│ 2        │ cancelled│ 2024-01-12  │ 3102   │
│ 2        │ paid     │ 2024-04-01  │ 557    │
│ 2        │ paid     │ 2024-07-22  │ 1890   │
└──────────┴──────────┴─────────────┴────────┘

Sắp xếp: user_id ASC → status ASC → created_at ASC
```

Giống **danh bạ điện thoại**: sắp theo Họ → Tên → Số điện thoại.

### Left-most Prefix Rule

Vì data sắp xếp theo thứ tự cột 1 → cột 2 → cột 3:

```
Index (user_id, status, created_at):

✅ WHERE user_id = 1                                    → dùng cột 1
✅ WHERE user_id = 1 AND status = 'paid'                → dùng cột 1, 2
✅ WHERE user_id = 1 AND status = 'paid' AND created_at > '2024-01-01'
                                                         → dùng cột 1, 2, 3

❌ WHERE status = 'paid'                                → bỏ qua cột 1!
❌ WHERE created_at > '2024-01-01'                      → bỏ qua cột 1, 2!
❌ WHERE status = 'paid' AND created_at > '2024-01-01'  → bỏ qua cột 1!
```

**Tại sao?** Tìm "tất cả người tên Văn" trong danh bạ sắp theo Họ → phải lật toàn bộ!

### MySQL Optimizer tự reorder WHERE

```sql
-- Viết: WHERE status = 'paid' AND user_id = 5576
-- MySQL tự đổi: WHERE user_id = 5576 AND status = 'paid'
-- → Vẫn dùng được index!
```

**Thứ tự cột trong WHERE không quan trọng. Thứ tự cột trong INDEX definition mới quan trọng!**

---

## Thực hành

### Setup: Tạo bảng orders (~2.1M rows)

```sql
CREATE TABLE orders (
    id INT AUTO_INCREMENT PRIMARY KEY,
    user_id INT NOT NULL,
    status ENUM('pending', 'paid', 'cancelled', 'shipped') NOT NULL,
    created_at DATETIME NOT NULL,
    total_amount DECIMAL(10,2) NOT NULL
) ENGINE=InnoDB;
```

Insert data bằng batch (chạy 5 lần, mỗi lần 400K rows):

```sql
INSERT INTO orders (user_id, status, created_at, total_amount)
SELECT
    FLOOR(1 + RAND() * 10000),
    ELT(1 + FLOOR(RAND() * 4), 'pending', 'paid', 'cancelled', 'shipped'),
    DATE_ADD('2023-01-01', INTERVAL FLOOR(RAND() * 730) DAY),
    ROUND(10 + RAND() * 990, 2)
FROM
    (SELECT @r1 := @r1+1 FROM
        (SELECT 0 UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4
         UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a,
        (SELECT 0 UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4
         UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) b,
        (SELECT 0 UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4
         UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) c,
        (SELECT 0 UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4
         UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) d,
        (SELECT 0 UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4
         UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) e,
        (SELECT @r1 := 0) r
    ) nums
LIMIT 400000;
```

Data distribution:

```
┌───────────┬─────────┐
│ status    │ cnt     │
├───────────┼─────────┤
│ shipped   │ 543,358 │
│ paid      │ 544,180 │
│ cancelled │ 544,021 │
│ pending   │ 545,310 │
└───────────┴─────────┘
Date range: 2023-01-01 → 2024-12-30
Users: 10,000 (mỗi user ~216 orders)
```

### Bước 1: Baseline — KHÔNG có Composite Index

```sql
EXPLAIN SELECT * FROM orders
WHERE user_id = 5576 AND status = 'paid' AND created_at > '2024-01-01';
```

> **Kết quả:**

```
type = ALL          → Full Table Scan
key  = NULL         → không dùng index
rows = 2,199,834   → scan toàn bộ 2.2M rows
filtered = 0.83%   → chỉ 0.83% match
Extra = Using where
```

### Bước 2: Tạo Composite Index

```sql
ALTER TABLE orders ADD INDEX idx_user_status_created (user_id, status, created_at);
```

Chạy lại EXPLAIN:

```sql
EXPLAIN SELECT * FROM orders
WHERE user_id = 5576 AND status = 'paid' AND created_at > '2024-01-01';
```

> **Kết quả:**

```
type = range                       → index range scan
key  = idx_user_status_created     → dùng composite index
key_len = 10                       → dùng cả 3 cột (4+1+5 bytes)
rows = 39                          → chỉ scan 39 rows!
filtered = 100%
Extra = Using index condition      → Index Condition Pushdown
```

So sánh:

```
┌──────────────────┬─────────────────┬──────────────────────────┐
│                  │ KHÔNG index     │ CÓ composite index       │
├──────────────────┼─────────────────┼──────────────────────────┤
│ type             │ ALL             │ range                    │
│ key              │ NULL            │ idx_user_status_created  │
│ key_len          │ NULL            │ 10                       │
│ rows             │ 2,199,834       │ 39                       │
│ filtered         │ 0.83%           │ 100%                     │
│ Extra            │ Using where     │ Using index condition    │
│                  │                 │                          │
│ Hiệu quả        │ scan 2.2M       │ ~56,000x nhanh hơn!     │
└──────────────────┴─────────────────┴──────────────────────────┘
```

### Bước 3: Test Left-most Prefix Rule

```sql
-- Query A: CHỈ cột 1
EXPLAIN SELECT * FROM orders WHERE user_id = 5576;

-- Query B: Cột 1 + 2
EXPLAIN SELECT * FROM orders WHERE user_id = 5576 AND status = 'paid';

-- Query C: CHỈ cột 2 (bỏ qua cột 1)
EXPLAIN SELECT * FROM orders WHERE status = 'paid';

-- Query D: Cột 2 + 3 (bỏ qua cột 1)
EXPLAIN SELECT * FROM orders WHERE status = 'paid' AND created_at > '2024-01-01';
```

> **Kết quả:**

```
┌───┬──────────────────────────────┬───────┬────────────────────────┬─────────┬──────────┬───────────────────┐
│   │ WHERE                        │ type  │ key                    │ key_len │ rows     │ Dùng index?       │
├───┼──────────────────────────────┼───────┼────────────────────────┼─────────┼──────────┼───────────────────┤
│ A │ user_id = 5576               │ ref   │ idx_user_status_created│ 4       │ 233      │ ✅ Cột 1          │
│ B │ user_id = 5576 AND status    │ ref   │ idx_user_status_created│ 5       │ 62       │ ✅ Cột 1 + 2      │
│ C │ status = 'paid'              │ ALL   │ NULL                   │ NULL    │ 2,313,987│ ❌ Full Scan!     │
│ D │ status + created_at          │ ALL   │ NULL                   │ NULL    │ 2,315,983│ ❌ Full Scan!     │
└───┴──────────────────────────────┴───────┴────────────────────────┴─────────┴──────────┴───────────────────┘
```

### Phân tích key_len

```
Query A: key_len = 4   → INT (4 bytes)           → dùng 1 cột
Query B: key_len = 5   → INT (4) + ENUM (1)      → dùng 2 cột
Query C: key = NULL    → không dùng index gì cả
Query D: key = NULL    → không dùng index gì cả
```

### Bước 4: Thứ tự WHERE — Optimizer tự reorder

```sql
-- Đảo thứ tự WHERE
EXPLAIN SELECT * FROM orders WHERE status = 'paid' AND user_id = 5576;
```

> **Kết quả:** type = ref, key = idx_user_status_created, key_len = 5

MySQL optimizer tự reorder `status = 'paid' AND user_id = 5576` thành `user_id = 5576 AND status = 'paid'` → vẫn dùng index!

---

## Tổng kết

```
Index: (user_id, status, created_at)
        ├── A ──┤
        ├──── B ────┤
        ├─────── C ────────┤

✅ A: WHERE user_id = ?                                     key_len=4
✅ B: WHERE user_id = ? AND status = ?                      key_len=5
✅ C: WHERE user_id = ? AND status = ? AND created_at > ?   key_len=10

❌ WHERE status = ?                     → thiếu cột 1 → Full Scan
❌ WHERE created_at > ?                 → thiếu cột 1,2 → Full Scan
❌ WHERE status = ? AND created_at > ?  → thiếu cột 1 → Full Scan
✅ WHERE status = ? AND user_id = ?     → optimizer reorder → OK!
```

**Rule**: Composite Index giống cái thang — phải bước từ bậc 1, không được nhảy bậc!

---

## Production Notes

1. **Thiết kế composite index theo query pattern**: Xem app có những query phổ biến nào → thiết kế index cover đúng các cột đó, đúng thứ tự.

2. **Cột có selectivity cao nên đặt trước**: `user_id` (10,000 giá trị) nên đứng trước `status` (4 giá trị). Tuy nhiên query pattern quan trọng hơn selectivity.

3. **Equality trước, Range sau**: Trong composite index, cột dùng `=` nên đứng trước cột dùng `>`, `<`, `BETWEEN`. Sau cột range, các cột phía sau không dùng được cho filtering (chỉ dùng cho ICP).

4. **Đừng tạo quá nhiều index**: Mỗi index tốn space và chậm write. Bảng có 5 composite index → mỗi INSERT cập nhật 5 B+Tree. Chỉ tạo index cho query thật sự cần thiết.

5. **1 composite index có thể thay nhiều single index**: Index `(user_id, status, created_at)` tự động cover cả query chỉ dùng `user_id`. Không cần tạo thêm index riêng cho `user_id`.

---

## Câu hỏi suy ngẫm

### Câu 1

**Q:** Shopee/Tiki có query: `WHERE category_id = 5 AND price BETWEEN 100 AND 500 ORDER BY created_at DESC`. Nếu tạo composite index `(category_id, price, created_at)` — phần `ORDER BY created_at` có dùng được index không? Tại sao?

**A:** **Không dùng được index để sort!** Vì `price` dùng range (`BETWEEN`), nên `created_at` trong index **bị "đứt mạch"** (broken chain) — không còn sắp xếp liên tục.

```
B+Tree leaf nodes:
┌─────────────┬───────┬─────────────┐
│ category_id │ price │ created_at  │
├─────────────┼───────┼─────────────┤
│ 5           │ 100   │ 2024-01-05  │  ← price=100, created_at sorted
│ 5           │ 100   │ 2024-03-10  │
│ 5           │ 200   │ 2024-01-08  │  ← price=200, created_at RESET!
│ 5           │ 200   │ 2024-06-15  │
│ 5           │ 500   │ 2024-02-20  │  ← price=500, created_at RESET!
└─────────────┴───────┴─────────────┘

→ created_at KHÔNG liên tục xuyên suốt range price=100..500
→ MySQL phải filesort → Extra: Using filesort
```

**Rule:** Sau cột range, mọi cột phía sau trong index đều bị đứt mạch cho ORDER BY/GROUP BY.

### Câu 2

**Q:** Nếu app có 2 query phổ biến: `WHERE user_id = ?` và `WHERE status = ?` — tạo 1 composite index `(user_id, status)` có giải quyết được cả 2 không? Hay phải tạo 2 index riêng?

**A:** **Không giải quyết được cả 2!** Vì `WHERE status = ?` skip cột 1 (`user_id`) → vi phạm Left-most Prefix Rule → Full Table Scan.

```
Index (user_id, status):
✅ WHERE user_id = ?    → dùng left-most prefix → OK
❌ WHERE status = ?     → skip cột 1 → Full Table Scan!
```

**Giải pháp:** Tạo 2 index riêng, hoặc:

```sql
INDEX idx_user_status (user_id, status)  -- cover query 1 + query kết hợp
INDEX idx_status (status)                -- cho query 2
```

### Câu 3 (bonus)

**Q:** Nếu index là `(user_id, status, created_at)` và query có thêm cột không nằm trong index: `WHERE user_id = 10 AND status = 'active' AND gender = 'male' AND role = 'sale'` — MySQL có dùng index không?

**A:** **Có, MySQL vẫn dùng index** cho các cột match được. Cột thêm không làm "hỏng" index.

```
2.1M rows
    │
    ▼  Index scan (user_id=10, status='active')  ← dùng index
  ~50 rows
    │
    ▼  Filter (gender='male', role='sale')        ← filter bằng CPU, không có index
  ~10 rows
    │
    ▼  Kết quả

EXPLAIN: key_len = 5 (chỉ dùng 2 cột), Extra = Using where
```

**Rule:** Extra columns trong WHERE không ảnh hưởng đến việc dùng index. MySQL dùng bao nhiêu cột được từ index thì dùng, phần còn lại filter sau.
