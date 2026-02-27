# Bài 5: JSON Column + Generated Column + Index — Index cho dữ liệu linh hoạt

## Mục tiêu

Hiểu cách lưu và query dữ liệu JSON trong MySQL, tạo Generated Column để trích xuất field từ JSON, rồi đánh index lên generated column để query nhanh. Đây là giải pháp thay thế cho EAV pattern.

---

## Lý thuyết

### Bài toán: Product attributes linh hoạt

Trên Shopee/Tiki, mỗi loại sản phẩm có **attributes khác nhau**:

```
┌─────────────────────────────────────────────────────┐
│  Điện thoại: brand, ram, storage, screen_size       │
│  Áo thun:    brand, size, color, material           │
│  Laptop:     brand, ram, cpu, gpu, screen_size      │
│                                                     │
│  → Không thể tạo cột riêng cho MỖI attribute       │
│  → Cần cách lưu LINH HOẠT                          │
└─────────────────────────────────────────────────────┘
```

### Cách cũ: EAV Pattern (Entity-Attribute-Value) — TỆ

```sql
-- Anti-pattern: bảng EAV
CREATE TABLE product_attributes (
    product_id INT,
    attribute_name VARCHAR(100),  -- 'brand', 'ram', 'color'
    attribute_value VARCHAR(255), -- 'Apple', '8GB', 'Red'
    INDEX(product_id, attribute_name)
);

-- Query: tìm sản phẩm brand = 'Apple' AND ram = '8GB'
SELECT pa1.product_id
FROM product_attributes pa1
JOIN product_attributes pa2 ON pa1.product_id = pa2.product_id
WHERE pa1.attribute_name = 'brand' AND pa1.attribute_value = 'Apple'
  AND pa2.attribute_name = 'ram' AND pa2.attribute_value = '8GB';

-- → Self-JOIN phức tạp, chậm, khó maintain
```

### Cách mới: JSON Column + Generated Column + Index

```
┌──────────────────────────────────────────────────────┐
│              JSON + GENERATED COLUMN                 │
│                                                      │
│  Bước 1: Lưu attributes trong cột JSON              │
│  ┌────────────────────────────────────────────┐      │
│  │ id │ name     │ attributes (JSON)          │      │
│  ├────┼──────────┼────────────────────────────┤      │
│  │ 1  │ iPhone   │ {"brand":"Apple","ram":8}  │      │
│  │ 2  │ Galaxy   │ {"brand":"Samsung","ram":12}│     │
│  └────┴──────────┴────────────────────────────┘      │
│                                                      │
│  Bước 2: Tạo generated column trích xuất field       │
│  brand VARCHAR(100) AS (attributes->>'$.brand')      │
│                                                      │
│  Bước 3: Đánh index trên generated column            │
│  INDEX idx_brand (brand)                             │
│                                                      │
│  → Query WHERE brand = 'Apple' dùng index bình thường│
└──────────────────────────────────────────────────────┘
```

### Generated Column: VIRTUAL vs STORED

| | VIRTUAL | STORED |
|---|---|---|
| **Lưu trữ** | KHÔNG lưu trên disk, tính khi đọc | Lưu trên disk, tính khi write |
| **Storage** | 0 byte | Tốn thêm storage |
| **Index** | CÓ THỂ index (MySQL 8.0 InnoDB) | CÓ THỂ index |
| **Performance đọc** | Phải tính mỗi lần SELECT | Đọc trực tiếp, nhanh hơn |
| **Performance ghi** | Nhanh hơn (không lưu) | Chậm hơn (phải tính + lưu) |
| **Khi nào dùng** | Cột ít SELECT trực tiếp, chủ yếu dùng cho index | Cột hay SELECT, hoặc biểu thức phức tạp |

---

## Thực hành

### Bước 1: Tạo bảng products với JSON column

```sql
CREATE TABLE products (
    id INT AUTO_INCREMENT PRIMARY KEY,
    name VARCHAR(200) NOT NULL,
    category VARCHAR(50) NOT NULL,
    price DECIMAL(12,2) NOT NULL,
    attributes JSON NOT NULL,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;
```

### Bước 2: Insert data mẫu

