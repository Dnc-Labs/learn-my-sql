# Bài 5: Covering Index

## Mục tiêu

Hiểu Covering Index — kỹ thuật giúp query nhanh hơn bằng cách tránh bookmark lookup, và tại sao `SELECT *` là anti-pattern.

---

## Lý thuyết

### Covering Index là gì?

Khi tất cả cột mà query cần (SELECT, WHERE, ORDER BY) **đều nằm trong index** → MySQL chỉ đọc secondary index mà **không cần quay về Clustered Index** (bookmark lookup).

```
Index: idx_user_status_created (user_id, status, created_at)

Secondary Index leaf node chứa:
┌────────────┬────────┬─────────────┬────────┐
│ user_id    │ status │ created_at  │ id(PK) │  ← PK luôn có sẵn!
└────────────┴────────┴─────────────┴────────┘
```

### SELECT * vs SELECT specific columns

```
SELECT * WHERE user_id = 5576 AND status = 'paid':

Secondary Index           Clustered Index
┌────────────────┐        ┌──────────────────────────────┐
│ user_id=5576   │──────→ │ id, user_id, status,         │
│ status=paid    │        │ created_at, total_amount      │
│ created_at=... │        └──────────────────────────────┘
│ PK=1023        │   bookmark lookup (random I/O) — CHẬM!
└────────────────┘


SELECT user_id, status, created_at WHERE user_id = 5576 AND status = 'paid':

Secondary Index
┌────────────────┐
│ user_id=5576   │  → Trả về luôn, XONG!
│ status=paid    │  → Không cần đi đâu cả
│ created_at=... │
│ PK=1023        │  Extra: "Using index" — Covering Index!
└────────────────┘
```

### Cách nhận biết Covering Index

EXPLAIN → cột `Extra` có **`Using index`** = Covering Index!

```
Using index condition  → dùng index để filter, nhưng VẪN bookmark lookup
Using index            → Covering Index! Chỉ đọc index, không bookmark lookup
```

### Cột nào "miễn phí" trong Covering Index?

InnoDB secondary index leaf node luôn chứa PK → PK được cover miễn phí:

```
Index (user_id, status, created_at) tự động cover:
  ✅ user_id, status, created_at  (cột trong index)
  ✅ id                           (PK — luôn có)
  ❌ total_amount                 (không trong index → phải bookmark lookup)
```

---

## Thực hành

### Bước 1: So sánh EXPLAIN

```sql
-- Query A: SELECT * → bookmark lookup
EXPLAIN SELECT * FROM orders WHERE user_id = 5576 AND status = 'paid';

-- Query B: SELECT cột trong index → Covering Index
EXPLAIN SELECT user_id, status, created_at FROM orders WHERE user_id = 5576 AND status = 'paid';
```

Kết quả:

```
┌───────────────────────────────────────┬──────────────────────────┐
│ Query                                 │ Extra                    │
├───────────────────────────────────────┼──────────────────────────┤
│ SELECT *                              │ Using index condition     │
│ SELECT user_id, status, created_at    │ Using where; Using index  │
└───────────────────────────────────────┴──────────────────────────┘
```

### Bước 2: Đo performance thực tế

**65 rows (user_id + status):**

```
┌───────────────────────────────┬──────────┐
│ Query                         │ Duration │
├───────────────────────────────┼──────────┤
│ SELECT * (bookmark lookup)    │ 0.0016s  │
│ SELECT cols (Covering Index)  │ 0.0010s  │
│                               │ ~1.6x ↑  │
└───────────────────────────────┴──────────┘
```

**239 rows (chỉ user_id):**

```
┌───────────────────────────────┬──────────┐
│ Query                         │ Duration │
├───────────────────────────────┼──────────┤
│ SELECT * (bookmark lookup)    │ 0.0023s  │
│ SELECT cols (Covering Index)  │ 0.0015s  │
│                               │ ~1.5x ↑  │
└───────────────────────────────┴──────────┘
```

