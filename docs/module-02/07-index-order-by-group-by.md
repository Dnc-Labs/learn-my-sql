# Bài 7: Index cho ORDER BY & GROUP BY

## Mục tiêu

Hiểu cách MySQL sử dụng index để **tối ưu sorting** (ORDER BY) và **grouping** (GROUP BY), tránh **filesort** và **temporary table** — hai "kẻ giết performance" phổ biến nhất trong production.

---

## Lý thuyết

### Vấn đề: Không có index thì ORDER BY hoạt động thế nào?

Khi chạy `ORDER BY` mà không có index phù hợp, MySQL phải:

```
Query: SELECT * FROM orders ORDER BY created_at;

  ┌─────────────────────────────────────────────┐
  │           MySQL thực hiện 3 bước:            │
  │                                              │
  │  1. Đọc TOÀN BỘ rows vào memory             │
  │  2. Sort trong memory (hoặc disk nếu lớn)   │
  │  3. Trả kết quả đã sort                     │
  │                                              │
  │  → EXPLAIN hiện: "Using filesort" ❌         │
  └─────────────────────────────────────────────┘
```

**Filesort** = MySQL tự sort data, KHÔNG dùng index. Tên gọi gây hiểu lầm — nó có thể sort trong **memory** (sort_buffer) hoặc trên **disk** (temp file), nhưng cả hai đều tốn CPU + I/O.

### Có index thì sao?

B-Tree index **đã được sắp xếp sẵn** (sorted by definition). Nếu ORDER BY khớp với index, MySQL chỉ cần **đọc index theo thứ tự** — không cần sort gì cả!

```
Index idx_user_status_created (user_id, status, created_at):

  B-Tree đã sorted sẵn:
  ┌──────────────────────────────────────────────────┐
  │  (1, 'cancelled', '2024-01-05')                  │
  │  (1, 'cancelled', '2024-03-12')                  │
  │  (1, 'completed', '2024-01-10')                  │
  │  (1, 'completed', '2024-02-20')   ← Đọc theo    │
  │  (1, 'pending',   '2024-01-01')      thứ tự     │
  │  (1, 'pending',   '2024-04-15')      index là   │
  │  (2, 'cancelled', '2024-01-08')      đã sort!   │
  │  (2, 'completed', '2024-01-15')                  │
  │  ...                                             │
  └──────────────────────────────────────────────────┘
       ↑ sorted by user_id → status → created_at
```

### 3 quy tắc quan trọng: Khi nào index DÙNG ĐƯỢC cho ORDER BY?

```
┌─────────────────────────────────────────────────────────────┐
│  Index: idx(A, B, C)                                        │
│                                                             │
│  ✅ DÙNG ĐƯỢC (no filesort):                                │
│  ├── ORDER BY A                                             │
│  ├── ORDER BY A, B                                          │
│  ├── ORDER BY A, B, C                                       │
│  ├── WHERE A = 1 ORDER BY B                                 │
│  ├── WHERE A = 1 AND B = 'x' ORDER BY C                    │
│  └── WHERE A = 1 ORDER BY B, C                              │
│                                                             │
│  ❌ KHÔNG DÙNG ĐƯỢC (filesort):                              │
│  ├── ORDER BY B           ← skip cột A (left-most prefix)  │
│  ├── ORDER BY A ASC, B DESC  ← mix direction (MySQL < 8.0) │
│  ├── ORDER BY A, C        ← skip cột B (gap)               │
│  ├── WHERE A > 1 ORDER BY B  ← range trên A, sort B        │
│  └── ORDER BY A + 1       ← expression, không phải column  │
│                                                             │
│  💡 QUY TẮC VÀNG:                                           │
│  WHERE equality + ORDER BY phải tạo thành LEFT-MOST PREFIX  │
│  liên tục, không được có gap!                               │
│                                                             │
│  MySQL 8.0+ hỗ trợ mixed direction với Descending Index:   │
│  CREATE INDEX idx ON t(A ASC, B DESC);                      │
└─────────────────────────────────────────────────────────────┘
```

### GROUP BY cũng tương tự!

GROUP BY dùng index theo cùng quy tắc left-most prefix. Nếu không có index phù hợp:

```
  Không có index → MySQL dùng:
  ┌──────────────────────────────────┐
  │  1. Temporary table (nhóm data)  │
  │  2. Có thể thêm filesort        │
  │                                  │
  │  EXPLAIN hiện:                   │
  │  "Using temporary; Using filesort" ❌│
  └──────────────────────────────────┘

  Có index phù hợp → MySQL dùng:
  ┌──────────────────────────────────┐
  │  Đọc index theo thứ tự,         │
  │  nhóm "on the fly"              │
  │                                  │
  │  EXPLAIN hiện:                   │
  │  "Using index" ✅                │
  └──────────────────────────────────┘
```

