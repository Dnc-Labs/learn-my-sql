# Bài 3: EXPLAIN với JOIN — Nested Loop & Access Type

## Mục tiêu

Hiểu cách đọc EXPLAIN khi query có JOIN: MySQL chọn bảng nào chạy trước, dùng thuật toán gì, và tại sao index trên cột JOIN cực kỳ quan trọng.

---

## Lý thuyết

### Nested Loop Join — MySQL JOIN như thế nào?

MySQL dùng thuật toán **Nested Loop Join** — vòng lặp lồng nhau:

```
┌──────────────────────────────────────────────────────────┐
│  // Pseudocode                                           │
│  for (mỗi row trong bảng_1) {        ← Driving table   │
│      for (mỗi row trong bảng_2) {    ← Driven table    │
│          if (điều kiện JOIN khớp) {                      │
│              → trả về kết quả                            │
│          }                                               │
│      }                                                   │
│  }                                                       │
│                                                          │
│  Tổng rows quét = rows(driving) × rows(driven per match)│
│  → Driving table CÓ ÍT ROW = nhanh hơn!                │
└──────────────────────────────────────────────────────────┘
```

### Tương tự đời thực

Giống bạn tìm đơn hàng của 1 khách hàng:

```
┌──────────────────────────────────────────────────────────┐
│  Danh sách khách hàng        Kho đơn hàng               │
│  ┌─────────────────────┐     ┌─────────────────────┐    │
│  │ id=100: Nguyễn Văn A│────→│ order #1 (user=100) │    │
│  │                      │────→│ order #2 (user=100) │    │
│  │                      │────→│ order #3 (user=100) │    │
│  └─────────────────────┘     └─────────────────────┘    │
│                                                          │
│  Bước 1: Tìm khách hàng id=100 (nhanh, PK)             │
│  Bước 2: Lấy tất cả đơn hàng của khách đó (dùng index) │
│                                                          │
│  Nếu KHÔNG có index trên orders.user_id?                │
│  → Phải lục TOÀN BỘ kho đơn hàng cho mỗi khách!       │
│  → 1 khách × 2M đơn = 2M rows quét (rất chậm)         │
└──────────────────────────────────────────────────────────┘
```

### EXPLAIN với JOIN hiện nhiều dòng

```
┌──────────────────────────────────────────────────────────┐
│  EXPLAIN hiện NHIỀU DÒNG — mỗi dòng 1 bảng:            │
│                                                          │
│  Dòng 1 (Driving table): bảng quét TRƯỚC               │
│  Dòng 2 (Driven table):  bảng quét SAU, cho mỗi row    │
│                           của dòng 1                     │
└──────────────────────────────────────────────────────────┘
```

### eq_ref vs ref trong JOIN

```
┌──────────────────────────────────────────────────────────┐
│  ┌──────────┬──────────────────────┬──────────────────┐  │
│  │          │ eq_ref               │ ref              │  │
│  ├──────────┼──────────────────────┼──────────────────┤  │
│  │ Index    │ PK hoặc UNIQUE       │ Non-unique       │  │
│  │ Rows/lần │ Luôn = 1             │ Có thể > 1      │  │
│  │ Khi nào  │ JOIN bằng PK/UNIQUE  │ JOIN bằng index  │  │
│  │          │                      │ thường           │  │
│  └──────────┴──────────────────────┴──────────────────┘  │
│                                                          │
│  eq_ref là access type TỐT NHẤT cho JOIN                │
│  → Mỗi lần lookup chỉ trả đúng 1 row                   │
└──────────────────────────────────────────────────────────┘
```

---

## Thực hành

### Query 1: JOIN cơ bản — const + ref

```sql
EXPLAIN SELECT u.id, u.name, o.id AS order_id, o.total_amount
FROM users u
JOIN orders o ON o.user_id = u.id
WHERE u.id = 100;
```

**Kết quả:**

| table | type | key | key_len | ref | rows |
|---|---|---|---|---|---|
| u | **const** | PRIMARY | 4 | const | 1 |
| o | **ref** | idx_user_status_created | 4 | const | 269 |

**Phân tích:**
- Dòng 1: Tìm user id=100 bằng PK → đúng 1 row (const)
- Dòng 2: Tìm orders có user_id=100 bằng index → ~269 rows (ref)
- Tổng rows quét = 1 + 269 = **270 rows**

### Query 2: JOIN không có index — Full Table Scan!

```sql
EXPLAIN SELECT u.id, u.name, o.id AS order_id
FROM users u
JOIN orders o ON o.total_amount = u.id
WHERE u.id = 100;
```

**Kết quả:**

| table | type | key | rows | filtered | Extra |
|---|---|---|---|---|---|
| u | **const** | PRIMARY | 1 | 100.00 | |
| o | **ALL** | NULL | 2,399,466 | 10.00 | Using where |

**Phân tích:**
- `total_amount` không có index → Full Table Scan 2.4M rows!
- filtered = 10% → 90% quét phí
- So sánh: 270 rows vs 2,400,000 rows → **gấp ~8,900 lần!**

> JOIN mà driven table không có index = thảm hoạ.

### Query 3: Driving table nhiều rows — Nested Loop nhân lên

