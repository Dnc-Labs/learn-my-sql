# Bài 2: key_len Detective — Đọc hiểu MySQL dùng bao nhiêu cột index

## Mục tiêu

Hiểu cách tính key_len trong EXPLAIN output để biết chính xác MySQL dùng **bao nhiêu cột** của composite index. Đây là kỹ năng "thám tử" quan trọng nhất khi debug index.

---

## Lý thuyết

### key_len là gì?

key_len cho biết **tổng số bytes** mà MySQL dùng từ index. Từ con số này, bạn suy ngược ra MySQL dùng bao nhiêu cột của composite index.

### key_len Cheat Sheet

```
┌──────────────────────────────────────────────────────────┐
│              key_len CHEAT SHEET                         │
│                                                          │
│  Kiểu dữ liệu        │ Bytes  │ Ghi chú               │
│  ─────────────────────┼────────┼───────────────────────  │
│  TINYINT              │ 1      │                         │
│  SMALLINT             │ 2      │                         │
│  INT                  │ 4      │                         │
│  BIGINT               │ 8      │                         │
│  FLOAT                │ 4      │                         │
│  DOUBLE               │ 8      │                         │
│  DATE                 │ 3      │                         │
│  DATETIME             │ 5      │ (MySQL 5.6.4+)         │
│  TIMESTAMP            │ 4      │                         │
│  ENUM                 │ 1      │ (≤ 255 values)         │
│  ENUM                 │ 2      │ (> 255 values)         │
│  CHAR(n) utf8mb4      │ n × 4  │                         │
│  VARCHAR(n) utf8mb4   │ n × 4 + 2 │ +2 cho length prefix│
│                                                          │
│  ⚠️ Nếu cột NULLABLE: cộng thêm 1 byte                │
└──────────────────────────────────────────────────────────┘
```

### Quy tắc quan trọng

```
┌──────────────────────────────────────────────────────────┐
│  key_len = TỔNG CỘNG các cột index được dùng            │
│  (cộng dồn từ trái sang phải theo left-most prefix)     │
│                                                          │
│  Ví dụ: Index (A, B, C)                                 │
│  WHERE A = 1           → key_len = size(A)              │
│  WHERE A = 1 AND B = 2 → key_len = size(A) + size(B)   │
│  WHERE A AND B AND C   → key_len = size(A+B+C)         │
└──────────────────────────────────────────────────────────┘
```

---

## Thực hành

### Bước 1: Xem cấu trúc bảng orders

```sql
SHOW CREATE TABLE orders;
```

Cấu trúc composite index `idx_user_status_created`:

```
user_id    = INT NOT NULL      = 4 bytes
status     = ENUM NOT NULL     = 1 byte
created_at = DATETIME NOT NULL = 5 bytes
Tổng key_len tối đa            = 10 bytes
```

### Bước 2: key_len tăng dần khi thêm điều kiện

```sql
-- Query A: chỉ WHERE user_id
EXPLAIN SELECT * FROM orders WHERE user_id = 100;
-- → key_len = 4 → dùng [user_id] — 1/3 cột

-- Query B: WHERE user_id + status
EXPLAIN SELECT * FROM orders WHERE user_id = 100 AND status = 'shipped';
-- → key_len = 5 → dùng [user_id + status] — 2/3 cột

-- Query C: WHERE user_id + status + created_at range
EXPLAIN SELECT * FROM orders WHERE user_id = 100 AND status = 'shipped' AND created_at > '2024-06-01';
-- → key_len = 10 → dùng CẢ 3 CỘT — 3/3 cột
```

**Kết quả:**

| Query | WHERE | key_len | Cột index dùng | rows | type |
|---|---|---|---|---|---|
| A | user_id | **4** | 1/3 | 269 | ref |
| B | user_id + status | **5** | 2/3 | 56 | ref |
| C | user_id + status + created_at | **10** | 3/3 | 21 | range |

> Thêm điều kiện → key_len tăng → rows giảm → query nhanh hơn!

### Bước 3: key_len bị "cắt" khi vi phạm left-most prefix