### Ví dụ thực tế: Shopee Order Dashboard

```
  Admin Shopee muốn xem: "Đơn hàng của user #12345,
  status = 'completed', sort theo ngày mới nhất"

  Query: WHERE user_id = 12345 AND status = 'completed'
         ORDER BY created_at DESC

  Index idx(user_id, status, created_at):
  ├── WHERE user_id = 12345    → dùng cột 1 (equality) ✅
  ├── AND status = 'completed' → dùng cột 2 (equality) ✅
  └── ORDER BY created_at DESC → dùng cột 3 (sorted!) ✅

  → Equality + Equality + ORDER BY = LEFT-MOST PREFIX liên tục
  → KHÔNG cần filesort! 🚀
```

### Range phá ORDER BY — Bẫy phổ biến nhất

```
  Index: idx(user_id, status, created_at)

  WHERE user_id = 2905 AND status IN ('completed','pending')
  ORDER BY created_at

  B-Tree data:
  (2905, 'completed', '2024-01-01')  ─┐
  (2905, 'completed', '2024-01-15')   │ created_at sorted
  (2905, 'completed', '2024-02-20')  ─┘ trong nhóm này ✅

  (2905, 'pending',   '2024-01-05')  ─┐
  (2905, 'pending',   '2024-01-10')   │ created_at sorted
  (2905, 'pending',   '2024-03-01')  ─┘ trong nhóm này ✅

  → Nhưng created_at KHÔNG sorted XUYÊN SUỐT 2 nhóm! ❌
  → MySQL phải merge + sort lại → filesort!

  QUY TẮC: Range trên cột N → phá ORDER BY trên cột N+1
```

### LIMIT + Index = Combo cực mạnh

```
  Có index + LIMIT:     MySQL đọc N nhóm/rows đầu → DỪNG NGAY
  Có index + No LIMIT:  MySQL đọc hết tất cả

  Không index + LIMIT:  MySQL vẫn FULL SCAN toàn bộ bảng,
                         tạo temp table/filesort, rồi mới cắt output
                         → LIMIT KHÔNG giúp giảm scan khi không có index!
```

---

## Thực hành

Bảng `orders` (~2.4M rows) với index `idx_user_status_created(user_id, status, created_at)`.

### Bước 1: ORDER BY không dùng được index → filesort

```sql
EXPLAIN SELECT * FROM sandbox.orders ORDER BY created_at LIMIT 100;
```

Kết quả:

```
┌──────┬──────┬──────────────┬─────────────────┐
│ type │ key  │ rows         │ Extra           │
├──────┼──────┼──────────────┼─────────────────┤
│ ALL  │ NULL │ 2,399,466    │ Using filesort  │
└──────┴──────┴──────────────┴─────────────────┘
```

- `created_at` là cột thứ 3 trong index → skip cột 1 và 2 → vi phạm left-most prefix
- Full table scan 2.4M rows + filesort

### Bước 2: WHERE equality + ORDER BY → dùng index

```sql
EXPLAIN SELECT * FROM sandbox.orders
WHERE user_id = 2905 ORDER BY status LIMIT 100;
```

Kết quả:

```
┌──────┬──────────────────────────┬─────────┬──────┬───────┐
│ type │ key                      │ key_len │ rows │ Extra │
├──────┼──────────────────────────┼─────────┼──────┼───────┤
│ ref  │ idx_user_status_created  │ 4       │ 248  │ NULL  │
└──────┴──────────────────────────┴─────────┴──────┴───────┘
```

- `WHERE user_id = 2905` (equality cột 1) + `ORDER BY status` (cột 2) = left-most prefix liên tục
- Không filesort! Index đã sort sẵn status cho user_id = 2905

### Bước 3: Range phá ORDER BY

```sql
-- Query A: equality + equality + ORDER BY (tốt)
EXPLAIN SELECT * FROM sandbox.orders
WHERE user_id = 2905 AND status = 'completed'
ORDER BY created_at LIMIT 100;

-- Query B: equality + RANGE + ORDER BY (bẫy!)
EXPLAIN SELECT * FROM sandbox.orders
WHERE user_id = 2905 AND status IN ('completed', 'pending')
ORDER BY created_at LIMIT 100;
```

Kết quả:

