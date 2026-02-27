# Bài 1: EXPLAIN — Đọc hiểu Execution Plan cơ bản

## Mục tiêu

Hiểu cách dùng `EXPLAIN` để xem MySQL chọn chiến lược thực thi query như thế nào: dùng index nào, quét bao nhiêu rows, có filesort không... Đây là kỹ năng **quan trọng nhất** để tối ưu query.

---

## Lý thuyết

### EXPLAIN là gì?

EXPLAIN cho bạn xem **kế hoạch thực thi** (execution plan) của MySQL — trước khi query thật sự chạy. Giống như xem bản đồ trước khi lái xe.

```
┌──────────────────────────────────────────────────────────┐
│  EXPLAIN SELECT * FROM users WHERE email = 'abc@test.com'│
│                                                          │
│  MySQL trả về: "Tôi sẽ dùng idx_email,                  │
│                 quét 1 row, type = ref"                  │
│                                                          │
│  → Bạn biết TRƯỚC query sẽ nhanh hay chậm               │
│  → Không cần chạy thật trên production!                  │
└──────────────────────────────────────────────────────────┘
```

### 12 cột của EXPLAIN

```
┌──────────────────────────────────────────────────────────┐
│              EXPLAIN OUTPUT — 12 COLUMNS                 │
│                                                          │
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐      │
│  │ id          │  │ select_type │  │ table       │      │
│  │ Thứ tự query│  │ SIMPLE/SUB  │  │ Bảng nào    │      │
│  └─────────────┘  └─────────────┘  └─────────────┘      │
│                                                          │
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐      │
│  │ partitions  │  │ type ⭐     │  │ possible_   │      │
│  │ Partition   │  │ Access type │  │ keys        │      │
│  │ nào         │  │ QUAN TRỌNG! │  │ Index ứng cử│      │
│  └─────────────┘  └─────────────┘  └─────────────┘      │
│                                                          │
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐      │
│  │ key ⭐      │  │ key_len ⭐  │  │ ref         │      │
│  │ Index THẬT  │  │ Bao nhiêu   │  │ So sánh với │      │
│  │ SỰ được dùng│  │ cột index?  │  │ cái gì?     │      │
│  └─────────────┘  └─────────────┘  └─────────────┘      │
│                                                          │
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐      │
│  │ rows ⭐     │  │ filtered    │  │ Extra ⭐    │      │
│  │ Ước tính    │  │ % rows      │  │ Thông tin   │      │
│  │ quét bao    │  │ còn lại sau │  │ bổ sung     │      │
│  │ nhiêu rows  │  │ filter      │  │ quan trọng! │      │
│  └─────────────┘  └─────────────┘  └─────────────┘      │
│                                                          │
│  ⭐ = 5 cột QUAN TRỌNG NHẤT cần đọc                    │
└──────────────────────────────────────────────────────────┘
```

### Cột `type` — Access Type (quan trọng nhất)

Thứ tự từ **TỐT → TỆ**:

```
┌──────────────────────────────────────────────────────────┐
│              ACCESS TYPE RANKING                         │
│                                                          │
│  🏆 system   → Bảng chỉ có 1 row                       │
│  🏆 const    → Lookup bằng PRIMARY KEY hoặc UNIQUE      │
│               → 1 row duy nhất, nhanh nhất              │
│                                                          │
│  🥈 eq_ref   → JOIN với PK/UNIQUE (1 row per join)      │
│  🥈 ref      → Lookup bằng non-unique index             │
│               → Có thể nhiều rows match                  │
│                                                          │
│  🥉 range    → Dùng index cho range (>, <, BETWEEN,     │
│               → IN, LIKE 'abc%')                         │
│                                                          │
│  ⚠️  index   → Full Index Scan (đọc TOÀN BỘ index)     │
│               → Tốt hơn ALL nhưng vẫn chậm nếu lớn    │
│                                                          │
│  ❌ ALL      → Full Table Scan — TỆ NHẤT               │
│               → Quét TOÀN BỘ bảng, không dùng index    │
│                                                          │
│  Nguyên tắc: type >= range là chấp nhận được            │
│              type = ALL cần tối ưu ngay!                 │
└──────────────────────────────────────────────────────────┘
```

### Cột `Extra` — Thông tin bổ sung

