# Bài 4: Phát hiện Using filesort & Using temporary

## Mục tiêu

Hiểu khi nào MySQL phải **sort ngoài index** (filesort) và **tạo bảng tạm** (temporary table), tại sao chúng chậm, và cách **loại bỏ hoặc giảm thiểu** bằng index đúng.

---

## Lý thuyết

### Using filesort — Sort ngoài index

Khi MySQL cần trả kết quả theo thứ tự (`ORDER BY`) mà **index không cung cấp sẵn** thứ tự đó, MySQL phải tự sort — gọi là **filesort**.

```
┌──────────────────────────────────────────────────────────┐
│  Index (user_id, status, created_at)                     │
│  ┌──────────────────────────────────────────┐            │
│  │ user_id=1, status='paid', created_at=Jan │            │
│  │ user_id=1, status='paid', created_at=Feb │            │
│  │ user_id=1, status='paid', created_at=Mar │            │
│  │ ... (đã SẮP XẾP theo created_at) ...     │            │
│  └──────────────────────────────────────────┘            │
│                                                          │
│  Query: ORDER BY created_at → ✅ index đã sort sẵn!    │
│  Query: ORDER BY total_amount → ❌ phải sort lại!       │
│                                                          │
│  Lý do: total_amount KHÔNG NẰM trong index              │
│  → MySQL lấy kết quả xong, sort riêng = filesort       │
└──────────────────────────────────────────────────────────┘
```

### Tương tự đời thực — Kho sách

```
┌──────────────────────────────────────────────────────────┐
│  Kho sách đã xếp theo TÊN TÁC GIẢ (A → Z)             │
│                                                          │
│  Yêu cầu 1: "Lấy sách của Nguyễn Nhật Ánh"            │
│  → Đi thẳng kệ chữ N → lấy luôn ✅                   │
│                                                          │
│  Yêu cầu 2: "Lấy sách của Nguyễn Nhật Ánh,             │
│              xếp theo NĂM XUẤT BẢN"                     │
│  → Đi kệ N lấy hết sách → bày ra bàn                  │
│  → Tự xếp lại theo năm → trả kết quả ❌               │
│  → Bước "bày ra bàn xếp lại" = filesort!               │
│                                                          │
│  Nếu sách ít (5 cuốn) → xếp nhanh, không sao           │
│  Nếu sách nhiều (50,000 cuốn) → RẤT CHẬM              │
└──────────────────────────────────────────────────────────┘
```

### Using temporary — Tạo bảng tạm

MySQL cần **bảng tạm** khi phải lưu kết quả trung gian, thường do:
- `GROUP BY` trên cột **khác thứ tự index**
- `DISTINCT` trên cột không có index
- `UNION` (phải gom kết quả từ nhiều query)
- `ORDER BY` + `GROUP BY` trên **cột khác nhau**

```
┌──────────────────────────────────────────────────────────┐
│  Using temporary thường đi kèm Using filesort:          │
│                                                          │
│  Bước 1: MySQL scan data                                │
│  Bước 2: Đổ vào bảng tạm (temporary table)             │
│  Bước 3: Sort bảng tạm (filesort)                       │
│  Bước 4: Trả kết quả                                    │
│                                                          │
│  Bảng tạm ở đâu?                                        │
│  ┌────────────────────────────────────────────┐          │
│  │ Data nhỏ → Memory (heap table) — nhanh    │          │
│  │ Data lớn → Disk (overflow) — RẤT CHẬM    │          │
│  └────────────────────────────────────────────┘          │
│                                                          │
│  Threshold: tmp_table_size & max_heap_table_size         │
│  Vượt qua → overflow ra disk → I/O tăng vọt            │
└──────────────────────────────────────────────────────────┘
```

### Khi nào index giúp loại bỏ filesort?

