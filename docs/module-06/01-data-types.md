# Bài 1: Chọn Data Type đúng

## Mục tiêu

Hiểu cách chọn data type tối ưu cho InnoDB — tiết kiệm space, tăng performance, tránh các bẫy phổ biến (FLOAT cho tiền, UUID v4 làm PK).

---

## Lý thuyết & Thực hành

### 1. Tại sao Data Type quan trọng?

Mỗi row trong InnoDB nằm trong **page 16KB**. Data type nhỏ hơn → nhiều rows/page → ít I/O → nhanh hơn.

```
┌────────────────────────────────────────────────────────┐
│  1 page 16KB, mỗi row 100 bytes → ~160 rows/page      │
│  1 page 16KB, mỗi row 200 bytes → ~80 rows/page       │
│                                                         │
│  Bảng 10M rows:                                        │
│  → 100 bytes/row = 62,500 pages ≈ 1GB                  │
│  → 200 bytes/row = 125,000 pages ≈ 2GB                 │
│                                                         │
│  Buffer Pool 4GB → case 1 fit hết, case 2 phải đọc disk│
└────────────────────────────────────────────────────────┘
```

Bảng `users` hiện tại: **502MB** data, ~8.7M rows.

---

### 2. INT vs BIGINT

```
INT:    4 bytes, max = 2,147,483,647 (~2.1 tỷ)
BIGINT: 8 bytes, max = 9.2 × 10^18
```

Bảng `users` có `id INT AUTO_INCREMENT` đang ở ~8.8M → còn rất xa 2.1 tỷ → **INT đủ dùng**.

> Chỉ đổi BIGINT khi dự kiến > 2 tỷ rows (ví dụ: bảng logs, events, IoT data).

---

### 3. NULL vs NOT NULL

```sql
-- Bảng users hiện tại
`email` varchar(100) DEFAULT NULL,    -- ← nên NOT NULL
`name` varchar(50) DEFAULT NULL,      -- ← nên NOT NULL
```

**Lý do nên dùng NOT NULL:**

- Logic đúng: email, name không nên NULL
- **Performance**: NOT NULL giúp index hiệu quả hơn — key_len giảm 1 byte mỗi cột (ví dụ VARCHAR(100) utf8mb4: NULL = 403 bytes, NOT NULL = 402 bytes)
- Optimizer có thêm thông tin để tối ưu

---

### 4. DATETIME vs TIMESTAMP

| | DATETIME | TIMESTAMP |
|---|---|---|
| **Kích thước** | **5 bytes** | **4 bytes** |
| **Range** | 1000-01-01 → 9999-12-31 | 1970-01-01 → **2038-01-19** |
| **Timezone** | Lưu nguyên giá trị | Lưu UTC, convert khi đọc |
| **8.7M rows** | 43.5MB | 34.8MB (tiết kiệm 8.7MB) |

```
┌────────────────────────────────────────────────────────┐
│  Lựa chọn phổ biến trong production:                   │
│                                                         │
│  1. DATETIME — an toàn, không lo 2038, 5 bytes         │
│     → Phù hợp hầu hết cases                           │
│                                                         │
│  2. TIMESTAMP — nhỏ hơn, auto timezone convert         │
│     → Tốt nếu hệ thống multi-timezone                 │
│     → Nguy hiểm: hết hạn 2038!                        │
│                                                         │
│  3. BIGINT (epoch milliseconds) — nhiều công ty lớn    │
│     → 8 bytes nhưng tránh timezone hell hoàn toàn      │
│     → Shopee, Grab hay dùng cách này                   │
└────────────────────────────────────────────────────────┘
```

---

### 5. DECIMAL vs FLOAT — Tiền PHẢI dùng DECIMAL

```sql
SELECT 0.1 + 0.2;                                    -- → 0.3 ✅
SELECT CAST(0.1 AS FLOAT) + CAST(0.2 AS FLOAT);      -- → 0.30000000447034836 ❌
```

**FLOAT sai** vì lưu số thập phân dạng binary (0.1 trong binary = vô hạn → phải cắt → mất chính xác).

**DECIMAL** lưu dạng packed decimal → 0.1 = đúng 0.1, không mất chính xác.

#### DECIMAL(M, D) nghĩa là gì?

