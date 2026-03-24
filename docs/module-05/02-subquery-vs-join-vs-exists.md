# Bài 2: Subquery vs JOIN vs EXISTS — Deep Dive

## Mục tiêu

Hiểu sâu cách MySQL thực thi subquery, JOIN và EXISTS — phân biệt khi nào dùng gì, hiểu semi-join optimization, và tránh các bẫy phổ biến (đặc biệt NOT IN với NULL).

---

## Lý thuyết & Thực hành

### 1. Hai loại Subquery

#### Uncorrelated Subquery (Không phụ thuộc)

Subquery **chạy độc lập**, không tham chiếu outer query → **chạy 1 lần duy nhất**:

```sql
SELECT u.id, u.name
FROM users u
WHERE u.id IN (
    SELECT o.user_id FROM orders o WHERE o.status = 'paid'
    --     ↑ không tham chiếu đến bảng u → chạy 1 lần
);
```

#### Correlated Subquery (Phụ thuộc)

Subquery **tham chiếu** outer query → phải **chạy lại cho mỗi row** của outer:

```sql
SELECT u.id, u.name
FROM users u
WHERE EXISTS (
    SELECT 1 FROM orders o WHERE o.user_id = u.id AND o.status = 'paid'
    --                                      ^^^^
    --                              tham chiếu đến u → chạy N lần
);
```

---

### 2. Ba cách viết cùng bài toán: "Tìm users có order tháng 6/2024"

**Schema thực hành:**
- `users`: ~8.7M rows — `(id PK, email, name, created_at)` + `idx_email`
- `orders`: ~2.4M rows — `(id PK, user_id, status, created_at, total_amount)` + `idx_user_status_created(user_id, status, created_at)`, `idx_total`, `idx_created`

#### Cách 1: IN (Subquery)

```sql
SELECT u.id, u.name, u.email
FROM users u
WHERE u.id IN (
    SELECT o.user_id
    FROM orders o
    WHERE o.created_at >= '2024-06-01'
      AND o.created_at < '2024-07-01'
);
```

**Thứ tự thực thi logic (SQL định nghĩa):**

```
Bước 1 (Subquery):  SELECT o.user_id FROM orders o WHERE created_at ...
                     → 98,261 rows (có trùng user_id)

Bước 2 (Tập hợp):   IN (...) tạo tập hợp unique user_ids
                     → {100, 205, 518, ...} = 9,999 unique

Bước 3 (WHERE):      Duyệt users, check u.id ∈ tập hợp?
                     → user 1: không → bỏ
                     → user 2: không → bỏ
                     → ...
                     → user 100: CÓ → lấy!
                     → (kiểm tra 8.7M users)

Bước 4 (SELECT):     Trả về id, name, email → 9,999 rows
```

Subquery trong IN **chạy 1 lần duy nhất**, tạo tập kết quả, rồi outer query dùng tập đó.

**EXPLAIN ANALYZE thực tế:**

```
-> Nested loop inner join  (actual time=1.13..354 rows=9999)
    -> Remove duplicates from input sorted on idx_user_status_created
       (actual time=1.05..346 rows=9999)
        -> Filter: created_at trong tháng 6
           (actual time=1.04..343 rows=98261)
            -> Covering index scan on o using idx_user_status_created
               (actual time=1.02..252 rows=2.4M)
    -> Single-row index lookup on u using PRIMARY (id=o.user_id)
       (actual time=650e-6 rows=1 loops=9999)
```

**Đọc EXPLAIN ANALYZE từ trong ra ngoài, từ dưới lên trên:**

```
┌────────────────────────────────────────────────────────────┐
│  Bước 1: Covering index scan (252ms)                       │
│    Scan toàn bộ idx_user_status_created (2.4M entries)     │
│    Vì index chứa đủ user_id + created_at → không đọc bảng │
│                                                             │
│  Bước 2: Filter (343ms tích lũy)                           │
│    Lọc created_at tháng 6 → 98,261 entries                 │
│                                                             │
│  Bước 3: Remove duplicates (346ms tích lũy)                │
│    Data đã sorted theo user_id (từ index!)                  │
│    → dedup chỉ cần so sánh row hiện tại với row trước      │
│    user_id: 100, 100, 100, 205, 205, 518, 518...           │
│             ─────────────  ────────  ────────               │
│             giữ 1          giữ 1     giữ 1                  │
│    98,261 → 9,999 unique user_ids                           │
│                                                             │
│  Bước 4: PK lookup bảng users (354ms tổng)                 │
│    Với mỗi user_id → lookup PRIMARY KEY → lấy name, email  │
│    × 9,999 lần, mỗi lần ~0.65μs (data trong Buffer Pool)  │
└────────────────────────────────────────────────────────────┘
```

