# Bài 3: COUNT Optimization

## Mục tiêu

Hiểu cách InnoDB thực hiện COUNT, phân biệt các chiến thuật đếm (exact, approximate, summary table, cache), và chọn đúng chiến thuật cho từng use case trong production.

---

## Lý thuyết & Thực hành

### 1. COUNT(*) vs COUNT(column) vs COUNT(1)

```sql
SELECT COUNT(*) FROM orders;  -- 228ms → 2,397,726
SELECT COUNT(id) FROM orders; -- 195ms → 2,397,726
SELECT COUNT(1) FROM orders;  -- 171ms → 2,397,726
```

Thời gian khác nhau chút do **buffer pool caching** (query sau nhanh hơn vì data đã trong memory). Thực tế cả 3 đều **giống nhau** về execution plan.

**Sự khác biệt duy nhất:**

```
┌───────────────────────────────────────────────────────────┐
│  COUNT(*)      — đếm TẤT CẢ rows, kể cả row có NULL     │
│  COUNT(1)      — giống COUNT(*), 1 là hằng số ≠ NULL     │
│  COUNT(id)     — đếm rows có id NOT NULL                  │
│                  (id là PK nên không bao giờ NULL          │
│                   → kết quả giống COUNT(*))               │
│  COUNT(column) — đếm rows có column đó NOT NULL           │
│                  → có thể KHÁC COUNT(*) nếu column có NULL│
└───────────────────────────────────────────────────────────┘
```

**Quy tắc đơn giản**: dùng `COUNT(*)` khi đếm tổng rows. Cả 3 cách đều tương đương về performance.

---

### 2. InnoDB phải SCAN để đếm

#### COUNT không WHERE — MySQL 8.0 tối ưu sẵn

```sql
EXPLAIN ANALYZE SELECT COUNT(*) FROM orders;
-- → Count rows in orders  (actual time=157..157 rows=1 loops=1)
```

MySQL 8.0.37+ có **parallel count optimization** — engine đếm trực tiếp mà không scan từng row.

#### COUNT có WHERE — phải scan thật

```sql
EXPLAIN ANALYZE SELECT COUNT(*) FROM orders WHERE status = 'paid';
-- → Covering index skip scan: scan 599,419 rows → 161ms

EXPLAIN ANALYZE SELECT COUNT(*) FROM orders
WHERE created_at >= '2024-01-01' AND created_at < '2025-01-01';
-- → Covering index range scan: scan 1.2M rows → 337ms
```

**Càng nhiều rows match, càng chậm.** Đây là vấn đề cốt lõi:

```
┌────────────────────────────────────────────────────────┐
│  InnoDB KHÔNG lưu sẵn COUNT                            │
│  → Mỗi lần COUNT(*) WHERE ... phải SCAN thật          │
│  → 2.4M rows ≈ 200ms, tưởng nhanh nhưng...            │
│                                                         │
│  Production: 100 users cùng mở trang "Đơn hàng"       │
│  → 100 × COUNT query → tốn CPU + I/O                   │
│  → Bảng 50M rows → mỗi COUNT mất 2-3 giây!            │
└────────────────────────────────────────────────────────┘
```

---

### 3. Hai bài toán COUNT khác nhau

```
┌──────────────────────────────────────────────────────┐
│  Bài toán 1: COUNT(*) toàn bộ bảng (không WHERE)    │
│  → MySQL 8.0 tối ưu sẵn (Count rows) → 157ms       │
│  → Approximate count giải quyết tốt                  │
│                                                       │
│  Bài toán 2: COUNT(*) có WHERE                       │
│  → Phải scan rows thật → 161ms-337ms                 │
│  → Approximate count KHÔNG giúp được!                │
│  → Cần chiến thuật khác                              │
└──────────────────────────────────────────────────────┘
```

---

### 4. Chiến thuật 1: Approximate Count (cho bài toán 1)