Sự khác biệt nhỏ vì data trong Buffer Pool (memory). Production với cold cache và bảng hàng chục triệu rows → **Covering Index có thể nhanh hơn 5-10x**.

### Bước 3: COUNT(*) và SELECT id cũng được cover

```sql
EXPLAIN SELECT COUNT(*) FROM orders WHERE user_id = 5576 AND status = 'paid';
-- Extra: Using where; Using index  ✅ Covering!

EXPLAIN SELECT id, user_id, status, created_at FROM orders WHERE user_id = 5576;
-- Extra: Using index  ✅ Covering! (PK id luôn có trong secondary index)
```

---

## Tổng kết

```
┌─────────────────────────────┬──────────────────────────┬───────────────┐
│ Query                       │ Extra                    │ Bookmark      │
│                             │                          │ Lookup?       │
├─────────────────────────────┼──────────────────────────┼───────────────┤
│ SELECT *                    │ Using index condition     │ CÓ — chậm    │
│ SELECT user_id, status,     │ Using where; Using index  │ KHÔNG — nhanh│
│   created_at                │                          │               │
│ SELECT id, user_id, status, │ Using index               │ KHÔNG — nhanh│
│   created_at                │                          │               │
│ SELECT COUNT(*)             │ Using where; Using index  │ KHÔNG — nhanh│
└─────────────────────────────┴──────────────────────────┴───────────────┘
```

**Dấu hiệu nhận biết:**

```
Extra có "Using index" (không phải "Using index condition") = Covering Index ✅
```

---

## Production Notes

1. **TRÁNH SELECT ***: Đây là anti-pattern phổ biến nhất. Chỉ SELECT cột bạn thật sự cần → tăng khả năng hit Covering Index, giảm bandwidth, giảm memory usage.

2. **Thiết kế index "cover" query hot path**: Nếu app có query chạy 10,000 lần/giây, cân nhắc thêm cột vào index để biến nó thành Covering Index. Ví dụ: `INDEX (user_id, status, created_at, total_amount)` — thêm `total_amount` vào index.

3. **Trade-off**: Index rộng hơn (nhiều cột hơn) → cover nhiều query hơn, nhưng tốn space hơn và write chậm hơn. Cân nhắc cẩn thận.

4. **Thực tế Shopee/Tiki**: Trang listing sản phẩm chỉ cần hiện `name, price, image_url, rating`. Nếu index cover được 4 cột này → không cần bookmark lookup cho mỗi sản phẩm → trang load nhanh hơn đáng kể khi hiển thị 60 sản phẩm/trang.

---

## Câu hỏi suy ngẫm

### Câu 1

**Q:** Bảng `orders` có index `(user_id, status, created_at)`. Query: `SELECT user_id, status, total_amount FROM orders WHERE user_id = 5576`. Có phải Covering Index không?

**A:** **Không!** `total_amount` không nằm trong index → phải bookmark lookup.

Giải pháp:
- Nếu không cần `total_amount`: `SELECT user_id, status FROM orders WHERE user_id = 5576`
- Nếu cần `total_amount`: thêm vào index → `INDEX (user_id, status, created_at, total_amount)` — trade-off: index lớn hơn, write chậm hơn

### Câu 2

**Q:** Tại sao không thêm TẤT CẢ cột vào index để mọi query đều là Covering Index?

**A:** 3 vấn đề:

```
1. Storage x2: Secondary index gần như COPY toàn bộ bảng
   → Bảng 10GB → index thêm ~8-9GB = ~19GB tổng

2. Write chậm hơn: Mỗi INSERT/UPDATE cập nhật index LỚN hơn
   → Nhiều data = nhiều I/O = chậm

3. Buffer Pool lãng phí: Index lớn chiếm nhiều memory
   → Cache hit rate giảm → các query KHÁC cũng bị chậm
```

Rule: Chỉ thêm cột vào index khi query hot path thật sự cần. Mỗi index đều có giá phải trả (storage + write overhead).