→ **354ms** — Optimizer biến thành **semi-join**, dedup sớm trước khi join users.

> **Tại sao scan 2.4M mà không dùng idx_created?** Vì `idx_user_status_created` đã sorted theo `user_id` → dedup rẻ (không cần temp table). Trong khi `idx_created` range scan 98K rows → phải tạo temp table để DISTINCT user_id → tổng thể đắt hơn.

#### Cách 2: EXISTS

```sql
SELECT u.id, u.name, u.email
FROM users u
WHERE EXISTS (
    SELECT 1
    FROM orders o
    WHERE o.user_id = u.id
      AND o.created_at >= '2024-06-01'
      AND o.created_at < '2024-07-01'
);
```

**Thứ tự thực thi logic:**

```
Với MỖI user trong bảng users (8.7M lần):
  → Chạy subquery với u.id hiện tại
  → Tìm thấy row đầu tiên? → TRUE → lấy user
     Không tìm thấy? → FALSE → bỏ qua
     ⚡ DỪNG ngay khi tìm thấy 1 row!

  Ví dụ user_id = 5432 có 12 orders tháng 6:
  → Tìm order 1 → CÓ! → TRUE → DỪNG
  → Không cần đọc 11 orders còn lại
```

> **`SELECT 1` là gì?** Giá trị trả về không quan trọng. EXISTS chỉ kiểm tra **có tồn tại row nào không** (TRUE/FALSE). Viết `SELECT 1`, `SELECT *`, `SELECT 999` đều tương đương. Dùng `SELECT 1` là convention để thể hiện ý định "chỉ cần kiểm tra tồn tại".

**EXPLAIN ANALYZE thực tế:**

```
-> Nested loop inner join  (actual time=0.73..318 rows=9999)
    -> Remove duplicates from input sorted on idx_user_status_created
       (actual time=0.718..312 rows=9999)
        -> Filter: created_at trong tháng 6
           (actual time=0.717..310 rows=98261)
            -> Covering index scan on o using idx_user_status_created
               (actual time=0.707..220 rows=2.4M)
    -> Single-row index lookup on u using PRIMARY (id=o.user_id)
       (actual time=479e-6 rows=1 loops=9999)
```

→ **318ms** — Plan **giống hệt** Cách 1! MySQL 8.0 biến EXISTS thành semi-join.

#### Cách 3: INNER JOIN + DISTINCT

```sql
SELECT DISTINCT u.id, u.name, u.email
FROM users u
INNER JOIN orders o ON o.user_id = u.id
WHERE o.created_at >= '2024-06-01'
  AND o.created_at < '2024-07-01';
```

**Thứ tự thực thi logic:**

```
Bước 1 (FROM):     Xác định bảng users (8.7M rows)

Bước 2 (JOIN):     Ghép MỖI user với TẤT CẢ orders match
                    user 100 × order 832  → 1 row
                    user 100 × order 1204 → 1 row   ← cùng 1 user, nhiều rows!
                    user 205 × order 602  → 1 row
                    → hàng triệu cặp (user, order)

Bước 3 (WHERE):    Lọc created_at tháng 6
                    → 98,261 rows

Bước 4 (SELECT):   Chọn 3 cột id, name, email
                    → 98,261 rows — CÒN TRÙNG LẶP!
                    user 100 xuất hiện 2 lần
                    user 518 xuất hiện 3 lần...

Bước 5 (DISTINCT): Loại trùng
                    → 9,999 rows
```

**EXPLAIN ANALYZE thực tế:**

```
-> Temporary table with deduplication  (actual time=615..615 rows=9999)
    -> Nested loop inner join  (actual time=367..583 rows=98261)
        -> Index range scan on o using idx_created
           (actual time=366..534 rows=98261)
        -> Single-row index lookup on u using PRIMARY (id=o.user_id)
           (actual time=379e-6 rows=1 loops=98261)
```