```sql
-- Query D: WHERE user_id + created_at (BỎ QUA status — cột giữa)
EXPLAIN SELECT * FROM orders WHERE user_id = 100 AND created_at > '2024-06-01';
-- → key_len = 4 → CHỈ DÙNG user_id!

-- Query E: WHERE status only (BỎ QUA user_id — cột đầu tiên!)
EXPLAIN SELECT * FROM orders WHERE status = 'shipped';
-- → key: NULL, type: ALL → KHÔNG DÙNG INDEX GÌ CẢ!
```

**Kết quả:**

| Query | WHERE | key_len | Cột index dùng | rows | type |
|---|---|---|---|---|---|
| D | user_id + ~~created_at~~ | **4** | 1/3 | 269 | ref |
| E | ~~status~~ | **NULL** | 0/3 | 2.4M | ALL |

```
┌──────────────────────────────────────────────────────────┐
│  Query D: Bỏ qua cột giữa (status)                     │
│  → created_at KHÔNG thể dùng index                      │
│  → key_len = 4 (chỉ user_id)                           │
│  → rows = 269 (giống Query A!)                          │
│  → Extra: Using index condition (ICP filter created_at)  │
│                                                          │
│  Query E: Bỏ qua cột đầu (user_id)                     │
│  → Mất entry point vào index                            │
│  → Full Table Scan 2.4M rows!                           │
│  → Giống tra từ điển mà không biết chữ cái đầu         │
└──────────────────────────────────────────────────────────┘
```

### Bước 4: key_len trên bảng users — phát hiện NULLABLE

```sql
EXPLAIN SELECT * FROM users WHERE email = 'user500000@example.com';
-- → key_len = 403
```

Phân tích:

```
┌──────────────────────────────────────────────┐
│  key_len = 403 → phân tích:                 │
│                                              │
│  VARCHAR(100) utf8mb4 = 100 × 4 = 400       │
│  + 2 bytes (length prefix)       = 402       │
│  + 1 byte (NULLABLE)             = 403 ✅    │
│                                              │
│  Mẹo: key_len lẻ so với tính toán?          │
│  → Khả năng cao cột đó NULLABLE!            │
│                                              │
│  Production tip: Nếu cột luôn có giá trị,   │
│  nên đặt NOT NULL → tiết kiệm 1 byte,      │
│  MySQL optimize tốt hơn.                     │
└──────────────────────────────────────────────┘
```

### Bước 5: Bài tập tự tính key_len

```sql
CREATE TABLE test_keylen (
    id INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
    name VARCHAR(50) NOT NULL,      -- utf8mb4
    age TINYINT NULL,
    city VARCHAR(30) NULL,          -- utf8mb4
    INDEX idx_name_age_city (name, age, city)
);
```

| Query | Tính toán | key_len |
|---|---|---|
| `WHERE name = 'Nguyen'` | 50×4+2 = **202** | 202 |
| `WHERE name AND age` | 202 + (1+1) = **204** | 204 |
| `WHERE name AND age AND city` | 202 + 2 + (30×4+2+1) = **327** | 327 |

> **Lỗi hay gặp**: Quên cộng dồn các cột trước. key_len của cột thứ 2 = size(cột 1) + size(cột 2), KHÔNG phải chỉ size(cột 2).

---

## Tổng kết

### key_len Detective — Quy trình

```
Bước 1: Xem key_len trong EXPLAIN
      ↓
Bước 2: Xem kiểu dữ liệu các cột trong index (SHOW CREATE TABLE)
      ↓
Bước 3: Tính từ trái sang phải, cộng dồn cho đến khi khớp key_len
      ↓
Bước 4: Số cột tính được = số cột MySQL thật sự dùng
      ↓
Nếu ít hơn mong đợi → kiểm tra left-most prefix rule!
```

### Bảng tổng kết từ thực hành

| | key_len | Cột dùng | rows | Nhận xét |
|---|---|---|---|---|
| user_id only | 4 | 1/3 | 269 | Cơ bản |
| + status | 5 | 2/3 | 56 | Giảm 5x rows |
| + created_at | 10 | 3/3 | 21 | Tối ưu nhất |
| Bỏ cột giữa | 4 | 1/3 | 269 | Mất cột sau |
| Bỏ cột đầu | NULL | 0/3 | 2.4M | Full scan! |

---

## Production Notes