- **M** = tổng số chữ số (precision)
- **D** = số chữ số sau dấu thập phân (scale)

```
DECIMAL(10,2):
  → 8 chữ số trước + 2 chữ số sau dấu phẩy
  → Max: 99,999,999.99        (~100 triệu)
  → Kích thước: 5 bytes
  → Phù hợp: giá sản phẩm, đơn hàng

DECIMAL(20,2):
  → 18 chữ số trước + 2 chữ số sau
  → Max: 999,999,999,999,999,999.99  (~10^18)
  → Kích thước: 9 bytes
  → Phù hợp: tổng doanh thu, báo cáo tài chính lớn
```

MySQL lưu DECIMAL theo nhóm 9 chữ số = 4 bytes:

| Số chữ số | Bytes |
|---|---|
| 1-2 | 1 byte |
| 3-4 | 2 bytes |
| 5-6 | 3 bytes |
| 7-9 | 4 bytes |

```
┌────────────────────────────────────────────────────────┐
│  Tiền, giá, số dư → DECIMAL(10,2) hoặc DECIMAL(20,2)  │
│  KHÔNG BAO GIỜ dùng FLOAT/DOUBLE cho tiền!             │
│                                                         │
│  Cách khác: lưu INTEGER đơn vị nhỏ nhất                │
│  → 100,000 VND = lưu 100000 (INT)                      │
│  → $19.99 = lưu 1999 (cents, INT)                      │
│                                                         │
│  FLOAT/DOUBLE chỉ dùng cho:                             │
│  → Tọa độ GPS (latitude, longitude)                     │
│  → Điểm số, rating (sai 0.0001 không sao)              │
│  → Dữ liệu khoa học, thống kê                          │
└────────────────────────────────────────────────────────┘
```

---

### 6. ENUM vs VARCHAR

Bảng `orders` có `status ENUM('pending','paid','cancelled','shipped')` — 4 giá trị cố định, mỗi giá trị ~600K rows.

```
VARCHAR('pending')   = 8 bytes (7 ký tự + 1 length byte)
VARCHAR('cancelled') = 10 bytes

ENUM('pending','paid','cancelled','shipped')
= 1 byte (lưu số thứ tự: 1, 2, 3, 4)

2.4M rows × (8 bytes - 1 byte) = tiết kiệm ~17MB
```

| | ENUM | VARCHAR |
|---|---|---|
| **Kích thước** | 1-2 bytes | Tùy nội dung |
| **Giá trị cố định** | Ép đúng giá trị, không sai typo | Có thể insert sai |
| **Thêm giá trị mới** | `ALTER TABLE` (cần DDL) | Không cần thay đổi |
| **Phù hợp** | status, role, gender, priority | Giá trị thay đổi thường xuyên |

**Lưu ý ALTER ENUM:**

```sql
-- Thêm giá trị CUỐI = INSTANT (nhanh, không lock)
ALTER TABLE orders MODIFY COLUMN status
    ENUM('pending','paid','cancelled','shipped','refunded');

-- Thêm giá trị GIỮA hoặc đổi thứ tự = COPY (chậm, lock)
```

```
┌────────────────────────────────────────────────────────┐
│  Dùng ENUM khi:                                        │
│  → Giá trị ít (< 20) và ít thay đổi                   │
│  → status, role, gender, priority                      │
│                                                         │
│  Dùng VARCHAR khi:                                      │
│  → Giá trị thay đổi thường xuyên                      │
│  → Hoặc dùng TINYINT + bảng lookup                     │
│     (1 = pending, 2 = paid...) → linh hoạt nhất        │
└────────────────────────────────────────────────────────┘
```

---

### 7. UUID vs Auto Increment làm Primary Key

#### Tại sao nhiều người muốn dùng UUID?

1. Không đoán được (bảo mật) — user không biết có bao nhiêu records
2. Generate ở application, không cần hỏi DB
3. Merge data từ nhiều server không bị trùng ID
4. Microservices: mỗi service tự tạo ID

#### Benchmark: Auto Increment vs UUID

