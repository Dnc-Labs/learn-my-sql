# Bài 3: Functional Index & Descending Index — Index trên biểu thức (MySQL 8.0+)

## Mục tiêu

Hiểu tại sao dùng hàm trên cột indexed sẽ "phá" index, cách dùng Functional Index (MySQL 8.0+) để giải quyết, và Descending Index cho ORDER BY DESC.

---

## Lý thuyết

### Vấn đề: Hàm trên cột indexed phá index

Khi bạn dùng hàm trên cột trong WHERE, MySQL **không thể dùng index** trên cột đó:

```
┌──────────────────────────────────────────────────┐
│          HÀM PHÁ INDEX — TẠI SAO?               │
│                                                  │
│  B-Tree index sắp xếp theo GIÁ TRỊ GỐC:        │
│                                                  │
│  Index trên email:                               │
│  ┌───────────────────────────────┐               │
│  │ Admin@test.com                │               │
│  │ alice@gmail.com               │               │
│  │ Bob@yahoo.com                 │               │
│  │ charlie@test.com              │               │
│  └───────────────────────────────┘               │
│                                                  │
│  Query: WHERE LOWER(email) = 'admin@test.com'    │
│                                                  │
│  MySQL cần tìm LOWER(email), nhưng index lưu    │
│  email GỐC → không biết 'Admin@test.com' sau    │
│  LOWER thành gì → phải QUÉT TOÀN BỘ!            │
└──────────────────────────────────────────────────┘
```

### Các anti-pattern phổ biến

```sql
-- ❌ Tất cả đều PHÁ INDEX:

WHERE LOWER(email) = 'admin@test.com'
-- Index trên email không dùng được

WHERE YEAR(created_at) = 2024
-- Index trên created_at không dùng được

WHERE DATE(created_at) = '2024-01-15'
-- Index trên created_at không dùng được

WHERE amount * 1.1 > 1000
-- Index trên amount không dùng được

WHERE CONCAT(first_name, ' ', last_name) = 'Nguyen Van A'
-- Index trên first_name, last_name không dùng được
```

### Giải pháp 1: Viết lại query (trước MySQL 8.0)

```sql
-- ✅ Sargable — dùng được index:

WHERE email = 'admin@test.com'
-- Nếu cần case-insensitive: set collation utf8mb4_general_ci

WHERE created_at >= '2024-01-01' AND created_at < '2025-01-01'
-- Thay vì YEAR(created_at) = 2024

WHERE created_at >= '2024-01-15' AND created_at < '2024-01-16'
-- Thay vì DATE(created_at) = '2024-01-15'

WHERE amount > 1000 / 1.1
-- Chuyển phép tính sang bên phải

WHERE first_name = 'Nguyen' AND last_name = 'Van A'
-- Tách ra từng cột
```

### Giải pháp 2: Functional Index (MySQL 8.0+)

Nếu **không thể viết lại query** (ví dụ ORM tự generate, hoặc logic phức tạp), MySQL 8.0 cho phép tạo index trên **biểu thức**:

```sql
-- Tạo index trên kết quả của LOWER(email)
ALTER TABLE users ADD INDEX idx_lower_email ((LOWER(email)));

-- Giờ query này SẼ DÙNG INDEX:
SELECT * FROM users WHERE LOWER(email) = 'admin@test.com';
```

> **Lưu ý cú pháp:** Expression phải bọc trong **2 lớp ngoặc** `(( ))` — lớp ngoài cho ALTER TABLE, lớp trong cho expression.

---

## Thực hành

### Bước 1: Test index bị phá bởi LOWER()

```sql
-- Bảng users đã có index trên email (idx_email)
-- Thử EXPLAIN với LOWER:
EXPLAIN SELECT * FROM users WHERE LOWER(email) = 'user500000@example.com';
-- → type: ALL hoặc index (full scan), key: NULL
-- → Index trên email KHÔNG được dùng!

-- So sánh:
EXPLAIN SELECT * FROM users WHERE email = 'user500000@example.com';
-- → type: ref, key: idx_email
-- → Dùng index bình thường
```

### Bước 2: Tạo Functional Index

```sql
ALTER TABLE users ADD INDEX idx_lower_email ((LOWER(email)));

-- EXPLAIN lại:
EXPLAIN SELECT * FROM users WHERE LOWER(email) = 'user500000@example.com';
-- → type: ref, key: idx_lower_email
-- → Dùng functional index!
```

### Bước 3: Functional Index cho YEAR()