```
┌──────────────────────────────────────────────────────────┐
│              EXTRA COLUMN VALUES                         │
│                                                          │
│  ✅ Using index                                         │
│     → Covering Index! Đọc TỪ INDEX, không cần về bảng  │
│     → Nhanh nhất có thể                                 │
│                                                          │
│  ✅ Using index condition                               │
│     → Index Condition Pushdown (ICP)                    │
│     → Filter thêm ở tầng storage engine (tốt)          │
│                                                          │
│  ⚠️  Using where                                        │
│     → MySQL phải filter thêm ở server layer             │
│     → Có thể tốt hoặc xấu tuỳ trường hợp             │
│                                                          │
│  ❌ Using filesort                                      │
│     → Phải sort lại kết quả (không dùng index order)   │
│     → Chậm nếu nhiều rows                              │
│                                                          │
│  ❌ Using temporary                                     │
│     → Tạo bảng tạm (thường do GROUP BY, DISTINCT)      │
│     → Rất chậm nếu data lớn                            │
└──────────────────────────────────────────────────────────┘
```

---

## Thực hành

### Query 1: Lookup bằng PRIMARY KEY → `const`

```sql
EXPLAIN SELECT * FROM users WHERE id = 500000;
```

**Kết quả:**

| Cột | Giá trị | Ý nghĩa |
|---|---|---|
| type | **const** | Lookup PK, tìm đúng 1 row |
| key | **PRIMARY** | Dùng clustered index |
| key_len | **4** | INT = 4 bytes |
| rows | **1** | Chỉ quét 1 row |
| Extra | NULL | Không cần gì thêm |

> **const** = truy cập nhanh nhất, MySQL biết chắc chỉ có đúng 1 row match (vì PK là unique).

### Query 2: Lookup bằng Secondary Index → `ref`

```sql
EXPLAIN SELECT * FROM users WHERE email = 'user500000@example.com';
```

**Kết quả:**

| Cột | Giá trị | Ý nghĩa |
|---|---|---|
| type | **ref** | Non-unique index lookup |
| key | **idx_email** | Dùng secondary index |
| key_len | **403** | VARCHAR(100) × 4 + 2 + 1 (nullable) |
| rows | **1** | Ước tính 1 row |
| Extra | NULL | |

> **ref** = non-unique index lookup. key_len = 403 vì VARCHAR(100) với utf8mb4 = 100×4 + 2 bytes length prefix + 1 byte nullable.

### Query 3: Composite Index + Range → `range` + Using index condition

```sql
EXPLAIN SELECT * FROM orders
WHERE user_id = 100 AND status = 'shipped' AND created_at > '2024-06-01';
```

**Kết quả:**

| Cột | Giá trị | Ý nghĩa |
|---|---|---|
| type | **range** | Range scan trên index |
| key | **idx_user_status_created** | Dùng composite index |
| key_len | **10** | user_id(4) + status ENUM(1) + created_at(5) |
| rows | **21** | Ước tính 21 rows |
| Extra | **Using index condition** | ICP — filter ở storage engine |

> **range** vì `created_at >` là range condition. key_len = 10 nghĩa là MySQL dùng **cả 3 cột** của composite index (4+1+5). **Using index condition** = InnoDB filter thêm điều kiện ngay tại storage engine, giảm data trả về cho server layer.

### Query 4: Không có index → `ALL` (Full Table Scan)

```sql
EXPLAIN SELECT * FROM orders WHERE total_amount > 5000;
```

**Kết quả:**

| Cột | Giá trị | Ý nghĩa |
|---|---|---|
| type | **ALL** | Full Table Scan |
| key | **NULL** | Không dùng index nào |
| rows | **~2,399,466** | Quét gần hết bảng |
| Extra | **Using where** | Filter ở server layer |

> **ALL** = tệ nhất. MySQL phải đọc **toàn bộ** 2.4M rows rồi filter từng row. Cần tạo index trên `total_amount` nếu query này chạy thường xuyên.

### Query 5A: Covering Index → `Using index`

```sql
EXPLAIN SELECT user_id, status, created_at
FROM orders WHERE user_id = 100;
```

**Kết quả:**

| Cột | Giá trị | Ý nghĩa |
|---|---|---|
| type | ref | Index lookup |
| key | idx_user_status_created | Composite index |
| Extra | **Using index** | Covering Index! |