```
Query A (equality + equality + ORDER BY):
┌──────┬──────────────────────────┬─────────┬──────┬───────────────────────┐
│ type │ key                      │ key_len │ rows │ Extra                 │
├──────┼──────────────────────────┼─────────┼──────┼───────────────────────┤
│ ref  │ idx_user_status_created  │ 5       │ 1    │ Using index condition │
└──────┴──────────────────────────┴─────────┴──────┴───────────────────────┘
→ Equality(cột1) + Equality(cột2) + ORDER BY(cột3) = prefix liên tục ✅

Query B (equality + RANGE + ORDER BY):
┌───────┬──────────────────────────┬─────────┬──────┬──────────────────────────────────────────┐
│ type  │ key                      │ key_len │ rows │ Extra                                    │
├───────┼──────────────────────────┼─────────┼──────┼──────────────────────────────────────────┤
│ range │ idx_user_status_created  │ 5       │ 62   │ Using index condition; Using filesort    │
└───────┴──────────────────────────┴─────────┴──────┴──────────────────────────────────────────┘
→ Equality(cột1) + RANGE(cột2) + ORDER BY(cột3) = range phá sort ❌
```

**Bài học:** `IN (...)` là **range condition** → phá ORDER BY trên cột tiếp theo trong index.

### Bước 4: GROUP BY với index

```sql
-- Query C: GROUP BY theo left-most prefix (tốt)
EXPLAIN SELECT user_id, status, COUNT(*)
FROM sandbox.orders
WHERE user_id = 2905
GROUP BY status;

-- Query D: GROUP BY skip cột (xấu)
EXPLAIN SELECT created_at, COUNT(*)
FROM sandbox.orders
WHERE user_id = 2905
GROUP BY created_at;
```

Kết quả:

```
Query C (GROUP BY cột 2, có equality cột 1):
┌──────┬──────────────────────────┬─────────┬──────┬─────────────┐
│ type │ key                      │ key_len │ rows │ Extra       │
├──────┼──────────────────────────┼─────────┼──────┼─────────────┤
│ ref  │ idx_user_status_created  │ 4       │ 248  │ Using index │
└──────┴──────────────────────────┴─────────┴──────┴─────────────┘
→ Equality(cột1) + GROUP BY(cột2) = prefix liên tục ✅
→ Bonus: "Using index" = Covering Index!

Query D (GROUP BY cột 3, skip cột 2):
┌──────┬──────────────────────────┬─────────┬──────┬──────────────────────────────┐
│ type │ key                      │ key_len │ rows │ Extra                        │
├──────┼──────────────────────────┼─────────┼──────┼──────────────────────────────┤
│ ref  │ idx_user_status_created  │ 4       │ 248  │ Using index; Using temporary │
└──────┴──────────────────────────┴─────────┴──────┴──────────────────────────────┘
→ Equality(cột1) + GROUP BY(cột3) = skip cột 2 ❌
→ "Using index" (covering) nhưng "Using temporary" (index order không khớp GROUP BY)
```

**Điểm hay:** Query D vẫn "Using index" (covering — data đủ trong index), nhưng thêm "Using temporary" vì thứ tự index không khớp GROUP BY. **Covering index và sort-by-index là 2 chuyện khác nhau!**

### Bước 5: Benchmark thực tế — filesort tốn bao nhiêu?

```sql
-- GROUP BY dùng index (left-most prefix cột 1)
SELECT user_id, COUNT(*)
FROM sandbox.orders
GROUP BY user_id;

-- GROUP BY không dùng index (skip cột 1)
SELECT status, COUNT(*)
FROM sandbox.orders
GROUP BY status;
```

Kết quả benchmark trên 2.4M rows:

```
┌──────────────────────────────────────────────────────────────┐
│  GROUP BY user_id (dùng index):     0.035 sec  ✅           │
│  GROUP BY status  (không index):    1.174 sec  ❌           │
│                                                              │
│  Chênh lệch: ~33x chậm hơn khi không có index!             │
└──────────────────────────────────────────────────────────────┘
```

### LIMIT ảnh hưởng thế nào?

```
┌────────────────────────────────────────────────────────────┐
│  GROUP BY user_id (có index):                              │
│  ├── LIMIT 10:    0.019 sec   (dừng sớm, chỉ 10 nhóm)   │
│  └── No LIMIT:    0.035 sec   (scan hết ~10K user_ids)    │
│                                                            │
│  GROUP BY status (không index):                            │
│  ├── No LIMIT:    1.174 sec   (full scan 2.4M rows)       │
│  └── LIMIT 10:    0.531 sec   (vẫn phải full scan*)       │
└────────────────────────────────────────────────────────────┘

  * status chỉ có 4 giá trị < LIMIT 10, nên LIMIT không
    thực sự cắt bớt. Tốc độ nhanh hơn do buffer pool cache.
```

**Bài học:**
- **LIMIT + Index = combo cực mạnh**: MySQL đọc đủ N nhóm rồi dừng → nhanh gấp ~2x
- **LIMIT + Không index = không giúp nhiều**: MySQL vẫn phải full scan để tạo temp table trước, rồi mới LIMIT output sau