```
┌──────────────────────────────────────────────────────────┐
│  Index có thể THAY THẾ filesort khi:                    │
│                                                          │
│  1. ORDER BY dùng đúng LEFT-MOST PREFIX của index       │
│     Index (a, b, c)                                     │
│     ✅ ORDER BY a                                       │
│     ✅ ORDER BY a, b                                    │
│     ✅ ORDER BY a, b, c                                 │
│     ❌ ORDER BY b        (skip cột đầu)                │
│     ❌ ORDER BY a, c     (skip cột giữa)               │
│                                                          │
│  2. WHERE fix cột đầu + ORDER BY cột tiếp theo         │
│     Index (a, b, c)                                     │
│     ✅ WHERE a = 1 ORDER BY b                           │
│     ✅ WHERE a = 1 AND b = 2 ORDER BY c                │
│     ❌ WHERE a = 1 ORDER BY c  (skip b)                │
│                                                          │
│  3. Chiều sort phải THỐNG NHẤT                          │
│     ✅ ORDER BY a ASC, b ASC                            │
│     ✅ ORDER BY a DESC, b DESC                          │
│     ❌ ORDER BY a ASC, b DESC  (mixed direction)        │
│     (MySQL 8.0+ có Descending Index giải quyết được)    │
└──────────────────────────────────────────────────────────┘
```

---

## Thực hành

### Thực hành 1: Phát hiện filesort — ORDER BY cột ngoài index

```sql
-- Index hiện có: idx_user_status_created(user_id, status, created_at)
EXPLAIN SELECT * FROM orders
WHERE user_id = 1
ORDER BY total_amount;
```

| table | type | key | key_len | rows | Extra |
|---|---|---|---|---|---|
| orders | ref | idx_user_status_created | 4 | ~269 | **Using filesort** |

**Phân tích:**
- `WHERE user_id = 1` → dùng index, tìm ~269 rows
- `ORDER BY total_amount` → total_amount KHÔNG trong index → phải sort riêng = filesort

### Thực hành 2: Loại bỏ filesort — ORDER BY theo index

```sql
EXPLAIN SELECT * FROM orders
WHERE user_id = 1 AND status = 'shipped'
ORDER BY created_at;
```

| table | type | key | key_len | rows | Extra |
|---|---|---|---|---|---|
| orders | range | idx_user_status_created | 10 | ~21 | Using index condition |

**Không có filesort!** Vì:
- `WHERE user_id = 1` → fix cột 1
- `AND status = 'shipped'` → fix cột 2
- `ORDER BY created_at` → cột 3, đã sort sẵn trong index

### Thực hành 3: Skip cột giữa = filesort!

```sql
EXPLAIN SELECT * FROM orders
WHERE user_id = 1
ORDER BY created_at;
```

| table | type | key | key_len | rows | Extra |
|---|---|---|---|---|---|
| orders | ref | idx_user_status_created | 4 | ~269 | **Using filesort** |

Cũng ORDER BY `created_at` nhưng **thiếu** `AND status = ?`. Trong index, data user_id=1 trông như:

```
┌──────────────────────────────────────────────────────────┐
│  status='paid',    created_at=Jan                        │
│  status='paid',    created_at=Mar                        │
│  status='paid',    created_at=Jun                        │
│  status='pending', created_at=Feb                        │
│  status='pending', created_at=Apr                        │
│  status='shipped', created_at=May                        │
│                                                          │
│  Nhìn cột created_at: Jan, Mar, Jun, Feb, Apr, May      │
│  → KHÔNG theo thứ tự! Vì bị xen kẽ giữa các status    │
│                                                          │
│  Nhưng nếu fix status='shipped':                         │
│  status='shipped', created_at=Jan                        │
│  status='shipped', created_at=Mar                        │
│  status='shipped', created_at=May                        │
│  → created_at TĂNG DẦN → không cần sort!               │
└──────────────────────────────────────────────────────────┘
```

**Quy tắc**: Index `(a, b, c)`, muốn ORDER BY `c` không filesort → phải fix cột `a` VÀ `b` bằng equality (`=`). Skip cột giữa = filesort!

### Thực hành 4: Using temporary — GROUP BY cột ngoài index

```sql
EXPLAIN SELECT total_amount, COUNT(*) AS cnt
FROM orders
WHERE user_id = 1
GROUP BY total_amount;
```

| table | type | key | key_len | rows | Extra |
|---|---|---|---|---|---|
| orders | ref | idx_user_status_created | 4 | ~269 | **Using temporary** |

`total_amount` không trong index → MySQL tạo bảng tạm để gom nhóm.

### Thực hành 5: Loại bỏ temporary — GROUP BY theo index

```sql
EXPLAIN SELECT status, COUNT(*) AS cnt
FROM orders
WHERE user_id = 1
GROUP BY status;
```

| table | type | key | key_len | rows | Extra |
|---|---|---|---|---|---|
| orders | ref | idx_user_status_created | 4 | ~269 | **Using index** |

**Không temporary, không filesort!** Bonus: **Using index** (covering index) — vì `status` và `COUNT(*)` đều lấy được từ index.