```sql
-- Gần 0ms — chỉ đọc metadata, không scan bảng
SELECT TABLE_ROWS
FROM information_schema.TABLES
WHERE TABLE_SCHEMA = 'sandbox' AND TABLE_NAME = 'orders';
-- → 2,399,169 (sai lệch ~0.06% so với chính xác 2,397,726)
```

**Khi nào dùng:**

```
✅ Hiển thị "Khoảng 2.4 triệu đơn hàng" trên UI
✅ Dashboard thống kê tổng quan
✅ Kiểm tra nhanh bảng có bao nhiêu rows

❌ Phân trang: "Trang 1/119,886" — cần chính xác
❌ Business logic phụ thuộc con số đúng
```

---

### 5. Chiến thuật 2: Index phù hợp (cho bài toán 2)

```sql
-- Trước: skip scan trên composite index → 168ms
EXPLAIN ANALYZE SELECT COUNT(*) FROM orders WHERE status = 'paid';
-- → Covering index skip scan on idx_user_status_created → 599,419 rows

-- Sau: thêm index riêng cho status → 112ms
ALTER TABLE orders ADD INDEX idx_status(status);
EXPLAIN ANALYZE SELECT COUNT(*) FROM orders WHERE status = 'paid';
-- → Covering index lookup on idx_status → 599,419 rows
```

Nhanh hơn ~33%, nhưng vẫn phải scan **599,419 rows**. Với bảng 50M rows thì vẫn chậm.

---

### 6. Chiến thuật 3: Summary Table (Counter Cache)

Ý tưởng: **đếm trước, lưu kết quả**, query chỉ đọc con số sẵn có.

#### Tạo summary table

```sql
CREATE TABLE order_counts (
    status ENUM('pending','paid','cancelled','shipped') NOT NULL,
    cnt INT UNSIGNED NOT NULL DEFAULT 0,
    PRIMARY KEY (status)
);

-- Điền data ban đầu
INSERT INTO order_counts (status, cnt)
SELECT status, COUNT(*) FROM orders GROUP BY status;
```

#### So sánh performance

```sql
-- Cách cũ: scan 599K rows → 109ms
SELECT COUNT(*) FROM orders WHERE status = 'paid';

-- Cách mới: đọc 1 row → 2ms (nhanh hơn 55 lần!)
SELECT cnt FROM order_counts WHERE status = 'paid';
```

#### Giữ summary table đồng bộ — 3 cách

**Cách A: Trigger tự động**

```sql
-- Khi INSERT order mới → tăng count
DELIMITER //
CREATE TRIGGER trg_orders_insert AFTER INSERT ON orders
FOR EACH ROW
BEGIN
    INSERT INTO order_counts (status, cnt) VALUES (NEW.status, 1)
    ON DUPLICATE KEY UPDATE cnt = cnt + 1;
END //

-- Khi DELETE order → giảm count
CREATE TRIGGER trg_orders_delete AFTER DELETE ON orders
FOR EACH ROW
BEGIN
    UPDATE order_counts SET cnt = cnt - 1 WHERE status = OLD.status;
END //

-- Khi UPDATE status → giảm cũ, tăng mới
CREATE TRIGGER trg_orders_update AFTER UPDATE ON orders
FOR EACH ROW
BEGIN
    IF OLD.status != NEW.status THEN
        UPDATE order_counts SET cnt = cnt - 1 WHERE status = OLD.status;
        UPDATE order_counts SET cnt = cnt + 1 WHERE status = NEW.status;
    END IF;
END //
DELIMITER ;
```

**Cách B: Application-level update**

```sql
-- Trong code application, khi tạo order:
BEGIN;
    INSERT INTO orders (...) VALUES (...);
    UPDATE order_counts SET cnt = cnt + 1 WHERE status = 'paid';
COMMIT;
```

**Cách C: Periodic refresh**

```sql
-- Cron job chạy mỗi 5 phút
REPLACE INTO order_counts (status, cnt)
SELECT status, COUNT(*) FROM orders GROUP BY status;
```

#### So sánh 3 cách maintain