```sql
-- Trên bảng orders, thường query theo năm:
EXPLAIN SELECT * FROM orders WHERE YEAR(created_at) = 2024;
-- → type: ALL (full scan, không dùng index)

-- Tạo functional index:
ALTER TABLE orders ADD INDEX idx_year_created ((YEAR(created_at)));

-- EXPLAIN lại:
EXPLAIN SELECT * FROM orders WHERE YEAR(created_at) = 2024;
-- → type: ref, dùng idx_year_created
```

### Bước 4: Functional Index cho JSON

```sql
-- Tạo bảng test
CREATE TABLE products_test (
    id INT AUTO_INCREMENT PRIMARY KEY,
    name VARCHAR(200),
    attributes JSON
);

-- Insert data
INSERT INTO products_test (name, attributes) VALUES
('iPhone 15', '{"brand": "Apple", "price": 25000000}'),
('Galaxy S24', '{"brand": "Samsung", "price": 22000000}'),
('Pixel 8', '{"brand": "Google", "price": 18000000}');

-- Tạo functional index trên JSON field
ALTER TABLE products_test ADD INDEX idx_brand
    ((CAST(attributes->>'$.brand' AS CHAR(50))));

-- Query dùng index:
EXPLAIN SELECT * FROM products_test
WHERE CAST(attributes->>'$.brand' AS CHAR(50)) = 'Apple';
-- → Dùng idx_brand
```

### Bước 5: Descending Index (MySQL 8.0+)

Trước MySQL 8.0, index luôn **ascending**. Khi query `ORDER BY created_at DESC`, MySQL phải đọc index **ngược** (backward scan) — chậm hơn forward scan.

```sql
-- Tạo descending index
ALTER TABLE orders ADD INDEX idx_created_desc (created_at DESC);

-- Query ORDER BY DESC giờ dùng forward scan:
EXPLAIN SELECT * FROM orders ORDER BY created_at DESC LIMIT 10;
-- → Using index, không cần filesort

-- Hữu ích nhất với COMPOSITE INDEX có mix ASC/DESC:
-- Ví dụ: ORDER BY user_id ASC, created_at DESC
ALTER TABLE orders ADD INDEX idx_user_created_desc (user_id ASC, created_at DESC);

SELECT * FROM orders
WHERE user_id = 100
ORDER BY created_at DESC
LIMIT 10;
-- → Dùng index hoàn hảo, không filesort
```

### Bước 6: Clean up (tuỳ chọn)

```sql
-- Xoá các index test nếu muốn
ALTER TABLE users DROP INDEX idx_lower_email;
ALTER TABLE orders DROP INDEX idx_year_created;
ALTER TABLE orders DROP INDEX idx_created_desc;
ALTER TABLE orders DROP INDEX idx_user_created_desc;
DROP TABLE IF EXISTS products_test;
```

---

## So sánh các cách xử lý "hàm phá index"

| Cách | Ưu điểm | Nhược điểm |
|---|---|---|
| Viết lại query (sargable) | Không cần thêm index, tốt nhất | Không phải lúc nào cũng được |
| Functional Index | Không cần đổi query | Tốn storage, chỉ MySQL 8.0+ |
| Generated Column + Index | Linh hoạt, nhìn rõ cột mới | Thay đổi schema, xem thêm Bài 5 |

---

## Kết luận

### Production Notes

1. **Ưu tiên viết lại query** cho sargable trước khi tạo functional index — đơn giản hơn và không tốn storage
2. **Functional Index tốn storage** — MySQL phải lưu giá trị expression trong index, tương tự secondary index
3. **Expression trong query phải CHÍNH XÁC** như expression trong index: `LOWER(email)` trong index → query phải dùng đúng `LOWER(email)`, không phải `LCASE(email)`
4. **Descending Index** đặc biệt quan trọng cho composite index có mix ASC/DESC — trước MySQL 8.0 phải scan ngược rất chậm
5. **Không lạm dụng**: mỗi functional index là thêm overhead cho INSERT/UPDATE. Chỉ tạo khi query pattern thật sự cần

---

## Câu hỏi suy ngẫm

1. Trong app của bạn, ORM (Sequelize, TypeORM, Prisma...) tự generate query `WHERE LOWER(email) = ?`. Bạn không thể đổi query. Bạn sẽ dùng Functional Index hay cách nào khác?

2. Bảng `orders` có composite index `(user_id, status, created_at)`. Query `WHERE user_id = 1 ORDER BY created_at DESC` sẽ cần filesort không? Làm sao tối ưu bằng Descending Index?