---

## Tổng kết

```
┌──────────────────────────────────────────────────────────────────────┐
│           CHEAT SHEET: INDEX cho ORDER BY / GROUP BY                 │
├──────────────────────────────────────────────────────────────────────┤
│                                                                      │
│  Index: idx(A, B, C)                                                │
│                                                                      │
│  QUERY PATTERN                         │ FILESORT? │ TEMPORARY?     │
│  ──────────────────────────────────────┼───────────┼────────────     │
│  WHERE A=1 ORDER BY B                  │ No ✅     │ -              │
│  WHERE A=1 ORDER BY B, C              │ No ✅     │ -              │
│  WHERE A=1 AND B=2 ORDER BY C         │ No ✅     │ -              │
│  WHERE A=1 GROUP BY B                  │ -         │ No ✅          │
│  WHERE A=1 AND B=2 GROUP BY C         │ -         │ No ✅          │
│  ──────────────────────────────────────┼───────────┼────────────     │
│  ORDER BY B                            │ Yes ❌    │ -              │
│  WHERE A=1 ORDER BY C                 │ Yes ❌    │ -              │
│  WHERE A>1 ORDER BY B                 │ Yes ❌    │ -              │
│  WHERE A=1 AND B IN(..) ORDER BY C    │ Yes ❌    │ -              │
│  GROUP BY B                            │ -         │ Yes ❌         │
│  WHERE A=1 GROUP BY C                 │ -         │ Yes ❌         │
│                                                                      │
│  💡 QUY TẮC VÀNG:                                                   │
│  1. WHERE equality cols + ORDER BY/GROUP BY cols                     │
│     phải tạo LEFT-MOST PREFIX liên tục                               │
│  2. RANGE trên cột N → phá sort/group trên cột N+1                  │
│  3. Thiết kế index: equality cols trước, sort col cuối cùng         │
│                                                                      │
│  🏗️ CÔNG THỨC THIẾT KẾ INDEX:                                       │
│  idx(WHERE_equality..., ORDER BY/GROUP BY col)                       │
└──────────────────────────────────────────────────────────────────────┘
```

---

## Production Notes

1. **Shopee Order Dashboard**: Query phổ biến `WHERE user_id = ? AND status = ? ORDER BY created_at DESC`. Index `(user_id, status, created_at)` — equality + equality + ORDER BY → không filesort, response < 1ms ngay cả với user có hàng nghìn đơn.

2. **Tiki Product Listing**: `WHERE category_id = ? ORDER BY price ASC LIMIT 20` (sort theo giá). Index `(category_id, price)` — dùng index sort + LIMIT dừng sớm → phục vụ hàng triệu request/ngày.

3. **Grab Reporting**: `SELECT driver_id, COUNT(*) FROM trips WHERE city = 'HCMC' GROUP BY driver_id`. Index `(city, driver_id)` — equality + GROUP BY → không temporary table, aggregation cực nhanh.

4. **Bẫy IN(...) trong filter UI**: Khi user chọn multiple status (checkbox), backend sinh `WHERE status IN (...)` → range → phá ORDER BY. Giải pháp: tách thành nhiều query `WHERE status = ?` rồi merge ở application layer, hoặc chấp nhận filesort nếu dataset nhỏ.

5. **Descending Index (MySQL 8.0+)**: Cần `ORDER BY created_at DESC, price ASC`? Tạo index `(created_at DESC, price ASC)` — MySQL 8.0 hỗ trợ mixed direction trong index definition.

---

## Câu hỏi suy ngẫm

### Câu 1

**Q:** Bạn có bảng `products` với query:
```sql
SELECT * FROM products
WHERE category_id = 5 AND brand IN ('Apple', 'Samsung')
ORDER BY price;
```
Index hiện tại: `idx(category_id, brand, price)`. Query này có bị filesort không? Tại sao?

**A:** **Có filesort!** `brand IN (...)` là range trên cột 2 → phá ORDER BY trên cột 3 (price). Giải pháp: tạo index `idx(category_id, price)` — bỏ brand khỏi index, chấp nhận filter brand ở server. Hoặc tách query: chạy riêng cho mỗi brand rồi merge.

### Câu 2

**Q:** Tại sao `LIMIT 10` giúp query nhanh hơn rất nhiều khi có index, nhưng gần như KHÔNG giúp gì khi không có index?

**A:** Khi có index, data đã sorted sẵn → MySQL đọc 10 rows đầu rồi **dừng ngay** (early termination). Khi không có index, MySQL phải **scan toàn bộ** bảng để sort trước (filesort), rồi mới lấy 10 rows đầu → LIMIT chỉ cắt output, không giảm work.
