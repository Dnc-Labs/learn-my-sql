# Bài 4: JOIN Optimization

## Mục tiêu

Hiểu cách MySQL thực thi JOIN (Nested Loop, Hash Join), cách optimizer chọn join order, cách đọc EXPLAIN ANALYZE, và khi nào cần can thiệp optimizer.

---

## Lý thuyết & Thực hành

### 1. Cách đọc EXPLAIN ANALYZE

Trước khi tối ưu JOIN, cần biết đọc execution plan. Ví dụ:

```sql
EXPLAIN ANALYZE
SELECT u.name, o.total_amount
FROM orders o
INNER JOIN users u ON u.id = o.user_id
WHERE o.id <= 100;
```

```
-> Nested loop inner join  (cost=131 rows=100) (actual time=2.4..6.9 rows=100 loops=1)
    -> Filter: (o.id <= 100)  (cost=21.1 rows=100) (actual time=0.04..0.07 rows=100 loops=1)
        -> Index range scan on o using PRIMARY over (id <= 100)
           (cost=21.1 rows=100) (actual time=0.035..0.055 rows=100 loops=1)
    -> Single-row index lookup on u using PRIMARY (id=o.user_id)
       (cost=1 rows=1) (actual time=0.067..0.067 rows=1 loops=100)
```

#### Quy tắc 1: Càng thụt sâu = chạy trước

```
Cấp 0: -> Nested loop inner join          ← chạy SAU (tổng hợp kết quả)
Cấp 1:     -> Filter: (o.id <= 100)       ← chạy giữa
Cấp 2:         -> Index range scan on o   ← chạy ĐẦU TIÊN
Cấp 1:     -> Single-row index lookup     ← chạy cho mỗi row từ cấp trên
```

Tưởng tượng như **cây lộn ngược** — gốc ở trên, lá ở dưới, lá chạy trước:

```
        Nested loop inner join          ← Bước 3: ghép
           /              \
    Filter (o.id<=100)    PK lookup u   ← Bước 2 & lặp lại
         |
    Index range scan o                  ← Bước 1: bắt đầu từ đây
```

#### Quy tắc 2: Mỗi dòng có 2 phần — Ước tính vs Thực tế

```
-> Index range scan on o using PRIMARY over (id <= 100)
   ├── (cost=21.1 rows=100)                          ← OPTIMIZER ƯỚC TÍNH
   └── (actual time=0.035..0.0553 rows=100 loops=1)  ← THỰC TẾ KHI CHẠY
```

| Trường | Ý nghĩa |
|---|---|
| `cost=21.1` | Chi phí ước tính (đơn vị nội bộ MySQL) |
| `rows=100` | Số rows **optimizer đoán** sẽ trả về |
| `actual time=0.035..0.0553` | Thời gian thật: **0.035ms** trả row đầu, **0.0553ms** trả row cuối |
| `rows=100` (actual) | Số rows **thực tế** trả về |
| `loops=1` | Bước này chạy **1 lần** |

> Khi `rows` ước tính **sai nhiều** so với actual → optimizer chọn sai plan → query chậm.

#### Quy tắc 3: `loops` cho biết bước đó chạy bao nhiêu lần

```
-> Single-row index lookup on u using PRIMARY (id=o.user_id)
   (actual time=0.067..0.067 rows=1 loops=100)
                                               ↑
                                        Chạy 100 LẦN!
```

**Thời gian thật = actual time × loops**: `0.067ms × 100 = 6.7ms`

#### Quy tắc 4: Tổng hợp — đọc toàn bộ plan

```
-> Nested loop inner join (actual time=2.4..6.9 rows=100 loops=1)
   │
   │  "Nested loop" = 2 vòng lặp lồng nhau, tổng 6.9ms, 100 rows
   │
   ├── -> Filter → Index range scan on o using PRIMARY (id <= 100)
   │      Đọc index PK bảng orders, lấy id 1→100
   │      Chạy 1 lần, 100 rows, 0.055ms
   │
   └── -> Single-row index lookup on u using PRIMARY (id=o.user_id)
          Với MỖI order, lookup PK bảng users lấy name
          Chạy 100 lần, mỗi lần 0.067ms
          Tổng: 0.067 × 100 = 6.7ms
```

#### Tóm tắt

```
┌──────────────────────────────────────────────────────┐
│  1. Thụt sâu nhất = chạy đầu tiên                   │
│  2. cost/rows = ước tính, actual = thực tế           │
│  3. loops = số lần lặp lại                            │
│  4. Thời gian thật = actual time × loops             │
│  5. rows ước tính ≠ actual → dấu hiệu plan tệ       │
└──────────────────────────────────────────────────────┘
```

---