```sql
-- Bảng Auto Increment
CREATE TABLE bench_auto (
    id BIGINT NOT NULL AUTO_INCREMENT,
    name VARCHAR(50) NOT NULL,
    email VARCHAR(100) NOT NULL,
    created_at DATETIME NOT NULL,
    PRIMARY KEY (id)
);

-- Bảng UUID random
CREATE TABLE bench_uuid (
    id BINARY(16) NOT NULL,
    name VARCHAR(50) NOT NULL,
    email VARCHAR(100) NOT NULL,
    created_at DATETIME NOT NULL,
    PRIMARY KEY (id)
);
```

Kết quả INSERT 500K rows:
- Auto Increment: **996ms**
- UUID random: **1s**

Kích thước:

| | data_mb | fragmented_mb |
|---|---|---|
| bench_auto | 33.56 | 7.00 |
| bench_uuid | **37.59** | 7.00 |

UUID lớn hơn ~4MB. Nhưng vấn đề thật sự là **page split**.

#### Page Split — Vấn đề lớn nhất của UUID

```
AUTO_INCREMENT: id luôn tăng → insert luôn vào cuối B+Tree
┌────────┐ ┌────────┐ ┌────────┐ ┌────────┐
│ 1,2,3  │→│ 4,5,6  │→│ 7,8,9  │→│ 10,11  │ ← insert đây
└────────┘ └────────┘ └────────┘ └────────┘
Tuần tự, page lấp đầy ~90%+ → compact, ít lãng phí

UUID random: id ngẫu nhiên → insert vào GIỮA B+Tree
┌────────┐ ┌────────┐ ┌────────┐
│ a1,c3  │→│ b2,d4  │→│ e5,f6  │
└────────┘ └────────┘ └────────┘
     ↑
  Insert "a8" vào đây → PAGE ĐẦY → phải SPLIT!

Page cũ chỉ còn ~50% → lãng phí space
```

Ở scale triệu rows, UUID v4 gây:
- **Page fill ~50-70%** thay vì ~90%+ → tốn 30-50% disk thêm
- **Random I/O** — mỗi insert phải đọc page ngẫu nhiên từ disk
- **Secondary index phình to** — vì secondary index lưu PK value (16 bytes UUID vs 4-8 bytes INT)

#### Giải pháp: UUID v7 (time-ordered)

```
UUID v4 (random):     550e8400-e29b-41d4-a716-446655440000
                      → Hoàn toàn ngẫu nhiên → page split

UUID v7 (time-based): 01905e9c-7a7b-7e8a-b8d6-4a3e2f1c9d5e
                      ──────────────       ────────────────
                      48-bit timestamp     74-bit random
                      (millisecond)
                      → Phần đầu tăng dần → insert tuần tự!
```

MySQL 8.0 có `UUID_TO_BIN(uuid, 1)` swap timestamp bytes lên đầu (cho UUID v1):

```sql
-- UUID v1 gốc: timestamp nằm rải rác
SELECT UUID();  -- 550e8400-e29b-11d4-...

-- Swap timestamp lên đầu → sorted theo thời gian
SELECT HEX(UUID_TO_BIN(UUID(), 1));
```

> **Lưu ý**: UUID v1 + UUID_TO_BIN(,1) giải quyết được vấn đề sorted, nhưng **không thực sự random** — phần cuối chứa MAC address, có thể đoán được. UUID v7 mới thực sự vừa sorted vừa random.

#### UUID v7 — Generate từ application

MySQL chưa có built-in UUID v7. Generate từ code:

```javascript
// Node.js: npm install uuid
const { v7: uuidv7 } = require('uuid');
const id = uuidv7(); // "01905e9c-7a7b-7e8a-b8d6-4a3e2f1c9d5e"
```

```python
# Python 3.13+ có sẵn, hoặc pip install uuid7
import uuid
id = uuid.uuid7()
```

```php
// Laravel 11+
$id = Str::uuid7();
```

Lưu vào MySQL bằng `BINARY(16)`:

```sql
-- Lưu
INSERT INTO payments (id, amount)
VALUES (UUID_TO_BIN('01905e9c-7a7b-7e8a-b8d6-4a3e2f1c9d5e'), 100.00);

-- Đọc ra dạng string
SELECT BIN_TO_UUID(id) AS id, amount FROM payments;
```

#### Cách lưu UUID