→ **615ms** — Chậm gần gấp đôi!

**Vấn đề**: JOIN tạo 98,261 rows → lookup users **98,261 lần** (thay vì 9,999) → rồi mới DISTINCT bằng temporary table.

### So sánh tổng quan

| | Cách 1: IN | Cách 2: EXISTS | Cách 3: JOIN |
|---|---|---|---|
| **Thời gian** | **354ms** | **318ms** | **615ms** |
| **Dedup** | Sớm (semi-join) | Sớm (semi-join) | Muộn (temp table) |
| **Lookup users** | 9,999 lần | 9,999 lần | 98,261 lần |

---

### 3. Semi-join — MySQL 8.0 tự tối ưu IN/EXISTS

Semi-join = **"join nhưng chỉ cần biết có match, không lấy data bên phải"**

```
INNER JOIN:                          SEMI-JOIN:
user 100 × order 832  → 1 row       user 100 → CÓ match → 1 row ✓
user 100 × order 1204 → 1 row       (dừng, không cần đọc tiếp)
user 100 × order 1899 → 1 row
= 3 rows cho cùng 1 user            = 1 row cho user này
```

Khi MySQL thấy `IN (subquery)` hoặc `EXISTS`, nó nhận ra query chỉ cần kiểm tra tồn tại → **tự động chuyển thành semi-join** → dedup sớm, tránh tạo bảng tạm lớn.

Tương tự GPS: bạn nói "đi từ nhà đến công ty", GPS có thể chọn đường khác với đường bạn nghĩ — miễn sao đến đích nhanh nhất. SQL bạn viết là ý định, optimizer chọn cách thực thi tối ưu nhất.

**Đó là lý do Cách 1 và Cách 2 cho execution plan giống hệt nhau.**

---

### 4. NOT IN vs NOT EXISTS — Antijoin & Bẫy NULL

Bài toán ngược: **"Tìm users KHÔNG CÓ order tháng 6/2024"**

#### NOT IN

```sql
SELECT u.id, u.name, u.email
FROM users u
WHERE u.id NOT IN (
    SELECT o.user_id
    FROM orders o
    WHERE o.created_at >= '2024-06-01'
      AND o.created_at < '2024-07-01'
);
-- → 6,089ms
```

#### NOT EXISTS

```sql
SELECT u.id, u.name, u.email
FROM users u
WHERE NOT EXISTS (
    SELECT 1
    FROM orders o
    WHERE o.user_id = u.id
      AND o.created_at >= '2024-06-01'
      AND o.created_at < '2024-07-01'
);
-- → 4,029ms
```

#### Tại sao NOT chậm hơn rất nhiều so với không NOT?

```
IN/EXISTS (tìm CÓ):           354ms   → 9,999 rows
NOT IN/NOT EXISTS (tìm KHÔNG): 4,029ms → 8.72M rows
                                  ↑
                            Chậm hơn ~11 lần!
```

**Bản chất**: muốn biết ai KHÔNG có, buộc phải kiểm tra **TOÀN BỘ** bảng users (8.73M rows). Không có cách tắt đường.

Tương tự đời thực — bạn quản lý lớp 1000 học sinh, có danh sách 50 bạn đi thi:
- *"Ai đi thi?"* → cầm danh sách 50 người, gọi tên, xong!
- *"Ai KHÔNG đi thi?"* → phải **điểm danh tất cả 1000 người** rồi mới biết ai thiếu

> NOT chậm **không phải lỗi MySQL** — mà là bản chất bài toán "tìm cái không có" luôn tốn kém hơn "tìm cái có".

#### Cái bẫy chết người: NOT IN với NULL

```sql
SELECT 1 IN (1, 2, 3);        -- → 1 (TRUE)
SELECT 4 IN (1, 2, 3);        -- → 0 (FALSE)
SELECT 4 IN (1, 2, NULL);     -- → NULL (không phải FALSE!)
SELECT 4 NOT IN (1, 2, NULL); -- → NULL (không phải TRUE!)
```

**Tại sao?** Logic của SQL với NULL:

```
4 NOT IN (1, 2, NULL)

SQL kiểm tra từng giá trị:
  4 ≠ 1    → TRUE
  4 ≠ 2    → TRUE
  4 ≠ NULL → UNKNOWN   ← Không biết! NULL có thể là 4 cũng nên

NOT IN = tất cả phải TRUE
TRUE AND TRUE AND UNKNOWN = UNKNOWN (NULL)
```