### Thực hành 6: Combo tệ nhất — temporary + filesort

```sql
EXPLAIN SELECT total_amount, COUNT(*) AS cnt
FROM orders
WHERE user_id = 1
GROUP BY total_amount
ORDER BY cnt DESC;
```

| table | type | key | key_len | rows | Extra |
|---|---|---|---|---|---|
| orders | ref | idx_user_status_created | 4 | ~269 | **Using temporary; Using filesort** |

MySQL phải:
1. Lấy ~269 rows từ index
2. Tạo bảng tạm, group theo `total_amount` (temporary)
3. Sort theo `cnt DESC` (filesort — vì `cnt` là kết quả aggregate, không index được)

### Thực hành 7: Thiết kế index loại bỏ filesort — bài toán thực tế

**Bài toán**: Lấy 10 đơn hàng mới nhất của user

```sql
SELECT id, user_id, status, total_amount, created_at
FROM orders
WHERE user_id = 100
ORDER BY created_at DESC
LIMIT 10;
```

**Trước khi fix** — dùng `idx_user_status_created`, skip cột `status` → filesort.

**Tạo index mới:**

```sql
ALTER TABLE orders ADD INDEX idx_user_created(user_id, created_at);
```

**Sau khi tạo** — MySQL optimizer vẫn chọn index cũ `idx_user_status_created` (xem phần Q&A bên dưới). Dùng FORCE INDEX để verify:

```sql
EXPLAIN SELECT id, user_id, status, total_amount, created_at
FROM orders FORCE INDEX(idx_user_created)
WHERE user_id = 100
ORDER BY created_at DESC
LIMIT 10;
```

| table | type | key | key_len | rows | Extra |
|---|---|---|---|---|---|
| orders | ref | idx_user_created | 4 | ~234 | **Backward index scan** |

**Không còn filesort!** MySQL đọc index từ cuối lên (DESC) — gọi là Backward index scan.

> Dọn dẹp: `ALTER TABLE orders DROP INDEX idx_user_created;`

---

## Q&A trong quá trình học

### Q1: "Các query vẫn đang query theo index, chỉ là chưa tối ưu thôi đúng không?"

**Đúng!** filesort/temporary không có nghĩa là query không dùng index:

```
┌──────────────────────────────────────────────────────────┐
│  Bước 1: Dùng index tìm ~269 rows   ✅ nhanh           │
│  Bước 2: Sort/Group 269 rows đó     ❌ tốn thêm        │
│                                                          │
│  filesort/temporary = CHI PHÍ PHỤ sau khi đã có data   │
│  Index vẫn đang làm tốt việc TÌM — chỉ chưa cover     │
│  được phần SẮP XẾP / NHÓM                              │
└──────────────────────────────────────────────────────────┘
```

### Q2: "Query có filesort nhưng dùng index, liệu có tốt hơn không dùng index?"

**Tốt hơn RẤT NHIỀU!** So sánh trực tiếp:

```sql
-- Có index (ref + filesort)
EXPLAIN SELECT * FROM orders WHERE user_id = 1 ORDER BY total_amount;

-- Không index
EXPLAIN SELECT * FROM orders IGNORE INDEX(idx_user_status_created)
WHERE user_id = 1 ORDER BY total_amount;
```

```
┌──────────────────────────────────────────────────────────┐
│  ┌──────────────┬──────────────┬────────────────┐       │
│  │              │ Có index     │ Không index    │       │
│  ├──────────────┼──────────────┼────────────────┤       │
│  │ type         │ ref          │ ALL            │       │
│  │ Rows quét    │ 269          │ 2,400,000      │       │
│  │ Filesort trên│ 269 rows     │ ~269 rows      │       │
│  └──────────────┴──────────────┴────────────────┘       │
│                                                          │
│  Cả 2 đều filesort ~269 rows cuối cùng                  │
│  Nhưng bước TÌM khác nhau: 269 vs 2.4M rows!           │
│                                                          │
│  Cái ĐẮT NHẤT luôn là QUÉT BAO NHIÊU ROWS             │
│  filesort chỉ là chi phí phụ nhỏ so với full scan      │
└──────────────────────────────────────────────────────────┘
```

### Q3: Tại sao tạo index mới mà MySQL optimizer không chọn?

Khi có 2 index cùng bắt đầu bằng `user_id`, optimizer so sánh cost và chọn index cũ `idx_user_status_created` vì ước tính rows gần nhau. Optimizer **không tính đến** việc index mới loại bỏ được filesort.