```sql
EXPLAIN SELECT u.id, u.name, o.id AS order_id, o.total_amount
FROM users u
JOIN orders o ON o.user_id = u.id
WHERE u.id BETWEEN 100 AND 105;
```

**Kết quả:**

| table | type | key | ref | rows | Extra |
|---|---|---|---|---|---|
| u | **range** | PRIMARY | NULL | 6 | Using where |
| o | **ref** | idx_user_status_created | sandbox.u.id | 230 | |

**Phân tích:**
- Driving table: 6 users (range scan trên PK)
- Driven table: ~230 orders **per user** (ref = sandbox.u.id)
- ref = `sandbox.u.id` → MySQL lấy giá trị u.id từ mỗi row, dùng để lookup index
- Tổng rows quét ≈ 6 + (6 × 230) = **1,386 rows**

Driving table tăng = tổng rows tăng **nhân lên**!

### Query 4: MySQL Optimizer tự đảo thứ tự JOIN

```sql
-- Viết: FROM orders o JOIN users u
EXPLAIN SELECT o.id, o.total_amount, u.name
FROM orders o
JOIN users u ON u.id = o.user_id
WHERE o.user_id BETWEEN 100 AND 105;
```

**Kết quả:**

| table | type | key | rows |
|---|---|---|---|
| u | **range** | PRIMARY | 6 |
| o | **ref** | idx_user_status_created | 230 |

MySQL **đảo thứ tự**! Dù viết `FROM orders o JOIN users u`, MySQL vẫn chọn users chạy trước vì hiệu quả hơn:
- Cách MySQL chọn: 6 × 230 = 1,380 rows
- Nếu không đảo: 1,491 × 1 = 2,982 rows

### Query 5: STRAIGHT_JOIN — ép thứ tự, thấy eq_ref

```sql
EXPLAIN SELECT o.id, o.total_amount, u.name
FROM orders o
STRAIGHT_JOIN users u ON u.id = o.user_id
WHERE o.user_id BETWEEN 100 AND 105;
```

**Kết quả:**

| table | type | key | ref | rows | Extra |
|---|---|---|---|---|---|
| o | **range** | idx_user_status_created | NULL | 1491 | Using index condition |
| u | **eq_ref** | PRIMARY | sandbox.o.user_id | 1 | |

**Phân tích:**
- `STRAIGHT_JOIN` = bắt MySQL chạy đúng thứ tự bạn viết
- Dòng 1: orders quét 1,491 rows (range)
- Dòng 2: users lookup PK cho **mỗi order** → **eq_ref**, luôn 1 row
- ref = `sandbox.o.user_id` → lấy user_id từ mỗi order để lookup

> **eq_ref** xuất hiện khi driven table JOIN bằng PK/UNIQUE → đảm bảo chỉ 1 row match.

---

## Tổng kết

### 4 bài học chính

```
1. EXPLAIN hiện NHIỀU DÒNG — mỗi dòng 1 bảng
   Dòng trên = driving, dòng dưới = driven

2. Nested Loop: driving × driven = tổng rows quét
   → Driving table ít rows = nhanh hơn

3. Driven table PHẢI CÓ INDEX trên cột JOIN
   → Không index = Full Table Scan cho MỖI row!

4. MySQL optimizer TỰ ĐẢO thứ tự JOIN
   → Không theo thứ tự FROM bạn viết
   → STRAIGHT_JOIN để ép (hiếm khi cần)
```

### Bảng so sánh các query

| Query | Driving | Driven | Type (driven) | Tổng rows |
|---|---|---|---|---|
| WHERE id = 100 | users (1) | orders (269) | ref | ~270 |
| JOIN trên total_amount | users (1) | orders (2.4M) | ALL | ~2.4M |
| WHERE id 100..105 | users (6) | orders (230/user) | ref | ~1,386 |
| STRAIGHT_JOIN | orders (1491) | users (1/order) | eq_ref | ~2,982 |

---

## Production Notes

1. **Luôn có index trên cột JOIN** — đây là quy tắc số 1 cho performance JOIN
2. **Để optimizer tự chọn thứ tự** — hầu như luôn chọn đúng. Chỉ dùng STRAIGHT_JOIN khi benchmark chứng minh optimizer sai
3. **Kiểm tra cột ref trong EXPLAIN** — nó cho biết MySQL dùng giá trị nào để lookup. `const` = giá trị cố định, `sandbox.table.col` = lấy từ bảng khác (nested loop)
4. **JOIN nhiều bảng** — EXPLAIN hiện N dòng cho N bảng. Đọc từ trên xuống = thứ tự thực thi
5. **Ở Shopee/Tiki**: Query JOIN orders + users + products — nếu thiếu index trên FK thì 1 query có thể quét hàng trăm triệu rows

---

## Câu hỏi suy ngẫm

1. Bạn có query: `SELECT * FROM orders o JOIN users u ON u.id = o.user_id WHERE o.status = 'pending'`. Hiện tại type ở dòng users là ref (không phải eq_ref). Nguyên nhân có thể là gì? (Gợi ý: u.id có phải PK không?)

2. Tại sao MySQL optimizer thường đặt bảng nhỏ hơn làm driving table? Nếu cả 2 bảng đều lớn (10M rows), bạn có thể làm gì để tối ưu JOIN?