> **Using index** = tất cả cột cần SELECT đều có trong index → không cần quay về bảng (no bookmark lookup). Đây là trạng thái lý tưởng nhất.

### Query 5B: ORDER BY cột ngoài index → `Using filesort`

```sql
EXPLAIN SELECT * FROM orders
WHERE user_id = 100 ORDER BY total_amount;
```

**Kết quả:**

| Cột | Giá trị | Ý nghĩa |
|---|---|---|
| type | ref | Index lookup |
| key | idx_user_status_created | Dùng index cho WHERE |
| Extra | **Using filesort** | Phải sort riêng |

> **Using filesort** = MySQL tìm được rows bằng index, nhưng phải **sort lại** theo `total_amount` vì cột này không có trong index. Nếu kết quả lớn, filesort sẽ rất chậm.

---

## Tổng kết

### Bảng tra nhanh Access Type

| type | Ý nghĩa | Khi nào xảy ra | Đánh giá |
|---|---|---|---|
| **const** | Đúng 1 row (PK/UNIQUE) | `WHERE id = 5` | Tuyệt vời |
| **eq_ref** | JOIN với PK/UNIQUE | `JOIN ON a.id = b.user_id` | Tuyệt vời |
| **ref** | Non-unique index | `WHERE email = '...'` | Tốt |
| **range** | Range trên index | `WHERE age > 25`, `IN(...)` | Tốt |
| **index** | Full index scan | SELECT chỉ cột index | Cẩn thận |
| **ALL** | Full table scan | Không có index phù hợp | Cần fix |

### Extra — Tín hiệu quan trọng

| Extra | Tốt/Xấu | Ý nghĩa |
|---|---|---|
| Using index | Tốt | Covering index, không cần về bảng |
| Using index condition | Tốt | ICP, filter ở storage engine |
| Using where | Trung tính | Filter ở server layer |
| Using filesort | Xấu | Sort lại, chậm nếu data lớn |
| Using temporary | Xấu | Tạo bảng tạm, rất chậm |

### Quy trình đọc EXPLAIN

```
Bước 1: Xem type
  → ALL? → Cần index!
  → range trở lên? → OK

Bước 2: Xem key
  → NULL? → Không dùng index → kiểm tra lại
  → Có index? → Đúng index mong muốn?

Bước 3: Xem key_len
  → Bao nhiêu cột index được dùng?
  → (Chi tiết ở Bài 2)

Bước 4: Xem rows
  → Con số lớn bất thường? → Cần tối ưu

Bước 5: Xem Extra
  → Using filesort? → Cần index cho ORDER BY
  → Using temporary? → Cần tối ưu GROUP BY
  → Using index? → Tuyệt vời, covering index!
```

---

## Production Notes

1. **EXPLAIN không chạy query thật** — nó chỉ cho bạn xem plan, an toàn dùng trên production
2. **`rows` là ƯỚC TÍNH**, không phải con số chính xác — MySQL dùng statistics để ước lượng
3. **type = ALL không phải lúc nào cũng xấu** — bảng nhỏ (< 1000 rows) thì full scan có thể nhanh hơn dùng index
4. **Using filesort không phải lúc nào cũng tệ** — nếu chỉ sort vài chục rows thì rất nhanh. Chỉ lo khi sort hàng nghìn rows trở lên
5. **EXPLAIN ANALYZE** (MySQL 8.0.18+) — chạy query thật và cho bạn biết thời gian thực tế từng bước, hữu ích hơn EXPLAIN thường

---

## Câu hỏi suy ngẫm

1. Bạn có bảng `orders` 2M rows. Query `SELECT * FROM orders WHERE status = 'pending'` cho type = ALL. Nhưng khi thêm index trên `status`, EXPLAIN vẫn cho type = ALL. Tại sao MySQL không dùng index? (Gợi ý: nghĩ về selectivity/cardinality)

2. Hai query sau, query nào nhanh hơn và tại sao?
   ```sql
   -- Query A
   SELECT user_id, status FROM orders WHERE user_id = 100;
   -- Query B
   SELECT * FROM orders WHERE user_id = 100;
   ```
   (Gợi ý: nghĩ về covering index và bookmark lookup)