Tương tự: *"Anh An có trong danh sách VIP không?"* — Danh sách: ["Bình", "Chi", ???] — 1 tên bị mất (NULL) → **Không biết**, vì tên bị mất có thể là "An".

**Hậu quả thực tế**: nếu subquery trả về **dù chỉ 1 giá trị NULL** → NOT IN trả về **0 rows** — mất toàn bộ kết quả!

```sql
-- Nếu orders có 1 row với user_id = NULL:
-- Query này trả về 0 ROWS — dù có hàng triệu user không có order!
WHERE u.id NOT IN (SELECT o.user_id FROM orders o WHERE ...)
-- → KẾT QUẢ RỖNG!
```

**NOT EXISTS không bị ảnh hưởng** — vì `NULL = u.id` luôn FALSE, row NULL tự bị loại.

```
┌──────────────────────────────────────────────┐
│  ✅  IN         — an toàn                     │
│  ❌  NOT IN     — NGUY HIỂM nếu có NULL      │
│  ✅  EXISTS     — an toàn                     │
│  ✅  NOT EXISTS — an toàn                     │
│                                                │
│  → Khi dùng NOT, LUÔN chọn NOT EXISTS         │
│    hoặc thêm WHERE column IS NOT NULL          │
└──────────────────────────────────────────────┘
```

---

### 5. LEFT JOIN + IS NULL — Cách khác tìm "cái không có"

```sql
SELECT u.id, u.name, u.email
FROM users u
LEFT JOIN orders o ON o.user_id = u.id
    AND o.created_at >= '2024-06-01'
    AND o.created_at < '2024-07-01'
WHERE o.id IS NULL;
-- → 10,688ms
```

LEFT JOIN giữ **tất cả users**, nếu không có order match thì cột orders = NULL → `WHERE o.id IS NULL` = tìm users không có order.

So sánh 3 cách tìm "KHÔNG CÓ":

| | NOT IN | NOT EXISTS | LEFT JOIN + IS NULL |
|---|---|---|---|
| **Thời gian** | **6,089ms** | **4,029ms** | **10,688ms** |
| **Strategy** | Materialize + check | Materialize + check | Nested loop (8.73M lần index lookup) |

LEFT JOIN chậm nhất vì phải **index lookup 8.73M lần** (1 lần cho mỗi user), trong khi NOT EXISTS materialize 1 lần rồi check bằng hash table.

> LEFT JOIN + IS NULL phù hợp hơn khi outer table **nhỏ** (ví dụ 100 VIP users → 100 lần lookup thay vì 8.73M).

---

### 6. Scalar Subquery trong SELECT — Đếm cho từng row

Bài toán: lấy 10,000 users kèm **số lượng orders** mỗi user.

#### Cách 1: Scalar Subquery

```sql
SELECT
    u.id, u.name,
    (SELECT COUNT(*) FROM orders o WHERE o.user_id = u.id) AS total_orders
FROM users u
WHERE u.id <= 10000;
-- → ~300ms — 10,000 lần index lookup, mỗi lần COUNT ~240 rows
```

#### Cách 2: LEFT JOIN + GROUP BY

```sql
SELECT u.id, u.name, COUNT(o.id) AS total_orders
FROM users u
LEFT JOIN orders o ON o.user_id = u.id
WHERE u.id <= 10000
GROUP BY u.id, u.name;
-- → 3,349ms — JOIN tạo 2.4M rows → temp table → GROUP BY
```

#### Cách 3: Derived Table (GROUP BY trước, JOIN sau)

```sql
SELECT u.id, u.name, o.total_orders
FROM users u
INNER JOIN (
    SELECT user_id, COUNT(*) AS total_orders
    FROM orders
    GROUP BY user_id
) AS o ON o.user_id = u.id
WHERE u.id <= 10000;
-- → 295ms — GROUP BY trước → temp table chỉ 10K rows → JOIN
```

#### So sánh

| | Scalar Subquery | JOIN + GROUP BY | Derived Table |
|---|---|---|---|
| **Thời gian** | **~300ms** | **3,349ms** | **295ms** |
| **Temp table** | Không | 2.4M rows | 10,000 rows |
| **Tư duy** | Đếm riêng mỗi user | Ghép hết rồi nhóm | Nhóm trước rồi ghép |