| | Trigger | Application-level | Periodic refresh |
|---|---|---|---|
| **Độ chính xác** | Real-time | Real-time | Trễ 5-10 phút |
| **Performance write** | Chậm hơn (trigger overhead) | Chậm hơn chút (thêm 1 UPDATE) | Không ảnh hưởng |
| **Complexity** | Logic ẩn trong DB | Phải sửa mọi nơi INSERT/UPDATE/DELETE | Đơn giản nhất |
| **Lock contention** | Cao (nhiều write cùng UPDATE 1 row) | Cao | Không có |
| **Phù hợp** | Bảng ít write | App có tầng service rõ ràng | Dashboard, báo cáo |

---

### 7. Chiến thuật 4: Cache (Redis pattern)

Phổ biến nhất trong production — hầu hết các công ty đều dùng cách này.

```
┌─────────────────────────────────────────────────────────┐
│  Flow khi user request "Có bao nhiêu đơn paid?"        │
│                                                          │
│  App ──→ Redis có key "orders:paid:count" không?        │
│           │                                              │
│           ├── CÓ → trả về luôn (< 1ms) ✅              │
│           │                                              │
│           └── KHÔNG → query MySQL COUNT(*)               │
│                        → lưu vào Redis (TTL 5 phút)     │
│                        → trả về                          │
│                                                          │
│  Khi INSERT/UPDATE order:                                │
│  App ──→ Xóa key Redis (invalidate cache)               │
│          hoặc INCR/DECR key Redis                        │
└─────────────────────────────────────────────────────────┘
```

```python
# Pseudocode
def get_order_count(status):
    key = f"orders:{status}:count"

    # 1. Check cache
    count = redis.get(key)
    if count:
        return int(count)

    # 2. Cache miss → query DB
    count = db.query(f"SELECT COUNT(*) FROM orders WHERE status = '{status}'")

    # 3. Lưu cache, hết hạn sau 5 phút
    redis.setex(key, 300, count)
    return count

def create_order(order):
    db.insert(order)
    redis.delete(f"orders:{order.status}:count")  # invalidate
```

---

## Tổng kết

### Chọn chiến thuật theo use case

```
┌──────────────────────────────────────────────────────────────┐
│                                                               │
│  COUNT(*) không WHERE (toàn bộ bảng):                        │
│  ├── MySQL 8.0+ tối ưu sẵn (~157ms)                         │
│  ├── Approximate: information_schema.TABLE_ROWS (~0ms)       │
│  └── Chấp nhận được cho hầu hết cases                       │
│                                                               │
│  COUNT(*) có WHERE:                                           │
│  ├── Index phù hợp: giảm rows scan (168ms → 112ms)          │
│  ├── Summary table: đếm trước, query 1 row (~2ms)           │
│  │   ├── Trigger: real-time, nhưng overhead write            │
│  │   ├── Application-level: real-time, phải sửa code        │
│  │   └── Periodic refresh: trễ vài phút, đơn giản nhất      │
│  └── Cache (Redis): phổ biến nhất production (< 1ms)        │
│                                                               │
│  Không cần chính xác?                                         │
│  └── Approximate count + làm tròn                            │
│      "Khoảng 2.4 triệu đơn hàng"                            │
│                                                               │
└──────────────────────────────────────────────────────────────┘
```

### Thực tế các công ty Việt Nam

```
┌──────────────────────────────────────────────────────────┐
│  Shopee/Tiki — "1,234 sản phẩm":                        │
│  → Periodic refresh + Redis cache                        │
│  → User không cần biết chính xác 1,234 hay 1,237        │
│                                                           │
│  MoMo/VNPay — "Số giao dịch hôm nay: 50,123":          │
│  → Application-level counter trong Redis                 │
│  → Cần real-time cho dashboard nội bộ                    │
│                                                           │
│  Grab — "Đã hoàn thành 5 triệu chuyến":                │
│  → Approximate count + làm tròn                          │
│  → Chỉ cần con số marketing, không cần chính xác        │
└──────────────────────────────────────────────────────────┘
```