```
CHAR(36):    36 bytes (có dấu gạch) — tốn space, dễ đọc
BINARY(16):  16 bytes — nhỏ nhất, nhanh nhất, khó debug
VARCHAR(36): 37 bytes — không lợi gì hơn CHAR

→ Production: BINARY(16) + BIN_TO_UUID() khi cần đọc
```

#### So sánh tổng hợp

```
                     Sorted?    Random?    InnoDB tốt?
UUID v4              ❌          ✅          ❌ (page split)
UUID v1              ❌          ❌          ❌
UUID v1 + BIN(,1)    ✅          ❌          ✅ (sorted)
UUID v7              ✅          ✅          ✅ (sorted + random)
AUTO_INCREMENT       ✅          ❌          ✅ (nhanh nhất)
```

#### Pattern phổ biến nhất trong thực tế

```
┌────────────────────────────────────────────────────────┐
│  Hệ thống đơn giản, 1 database:                       │
│  → AUTO_INCREMENT — đơn giản, nhanh nhất              │
│                                                         │
│  Cần không đoán được (API public):                     │
│  → AUTO_INCREMENT (internal PK)                        │
│    + cột uuid BINARY(16) UNIQUE (external)             │
│                                                         │
│  CREATE TABLE orders (                                  │
│      id BIGINT AUTO_INCREMENT,    ← internal PK        │
│      uuid BINARY(16) NOT NULL,    ← external ID        │
│      ...                                                │
│      PRIMARY KEY (id),                                  │
│      UNIQUE KEY (uuid)                                  │
│  );                                                     │
│  → API trả uuid, KHÔNG trả auto_inc id                │
│  → Best of both worlds!                                │
│                                                         │
│  Microservices, multi-database:                         │
│  → UUID v7 hoặc ULID (time-ordered)                   │
│                                                         │
│  ❌ TUYỆT ĐỐI TRÁNH: UUID v4 random làm PK InnoDB   │
└────────────────────────────────────────────────────────┘
```

---

## Q&A trong quá trình học

### Q1: "DECIMAL(10,2) và DECIMAL(20,2) khác gì nhau?"

- `DECIMAL(10,2)`: 8 chữ số trước + 2 sau = max 99,999,999.99 (5 bytes)
- `DECIMAL(20,2)`: 18 chữ số trước + 2 sau = max ~10^18 (9 bytes)
- Giá sản phẩm → DECIMAL(10,2). Tổng doanh thu (SUM) → DECIMAL(20,2). Crypto → DECIMAL(20,8).

### Q2: "UUID_TO_BIN(uuid, 1) giải quyết được vấn đề sinh id ngẫu nhiên nhưng vẫn tăng dần?"

Đúng về sorted — swap timestamp bytes lên đầu → INSERT tuần tự. Nhưng **không thực sự random** — phần cuối chứa MAC address, có thể đoán được. UUID v7 mới đạt cả hai: sorted + random. MySQL chưa có built-in UUID v7, cần generate từ application.

### Q3: "Dùng UUID v7 như nào?"

Generate từ application code (Node.js: `uuid.v7()`, Python: `uuid.uuid7()`, Laravel: `Str::uuid7()`), lưu vào MySQL bằng `BINARY(16)`, đọc ra bằng `BIN_TO_UUID()`.

---

## Tổng kết

| Data type | Dùng khi | Tránh khi |
|---|---|---|
| **INT** | PK < 2 tỷ rows | Dự kiến > 2 tỷ |
| **BIGINT** | PK > 2 tỷ rows, epoch timestamp | Bảng nhỏ (lãng phí 4 bytes) |
| **NOT NULL** | Hầu hết cột | Cột thực sự optional |
| **DATETIME** | Hầu hết cases | — |
| **TIMESTAMP** | Multi-timezone, tiết kiệm 1 byte | Data sau 2038 |
| **DECIMAL** | Tiền, giá, tài chính | — |
| **FLOAT/DOUBLE** | GPS, rating, khoa học | **KHÔNG BAO GIỜ cho tiền** |
| **ENUM** | Giá trị ít, ít thay đổi | Giá trị thay đổi thường xuyên |
| **AUTO_INCREMENT** | PK mặc định | Cần ID không đoán được |
| **UUID v7 BINARY(16)** | Microservices, merge data | — |
| **UUID v4** | — | **KHÔNG làm PK InnoDB** |