### 2. Nested Loop Join — Strategy mặc định

```sql
EXPLAIN ANALYZE
SELECT u.name, o.total_amount
FROM orders o
INNER JOIN users u ON u.id = o.user_id
WHERE o.id <= 100;
```

```
→ Nested loop inner join (actual time=2.4..6.9 rows=100)
    → Index range scan on o (100 rows, loops=1)       ← OUTER TABLE
    → PK lookup on u (1 row, loops=100)                ← INNER TABLE
```

Hoạt động giống **2 vòng FOR lồng nhau**:

```
for each row in orders (WHERE id <= 100):    ← outer: 100 rows
    INDEX lookup users WHERE id = o.user_id   ← inner: PK lookup
    → ghép kết quả
```

NLJ nhanh khi inner table **có index** trên cột join. Mỗi lookup = O(log n).

---

### 3. Outer table vs Inner table — Ai chọn?

**Optimizer tự chọn**, không phải bạn.

```sql
-- Dù viết orders JOIN users
FROM orders o INNER JOIN users u ON u.id = o.user_id WHERE o.id <= 100;

-- Hay viết users JOIN orders (ngược lại)
FROM users u INNER JOIN orders o ON o.user_id = u.id WHERE o.id <= 100;

-- Optimizer đều chọn: orders làm OUTER (100 rows), users làm INNER
```

Chứng minh: viết ngược thứ tự, EXPLAIN ANALYZE cho **plan giống hệt**:

```
→ Cả 2 cách đều: scan orders (100 rows) → lookup users (100 lần PK)
```

```
┌──────────────────────────────────────────────────────────┐
│  SQL là ngôn ngữ KHAI BÁO (declarative):                 │
│  → Bạn nói "TÔI CẦN GÌ" (what)                          │
│  → Optimizer quyết định "LÀM NHƯ THẾ NÀO" (how)         │
│                                                            │
│  Thứ tự bảng trong FROM/JOIN = KHÔNG ảnh hưởng            │
│  Optimizer tự chọn bảng ít rows sau filter làm OUTER      │
└──────────────────────────────────────────────────────────┘
```

Nguyên tắc optimizer:

```
┌──────────────────────────────────────────────┐
│  OUTER table = bảng được duyệt (driving)     │
│  → Nên là bảng CÓ ÍT ROWS hơn sau filter   │
│                                               │
│  INNER table = bảng được lookup              │
│  → Cần có INDEX trên cột join                │
└──────────────────────────────────────────────┘
```

---

### 4. Hash Join — Khi không có index

Tạo 2 bảng test **không có index**:

```sql
CREATE TABLE orders_no_idx AS SELECT * FROM orders WHERE id <= 50000;
CREATE TABLE users_no_idx AS SELECT * FROM users WHERE id <= 50000;
-- Cả 2 đều KHÔNG có index nào
```

```sql
EXPLAIN ANALYZE
SELECT u.name, o.total_amount
FROM orders_no_idx o
INNER JOIN users_no_idx u ON u.id = o.user_id
WHERE o.total_amount > 900;
```

```
-> Inner hash join (u.id = o.user_id)  (actual time=18.1..27.6 rows=4945)
    -> Table scan on u  (actual time=0.007..6.91 rows=48586)
    -> Hash
        -> Filter: (o.total_amount > 900)  (actual time=0.037..17.4 rows=4945)
            -> Table scan on o  (actual time=0.027..13.8 rows=50000)
```

> Lưu ý: nếu chỉ 1 bảng không có index nhưng bảng kia **có index**, MySQL vẫn dùng Nested Loop (scan bảng không index → lookup bảng có index). Hash Join chỉ xuất hiện khi **cả 2 phía đều không có index** phù hợp.

#### Hash Join hoạt động như thế nào?

```
┌──────────────────────────────────────────────────────────┐
│  Bước 1 — BUILD: Tạo hash table từ bảng nhỏ hơn        │
│                                                           │
│  Scan orders_no_idx → filter total_amount > 900          │
│  → 4,945 rows                                            │
│  → Tạo hash table: { user_id → row data }               │
│                                                           │
│  hash(user_id=100) → slot 37: (100, 950.00)             │
│  hash(user_id=205) → slot 12: (205, 920.00)             │
│  ...4,945 entries                                        │
│  Mất: 17.4ms                                             │
├──────────────────────────────────────────────────────────┤
│  Bước 2 — PROBE: Duyệt bảng kia, tra hash table        │
│                                                           │
│  Scan users_no_idx → 48,586 rows                         │
│  Với MỖI user:                                           │
│    hash(u.id) → tìm trong hash table → match? → ghép    │
│                                                           │
│  u.id=1   → hash → không có → bỏ                        │
│  u.id=100 → hash → CÓ! → ghép                           │
│  Mất: 27.6ms tổng                                        │
└──────────────────────────────────────────────────────────┘
```