```sql
-- Insert sản phẩm điện thoại
INSERT INTO products (name, category, price, attributes) VALUES
('iPhone 15 Pro', 'phone', 28990000, '{"brand": "Apple", "ram": 8, "storage": 256, "screen": 6.1, "color": "Natural Titanium"}'),
('iPhone 15', 'phone', 22990000, '{"brand": "Apple", "ram": 6, "storage": 128, "screen": 6.1, "color": "Blue"}'),
('Galaxy S24 Ultra', 'phone', 31990000, '{"brand": "Samsung", "ram": 12, "storage": 256, "screen": 6.8, "color": "Titanium Gray"}'),
('Galaxy A54', 'phone', 9990000, '{"brand": "Samsung", "ram": 8, "storage": 128, "screen": 6.4, "color": "Awesome Lime"}'),
('Pixel 8 Pro', 'phone', 23990000, '{"brand": "Google", "ram": 12, "storage": 128, "screen": 6.7, "color": "Bay"}'),
('Xiaomi 14', 'phone', 18990000, '{"brand": "Xiaomi", "ram": 12, "storage": 256, "screen": 6.36, "color": "Black"}');

-- Insert sản phẩm laptop
INSERT INTO products (name, category, price, attributes) VALUES
('MacBook Pro 14', 'laptop', 49990000, '{"brand": "Apple", "ram": 18, "cpu": "M3 Pro", "storage": 512, "screen": 14.2}'),
('ThinkPad X1 Carbon', 'laptop', 35990000, '{"brand": "Lenovo", "ram": 16, "cpu": "i7-1365U", "storage": 512, "screen": 14}'),
('XPS 15', 'laptop', 42990000, '{"brand": "Dell", "ram": 32, "cpu": "i9-13900H", "storage": 1024, "screen": 15.6}');

-- Insert sản phẩm áo
INSERT INTO products (name, category, price, attributes) VALUES
('Áo thun nam basic', 'clothing', 199000, '{"brand": "Uniqlo", "size": "L", "color": "White", "material": "Cotton"}'),
('Áo polo nam', 'clothing', 399000, '{"brand": "Lacoste", "size": "M", "color": "Navy", "material": "Pique Cotton"}');
```

### Bước 3: Query JSON trực tiếp (KHÔNG có index)

```sql
-- Cú pháp truy cập JSON trong MySQL:
-- attributes->'$.brand'      → trả về JSON value: "Apple" (có quotes)
-- attributes->>'$.brand'     → trả về text value: Apple (không quotes)
-- JSON_EXTRACT(attributes, '$.brand') → giống ->

-- Tìm sản phẩm Apple:
SELECT id, name, price, attributes->>'$.brand' AS brand
FROM products
WHERE attributes->>'$.brand' = 'Apple';

-- Tìm điện thoại có RAM >= 8GB:
SELECT id, name, price,
    attributes->>'$.brand' AS brand,
    CAST(attributes->>'$.ram' AS UNSIGNED) AS ram
FROM products
WHERE category = 'phone'
    AND CAST(attributes->>'$.ram' AS UNSIGNED) >= 8;

-- EXPLAIN — không có index trên JSON field:
EXPLAIN SELECT * FROM products WHERE attributes->>'$.brand' = 'Apple';
-- → type: ALL (full scan)
```

### Bước 4: Tạo Generated Column + Index

```sql
-- Thêm generated column trích xuất brand từ JSON
ALTER TABLE products
ADD COLUMN brand VARCHAR(100)
    GENERATED ALWAYS AS (attributes->>'$.brand') STORED;

-- Thêm generated column trích xuất ram
ALTER TABLE products
ADD COLUMN ram INT
    GENERATED ALWAYS AS (CAST(attributes->>'$.ram' AS UNSIGNED)) VIRTUAL;

-- Đánh index
ALTER TABLE products ADD INDEX idx_brand (brand);
ALTER TABLE products ADD INDEX idx_category_brand (category, brand);

-- Xem kết quả
SELECT id, name, brand, ram FROM products;
```

### Bước 5: Query dùng generated column (CÓ index)

```sql
-- Query dùng generated column — DÙng index!
EXPLAIN SELECT * FROM products WHERE brand = 'Apple';
-- → type: ref, key: idx_brand

-- Composite query:
EXPLAIN SELECT * FROM products WHERE category = 'phone' AND brand = 'Samsung';
-- → type: ref, key: idx_category_brand

-- Vẫn có thể truy cập JSON trực tiếp cho field không index:
SELECT id, name, brand, ram,
    attributes->>'$.color' AS color,
    attributes->>'$.storage' AS storage
FROM products
WHERE brand = 'Apple' AND category = 'phone';
```

### Bước 6: Generate 50K rows để test performance (tuỳ chọn)