Giải pháp:
- `FORCE INDEX(idx_user_created)` — ép chọn đúng index
- `ANALYZE TABLE orders` — cập nhật statistics (không phải lúc nào cũng fix)
- Xoá index thừa nếu không cần

---

## Index không chỉ phục vụ WHERE!

Qua bài này, ta thấy index được dùng trong **5 trường hợp**:

```
┌──────────────────────────────────────────────────────────┐
│  INDEX CÓ THỂ PHỤC VỤ:                                  │
│                                                          │
│  1. WHERE — Tìm/lọc rows                                │
│     WHERE user_id = 1                                    │
│     WHERE created_at > '2024-01-01'                      │
│                                                          │
│  2. ORDER BY — Sắp xếp kết quả                          │
│     ORDER BY created_at DESC                             │
│     → Nếu index đã sort sẵn → không cần filesort       │
│                                                          │
│  3. GROUP BY — Nhóm dữ liệu                             │
│     GROUP BY status                                      │
│     → Nếu index đã nhóm sẵn → không cần temporary      │
│                                                          │
│  4. SELECT (Covering Index) — Lấy data từ index luôn    │
│     SELECT status, COUNT(*) ... GROUP BY status          │
│     → Tất cả cột cần thiết nằm trong index             │
│     → Không cần quay về bảng (Using index)              │
│                                                          │
│  5. JOIN — Lookup bảng liên kết (đã học ở bài 3)        │
│     JOIN orders ON orders.user_id = users.id             │
│     → Index trên cột JOIN giúp tránh full table scan    │
│     → eq_ref (PK/UNIQUE) hoặc ref (non-unique)         │
└──────────────────────────────────────────────────────────┘
```

**1 query có thể dùng index cho nhiều mục đích cùng lúc:**

```sql
SELECT status, COUNT(*)          -- (4) Covering: cột trong index
FROM orders
WHERE user_id = 1                -- (1) WHERE: tìm rows
GROUP BY status                  -- (3) GROUP BY: nhóm sẵn
-- Index (user_id, status, created_at) phục vụ cả 3 việc!
```

Khi thiết kế index, phải nhìn **cả query** (WHERE + ORDER BY + GROUP BY + SELECT) chứ không chỉ nhìn WHERE.

---

## Tổng kết

### Công thức thiết kế index cho ORDER BY / GROUP BY

```
┌──────────────────────────────────────────────────────────┐
│  INDEX( cột_WHERE_equality,                              │
│         cột_WHERE_equality,                              │
│         ...                                              │
│         cột_ORDER_BY / cột_GROUP_BY )                    │
│                                                          │
│  Ví dụ:                                                  │
│  WHERE user_id = ? AND status = ?                        │
│  ORDER BY created_at                                     │
│  → INDEX(user_id, status, created_at)  ✅               │
│                                                          │
│  WHERE user_id = ?                                       │
│  ORDER BY created_at                                     │
│  → INDEX(user_id, created_at)  ✅                       │
│                                                          │
│  Ghi nhớ: Equality TRƯỚC, Range/ORDER BY SAU            │
└──────────────────────────────────────────────────────────┘
```

### Bảng tổng hợp

| Extra | Nguyên nhân | Cách fix |
|---|---|---|
| Using filesort | ORDER BY cột không khớp index | Tạo index cover WHERE + ORDER BY |
| Using temporary | GROUP BY cột không khớp index | Tạo index cover WHERE + GROUP BY |
| Cả 2 cùng lúc | GROUP BY + ORDER BY khác nhau | Ưu tiên fix GROUP BY, ORDER BY trên aggregate luôn cần filesort |

### Khi nào KHÔNG CẦN lo filesort?

- Sort **vài trăm rows** trong memory → vài ms, không đáng kể
- Chỉ lo khi sort **hàng nghìn rows trở lên** hoặc query chạy **hàng nghìn lần/giây**
- **Cái đắt nhất luôn là quét bao nhiêu rows** — index giải quyết bài toán đó trước

---

## Production Notes