#### So sánh Nested Loop vs Hash Join

| | Nested Loop | Hash Join |
|---|---|---|
| **Cần index?** | Có (trên inner table) | **Không** |
| **Tốt khi** | Outer nhỏ, inner có index | Không có index, equi-join (`=`) |
| **Bộ nhớ** | Ít | Cần RAM cho hash table |
| **Complexity** | O(A × log B) | O(A + B) |
| **MySQL hỗ trợ** | Mọi version | **8.0.18+** |

---

### 5. Join Order — Khi Optimizer chọn sai

Tạo bảng `order_items` để test JOIN 3 bảng:

```sql
CREATE TABLE order_items (
    id INT NOT NULL AUTO_INCREMENT,
    order_id INT NOT NULL,
    product_name VARCHAR(100) NOT NULL,
    quantity INT NOT NULL DEFAULT 1,
    price DECIMAL(10,2) NOT NULL,
    PRIMARY KEY (id),
    KEY idx_order_id (order_id)
);
-- Insert 200K rows...
```

#### Optimizer tự chọn (chọn sai)

```sql
EXPLAIN ANALYZE
SELECT u.name, o.total_amount, oi.product_name, oi.price
FROM users u
INNER JOIN orders o ON o.user_id = u.id
INNER JOIN order_items oi ON oi.order_id = o.id
WHERE u.id <= 100
  AND o.status = 'paid'
  AND oi.price > 400;
```

```
→ 705ms — Join order: users (100) → orders (5,961) → order_items (71)

Nested loop inner join (actual time=13.2..705 rows=71)
    Nested loop inner join (actual time=13..698 rows=5961)
        Index range scan on u (100 rows, loops=1)
        Index lookup on o (59.6 rows mỗi user, loops=100)    ← chậm!
    Filter + Index lookup on oi (0.012 rows, loops=5961)
```

#### STRAIGHT_JOIN ép ngược thứ tự

```sql
EXPLAIN ANALYZE
SELECT STRAIGHT_JOIN u.name, o.total_amount, oi.product_name, oi.price
FROM order_items oi
INNER JOIN orders o ON o.id = oi.order_id
INNER JOIN users u ON u.id = o.user_id
WHERE u.id <= 100
  AND o.status = 'paid'
  AND oi.price > 400;
```

```
→ 48ms — Join order: order_items (29,754) → orders (71) → users (71)

Nested loop inner join (actual time=2.34..48 rows=71)
    Nested loop inner join (actual time=0.985..43.9 rows=71)
        Filter + Table scan on oi (29,754 rows)
        PK lookup on o + filter (0.002 rows, loops=29,754)    ← mỗi lần PK cực nhanh
    PK lookup on u (1 row, loops=71)
```

#### So sánh

| | Optimizer tự chọn | STRAIGHT_JOIN |
|---|---|---|
| **Thời gian** | **705ms** | **48ms** |
| **Join order** | users → orders → order_items | order_items → orders → users |
| **Vấn đề** | Index lookup orders ~7ms/lần × 100 = chậm | PK lookup ~0.6μs/lần × 29,754 = nhanh |

Optimizer **đánh giá sai cost** của bước orders lookup. `actual time` cho thấy sự thật mà `cost` không thấy được.

---

### 6. Cách can thiệp join order

```sql
-- STRAIGHT_JOIN — ép đúng thứ tự trong FROM
SELECT STRAIGHT_JOIN ... FROM oi JOIN o JOIN u ...

-- Optimizer hints (MySQL 8.0) — linh hoạt hơn
SELECT /*+ JOIN_ORDER(oi, o, u) */ ...
SELECT /*+ NO_HASH_JOIN(t1) */ ...
SELECT /*+ INDEX(orders idx_created) */ ...
```

---

### 7. ON vs WHERE khi JOIN — Filter khi nào?

Optimizer gộp **cả điều kiện ON và WHERE** rồi push filter xuống sớm nhất:

```sql
SELECT u.name, o.total_amount, oi.product_name
FROM users u
INNER JOIN orders o ON o.user_id = u.id       -- điều kiện JOIN
INNER JOIN order_items oi ON oi.order_id = o.id
WHERE u.id <= 100          -- WHERE cho users
  AND o.status = 'paid'    -- WHERE cho orders
  AND oi.price > 400;      -- WHERE cho order_items
```