1. **key_len lớn hơn mong đợi 1 byte** → cột nullable, cân nhắc thêm NOT NULL
2. **key_len nhỏ hơn mong đợi** → composite index không dùng hết, kiểm tra left-most prefix
3. **VARCHAR key_len rất lớn** (ví dụ 402 cho VARCHAR(100)) → cân nhắc prefix index nếu cần tiết kiệm
4. **ENUM rất hiệu quả** — chỉ 1 byte cho index, tốt hơn VARCHAR nhiều lần
5. **Đổi cột từ NULL → NOT NULL** giúp tiết kiệm 1 byte/row trong index VÀ MySQL optimizer hoạt động tốt hơn

---

## Câu hỏi suy ngẫm

1. Bạn có composite index `(country VARCHAR(50), city VARCHAR(50), district VARCHAR(50))` — tất cả NOT NULL, utf8mb4. Query `WHERE country = 'VN' AND city = 'HCM' AND district = 'Q1'` cho key_len bao nhiêu? Nếu key_len chỉ là 202, bạn kết luận gì?

2. Bảng `orders` có index `(user_id, status, created_at)`. Bạn muốn query `WHERE user_id = 100 AND created_at > '2024-01-01'` dùng được cả 3 cột index. Có cách nào không? (Gợi ý: thêm `status IN(...)`)

---

## Q&A từ buổi học

### Q1: key_len đại diện cho gì? key_len càng lớn thì có càng tốt không?

**key_len** = số bytes MySQL dùng từ index để filter data. Từ con số này, suy ngược ra MySQL dùng bao nhiêu cột của composite index.

**key_len lớn hơn có tốt hơn không? — TUỲ trường hợp:**

| Trường hợp | key_len lớn | Tốt/Xấu |
|---|---|---|
| Dùng nhiều cột hơn trong composite index | Lớn vì thêm cột | **Tốt** — filter chính xác hơn |
| Cùng số cột nhưng kiểu dữ liệu lớn | Lớn vì VARCHAR dài | **Xấu** — tốn bộ nhớ, không filter tốt hơn |

Ví dụ cùng lưu status:
- `ENUM('pending','shipped')` → key_len = 1 byte
- `VARCHAR(50)` → key_len = 202 bytes
- Cùng filter 1 cột, ENUM chỉ tốn 1 byte nhưng KHÔNG filter kém hơn

> **Nguyên tắc**: So sánh key_len với **key_len tối đa** của index đó. Càng gần max = dùng càng nhiều cột = càng tốt. Đừng so sánh key_len giữa 2 index khác nhau.

### Q2: Nếu trong 1 cột của index có nhiều giá trị NULL thì có ảnh hưởng gì không?

**CÓ** — MySQL B-Tree index **lưu cả NULL values** (khác Oracle không lưu NULL trong single-column index).

Ảnh hưởng khi nhiều NULL:

```
1️⃣ Storage: +1 byte per row trong index (null flag)
   → 1M rows = thêm 1MB

2️⃣ Cardinality bị ảnh hưởng
   → NULL != NULL (NULL không bằng NULL)
   → Nhiều NULL = optimizer có thể đánh giá SAI số rows match

3️⃣ Query behavior khác biệt
   → WHERE col = NULL   ❌ Sai! Luôn trả 0 rows
   → WHERE col IS NULL  ✅ Đúng! Dùng được index
   → WHERE col IS NOT NULL ✅ Dùng được index (range)

4️⃣ Index size lớn hơn
   → NULL values VẪN chiếm chỗ trong B-Tree
   → 50% rows là NULL = 50% index entries là NULL
   → Index to hơn → cache kém hơn
```

Ví dụ thực tế: Bảng users, cột `phone VARCHAR(20) NULL`, 70% users chưa điền phone:
- `WHERE phone = '0901234567'` → ref, nhanh (ít rows match)
- `WHERE phone IS NULL` → ref, nhưng quét 700K rows! (index dùng được nhưng chậm)

**Khuyến nghị**: Nếu không có lý do rõ ràng để dùng NULL, luôn đặt `NOT NULL DEFAULT ''` hoặc `NOT NULL DEFAULT 0` → tiết kiệm storage và MySQL optimize tốt hơn.