1. **filesort trên ít rows = OK** — sort 100 rows < 1ms. Chỉ lo khi hàng nghìn rows
2. **Kiểm tra bảng tạm overflow disk** — `SHOW GLOBAL STATUS LIKE 'Created_tmp_disk_tables'` vs `'Created_tmp_tables'`. Tỷ lệ disk > 20% = cần tối ưu
3. **LIMIT giúp filesort nhanh hơn** — MySQL dùng priority queue khi có LIMIT nhỏ, chỉ giữ top N rows thay vì sort toàn bộ
4. **Optimizer có thể chọn sai index** — dùng FORCE INDEX hoặc ANALYZE TABLE khi cần
5. **Ở Shopee/Tiki**: Query "Đơn hàng gần đây" `WHERE user_id = ? ORDER BY created_at DESC LIMIT 20` — nếu filesort trên bảng 100M orders, mỗi request tốn vài trăm ms. Index `(user_id, created_at)` giải quyết ngay

---

## Câu hỏi suy ngẫm

### Câu 1

Bạn có index `(category_id, price)`. Query `SELECT * FROM products WHERE category_id = 5 ORDER BY price DESC LIMIT 20` có filesort không? Nếu thêm `WHERE category_id IN (5, 8, 12) ORDER BY price` thì sao?

<details>
<summary>Đáp án</summary>

**`WHERE category_id = 5 ORDER BY price DESC`** → **Không filesort**. Fix 1 giá trị category_id → price đã sort sẵn trong index.

**`WHERE category_id IN (5, 8, 12) ORDER BY price`** → **Có filesort**. Mỗi nhóm category_id sort riêng theo price, nhưng gộp 3 nhóm lại mất thứ tự:

```
┌──────────────────────────────────────────────────────────┐
│  category_id=5,  price=10                                │
│  category_id=5,  price=50                                │
│  category_id=8,  price=5   ← nhảy xuống!               │
│  category_id=8,  price=30                                │
│  category_id=12, price=8   ← nhảy xuống!               │
│  category_id=12, price=25                                │
│                                                          │
│  Gộp lại: 10, 50, 5, 30, 8, 25 → KHÔNG theo thứ tự   │
│  → filesort!                                             │
└──────────────────────────────────────────────────────────┘
```

</details>

### Câu 2

Query sau có **cả temporary lẫn filesort**. Bạn có thể tạo index gì để loại bỏ **ít nhất 1 trong 2**?

```sql
SELECT status, COUNT(*) AS cnt
FROM orders
WHERE created_at >= '2024-01-01'
GROUP BY status
ORDER BY cnt DESC;
```

<details>
<summary>Đáp án</summary>

**Tạo index `(status, created_at)`** → loại bỏ được **temporary**.

Sai lầm phổ biến: tạo `(created_at, status)` — vì `created_at` là range condition, cột sau nó (`status`) mất thứ tự → vẫn cần temporary.

Đảo lại `(status, created_at)`:

```
┌──────────────────────────────────────────────────────────┐
│  Index: (status, created_at)                             │
│                                                          │
│  status='paid',    created_at=2023-06-01                 │
│  status='paid',    created_at=2024-02-15  ← >= 2024 ✅ │
│  status='paid',    created_at=2024-08-20  ← >= 2024 ✅ │
│  status='pending', created_at=2023-11-01                 │
│  status='pending', created_at=2024-03-10  ← >= 2024 ✅ │
│  status='shipped', created_at=2023-09-15                 │
│  status='shipped', created_at=2024-05-01  ← >= 2024 ✅ │
│                                                          │
│  GROUP BY status → data ĐÃ NHÓM SẴN! ✅               │
│  Mỗi nhóm, created_at đã sort → range scan nhanh ✅    │
│  → Không cần temporary!                                  │
│                                                          │
│  ORDER BY cnt DESC → vẫn filesort                       │
│  (cnt là kết quả aggregate, không index được)            │
└──────────────────────────────────────────────────────────┘
```

**Bài học**: Index không chỉ phục vụ WHERE — nó còn phục vụ GROUP BY. Đặt cột GROUP BY **trước** cột range condition trong index có thể hiệu quả hơn.

</details>

### Câu hỏi thêm từ quá trình học

**Q: "Index `(status, created_at)` thì không search theo index mà, đúng không?"**

Không đúng! Index có thể **không phục vụ WHERE tối ưu** nhưng vẫn **phục vụ GROUP BY**. MySQL scan index theo thứ tự status, trong mỗi nhóm dùng created_at để lọc range. Kết quả: không cần temporary table.

Đây là ví dụ cho thấy khi thiết kế index, phải nhìn **toàn bộ query** (WHERE + GROUP BY + ORDER BY + SELECT) chứ không chỉ nhìn WHERE.