```
Scalar Subquery:    "Với mỗi user, đếm orders của user đó"
                     → 10,000 lần đếm nhỏ

JOIN + GROUP BY:    "Ghép hết user-order, rồi nhóm lại đếm"
                     → 2.4M rows qua temp table → chậm!

Derived Table:      "Đếm trước theo user_id, rồi mới ghép"
                     → Temp table chỉ 10K rows → nhanh
```

> **Scalar subquery không phải lúc nào cũng xấu!** Khi outer query ít rows + inner có index → có thể nhanh hơn JOIN. Nhưng outer query hàng triệu rows → scalar subquery chạy triệu lần → lúc đó Derived Table sẽ thắng.

---

## Q&A trong quá trình học

### Q1: "`SELECT 1 FROM ...` có nghĩa là gì?"

`SELECT 1` trả về **giá trị 1 cho mỗi row tìm được**. Nhưng trong EXISTS, giá trị trả về không quan trọng — EXISTS chỉ kiểm tra **có tồn tại row nào không**.

3 cách viết hoàn toàn tương đương:
```sql
WHERE EXISTS (SELECT 1 FROM orders o WHERE ...)
WHERE EXISTS (SELECT * FROM orders o WHERE ...)
WHERE EXISTS (SELECT 999 FROM orders o WHERE ...)
```

Dùng `SELECT 1` là convention để thể hiện ý định: "Tôi không cần data, chỉ cần kiểm tra tồn tại". Performance không khác gì — optimizer đều xử lý giống nhau.

### Q2: "Subquery trong IN chạy bao nhiêu lần?"

**1 lần duy nhất** (vì là uncorrelated subquery — không tham chiếu outer query). Subquery tạo ra tập kết quả, rồi outer query dùng tập đó để check cho tất cả rows.

Khác với EXISTS — là correlated subquery, **về mặt logic** phải chạy N lần (1 lần cho mỗi row outer). Nhưng MySQL 8.0 optimizer biến cả hai thành semi-join → thực tế performance giống nhau.

```
IN:     Subquery chạy 1 lần → tập hợp → check 8.7M users
EXISTS: Subquery chạy 8.7M lần (logic) → nhưng optimizer rewrite
```

### Q3: "NOT IN/NOT EXISTS chậm vì sao?"

Không phải vì NOT kém tối ưu, mà vì **bản chất bài toán**:
- Tìm CÓ → biết đích → đi thẳng đến 9,999 users match
- Tìm KHÔNG → phải kiểm tra **100% bảng** (8.73M users) → không có cách tắt đường

---

## Tổng kết

### Khi nào dùng gì

```
┌──────────────────────────────────────────────────────────┐
│  Kiểm tra "có tồn tại không"?                            │
│  ├── Subquery trả về ít rows → IN                        │
│  ├── Outer table nhỏ + inner có index → EXISTS           │
│  └── MySQL 8.0 tự tối ưu cả hai (semi-join)             │
│                                                           │
│  Kiểm tra "KHÔNG tồn tại"?                               │
│  └── LUÔN dùng NOT EXISTS (tránh NOT IN vì bẫy NULL)    │
│                                                           │
│  Cần lấy data từ cả 2 bảng?                              │
│  └── JOIN (bắt buộc)                                     │
│                                                           │
│  Cần đếm/tổng hợp cho mỗi row?                          │
│  ├── Ít rows → Scalar subquery hoặc Derived table        │
│  └── Nhiều rows → Derived table (GROUP BY trước, JOIN sau)│
└──────────────────────────────────────────────────────────┘
```

### Quy tắc vàng

1. **MySQL 8.0 semi-join** biến IN và EXISTS thành cùng execution plan → không cần lo chọn sai
2. **NOT IN nguy hiểm** — 1 NULL trong subquery = mất toàn bộ kết quả → dùng NOT EXISTS
3. **JOIN + DISTINCT** thường chậm hơn IN/EXISTS vì dedup muộn (sau khi đã join hết)
4. **Scalar subquery** tốt khi outer query ít rows, nguy hiểm khi nhiều rows (N+1 problem)
5. **Derived table** (GROUP BY trước, JOIN sau) thường tốt hơn JOIN rồi GROUP BY — giảm kích thước temp table