```
Optimizer KHÔNG chạy theo logic SQL:
  1. JOIN hết 3 bảng → hàng triệu rows
  2. WHERE lọc → còn 71 rows
  ❌ Lãng phí!

Optimizer THỰC TẾ:
  1. users WHERE id <= 100        → 100 rows (filter sớm!)
  2. JOIN orders ON + WHERE paid  → 5,961 rows (gộp ON + WHERE)
  3. JOIN order_items ON + WHERE price > 400 → 71 rows
  ✅ Filter sớm nhất có thể!
```

#### Ngoại lệ quan trọng: LEFT JOIN — ON và WHERE khác nhau!

Với INNER JOIN, đặt điều kiện ở ON hay WHERE **không khác gì**. Nhưng LEFT JOIN thì **khác hoàn toàn**:

```sql
-- Điều kiện ở ON: filter TRƯỚC join → giữ tất cả left rows
SELECT u.name, o.total_amount
FROM users u
LEFT JOIN orders o ON o.user_id = u.id AND o.status = 'paid'
WHERE u.id <= 10;
-- → Trả về TẤT CẢ 10 users, orders không paid → NULL

-- Điều kiện ở WHERE: filter SAU join → loại NULL rows
SELECT u.name, o.total_amount
FROM users u
LEFT JOIN orders o ON o.user_id = u.id
WHERE u.id <= 10 AND o.status = 'paid';
-- → Chỉ users CÓ orders paid (biến LEFT JOIN thành INNER JOIN!)
```

```
┌───────────────────────────────────────────────────────┐
│  INNER JOIN: ON vs WHERE → GIỐNG NHAU                 │
│                                                        │
│  LEFT JOIN:                                            │
│  ├── ON:    filter TRƯỚC join → giữ tất cả left rows  │
│  └── WHERE: filter SAU join → loại bỏ NULL rows       │
│             → biến LEFT JOIN thành INNER JOIN!         │
└───────────────────────────────────────────────────────┘
```

---

## Q&A trong quá trình học

### Q1: "Inner table và outer table là gì? Ai chọn?"

- **Outer table** (driving table) = bảng được duyệt trước, nằm ở **nhánh trái** trong EXPLAIN
- **Inner table** = bảng được lookup cho mỗi row của outer, nằm ở **nhánh phải** trong EXPLAIN
- **Optimizer tự chọn** — thứ tự bạn viết trong FROM/JOIN không ảnh hưởng
- Optimizer chọn bảng **ít rows nhất sau filter** làm outer

```
for each row in outer_table:     ← bảng ít rows
    lookup inner_table            ← bảng có index
```

### Q2: "Trong quá trình JOIN, SQL filter theo điều kiện ON và WHERE cùng lúc?"

Đúng! Với INNER JOIN, optimizer **gộp ON + WHERE** rồi push filter xuống sớm nhất có thể, thay vì join hết rồi mới filter. Nhưng với LEFT JOIN, ON và WHERE có ý nghĩa khác nhau — ON filter trước join (giữ NULL), WHERE filter sau join (loại NULL).

---

## Tổng kết

### 3 join strategy của MySQL

| | Nested Loop | Hash Join |
|---|---|---|
| **Cần index?** | Có | Không |
| **Tốt khi** | Outer nhỏ, inner có index | Không có index, equi-join |
| **MySQL** | Mọi version | 8.0.18+ |

### Quy trình xử lý query chậm

```
Query chậm
    │
    ▼
Bước 1: EXPLAIN ANALYZE
    → actual rows vs estimated rows sai lệch lớn?
    │
    ├── CÓ → Bước 2: ANALYZE TABLE (cập nhật statistics)
    │         → Chạy lại → vẫn chậm?
    │             │
    │             ├── CÓ → Bước 3
    │             └── KHÔNG → Done ✅
    │
    └── KHÔNG → Bước 3: Kiểm tra index
                 → Thiếu? → Thêm index
                 → Đủ rồi? → Bước 4
    │
    ▼
Bước 4: Rewrite query
    → STRAIGHT_JOIN / optimizer hints
    → Derived table
    → Tách thành 2 query
    │
    ▼
Bước 5: So sánh trước/sau bằng EXPLAIN ANALYZE
```

### Quy tắc vàng

```
┌──────────────────────────────────────────────────────────┐
│  1. 95% trường hợp → TIN OPTIMIZER                      │
│  2. Chỉ can thiệp khi EXPLAIN ANALYZE chứng minh sai    │
│  3. Ưu tiên: index → ANALYZE TABLE → rewrite → hints    │
│  4. INNER JOIN: ON vs WHERE giống nhau                   │
│  5. LEFT JOIN: ON vs WHERE KHÁC nhau — cẩn thận!        │
│  6. Thứ tự bảng trong FROM không ảnh hưởng (INNER JOIN) │
└──────────────────────────────────────────────────────────┘
```