```sql
DELIMITER //
CREATE PROCEDURE generate_products()
BEGIN
    DECLARE i INT DEFAULT 0;
    DECLARE p_brand VARCHAR(50);
    DECLARE p_ram INT;
    DECLARE p_storage INT;
    DECLARE p_category VARCHAR(50);

    WHILE i < 50000 DO
        SET p_brand = ELT(FLOOR(1 + RAND() * 6), 'Apple', 'Samsung', 'Xiaomi', 'Google', 'Oppo', 'Vivo');
        SET p_ram = ELT(FLOOR(1 + RAND() * 4), 4, 6, 8, 12);
        SET p_storage = ELT(FLOOR(1 + RAND() * 4), 64, 128, 256, 512);
        SET p_category = ELT(FLOOR(1 + RAND() * 3), 'phone', 'laptop', 'tablet');

        INSERT INTO products (name, category, price, attributes) VALUES (
            CONCAT(p_brand, ' ', ELT(FLOOR(1 + RAND() * 3), 'Pro', 'Ultra', 'Lite'), ' ', i),
            p_category,
            FLOOR(5000000 + RAND() * 45000000),
            JSON_OBJECT(
                'brand', p_brand,
                'ram', p_ram,
                'storage', p_storage,
                'screen', ROUND(5.5 + RAND() * 2, 1),
                'color', ELT(FLOOR(1 + RAND() * 5), 'Black', 'White', 'Blue', 'Red', 'Silver')
            )
        );

        SET i = i + 1;
    END WHILE;
END //
DELIMITER ;

CALL generate_products();
SELECT COUNT(*) FROM products;
-- → 50011 (50K + 11 rows từ bước 2)
```

### Bước 7: So sánh performance

```sql
-- Query KHÔNG dùng generated column (full scan):
EXPLAIN SELECT * FROM products
WHERE attributes->>'$.brand' = 'Apple' AND category = 'phone';
-- → type: ALL

-- Query DÙNG generated column (index):
EXPLAIN SELECT * FROM products
WHERE brand = 'Apple' AND category = 'phone';
-- → type: ref, key: idx_category_brand
```

---

## So sánh: JSON query vs Generated Column vs Functional Index

| Phương pháp | Cú pháp | Index | Khi nào dùng |
|---|---|---|---|
| JSON trực tiếp | `attributes->>'$.brand' = 'Apple'` | Không | Query hiếm, bảng nhỏ |
| Generated Column | `brand = 'Apple'` | B-Tree | Query thường xuyên, cần index |
| Functional Index | `CAST(attributes->>'$.brand' AS CHAR(50)) = 'Apple'` | Functional | Không muốn thêm cột mới |

---

## EAV vs JSON — So sánh chi tiết

```
┌──────────────┬─────────────────────┬─────────────────────┐
│              │ EAV Pattern         │ JSON Column         │
├──────────────┼─────────────────────┼─────────────────────┤
│ Schema       │ 3 cột cố định      │ 1 cột JSON linh hoạt│
│ Query đơn    │ Đơn giản            │ Đơn giản            │
│ Query phức   │ Self-JOIN (rất chậm)│ Một WHERE clause    │
│ Index        │ Composite trên 3 cột│ Generated column    │
│ Validation   │ Không (mọi thứ text)│ JSON schema (app)   │
│ Storage      │ Nhiều rows per item │ 1 row per item      │
│ Khi nào dùng │ Legacy, tránh nếu có│ MySQL 5.7+, khuyến │
│              │ thể                 │ khích dùng          │
└──────────────┴─────────────────────┴─────────────────────┘
```

---

## Kết luận

### Production Notes

1. **JSON column KHÔNG thay thế cột thường** — chỉ dùng cho data thật sự linh hoạt (attributes, settings, metadata). Đừng lưu `user_id`, `email` trong JSON
2. **Generated Column STORED vs VIRTUAL**: dùng STORED khi cần index + hay SELECT. Dùng VIRTUAL khi chỉ cần computed value khi đọc
3. **Không index quá nhiều JSON field** — mỗi generated column + index = thêm overhead cho write. Chỉ index field hay query nhất
4. **JSON size limit**: MySQL JSON column tối đa **1GB**, nhưng JSON lớn sẽ chậm. Giữ JSON nhỏ gọn
5. **Validate JSON ở application layer** — MySQL chỉ check valid JSON syntax, không check schema (thiếu field, sai type...)
6. **MySQL 8.0 hỗ trợ JSON_TABLE()** — chuyển JSON array thành rows để JOIN, rất mạnh cho reporting

### Khi nào dùng JSON column?

| Dùng JSON | Không dùng JSON |
|---|---|
| Attributes thay đổi theo category | Cột cố định cho mọi row |
| Settings/preferences | Foreign key relationships |
| Metadata, tags, labels | Cột cần JOIN thường xuyên |
| Schema-less data (API responses) | Cột cần unique constraint |
| Prototype/MVP (chưa biết schema) | Dữ liệu quan trọng (tiền, ID) |

---

## Câu hỏi suy ngẫm

1. Shopee có hàng triệu sản phẩm, mỗi category có attributes khác nhau. Bạn sẽ dùng JSON column hay tạo bảng riêng cho mỗi category (`phone_attributes`, `clothing_attributes`, ...)? Trade-off là gì?

2. Nếu bạn cần tìm kiếm "tất cả sản phẩm có RAM >= 8GB", JSON column có phù hợp không? Nếu query này rất thường xuyên, bạn sẽ tối ưu thế nào?
