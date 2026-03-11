# Bài 1: Sargable Queries, Pagination & Batch Operations

## Mục tiêu

Biết cách viết query **dùng được index** (sargable), chọn đúng chiến thuật pagination, và xử lý batch operations an toàn trong production.

---

## Lý thuyết & Thực hành

### 1. Sargable Queries

**Sargable** = **S**earch **ARG**ument **ABLE** — query có thể dùng được index.

Quy tắc: **giữ cột "sạch" ở bên trái dấu so sánh**, đẩy phép tính sang bên phải.

#### Anti-pattern 1: Bọc cột trong hàm

```sql
-- ❌ Non-sargable: YEAR() phá index
EXPLAIN SELECT * FROM orders WHERE YEAR(created_at) = 2024;
-- type=ALL, key=NULL → full scan dù có idx_created

-- ✅ Sargable: viết lại thành range
EXPLAIN SELECT * FROM orders WHERE created_at >= '2024-01-01' AND created_at < '2025-01-01';
-- type=range, key=idx_created (khi selectivity đủ cao)
```

Lưu ý: dù viết sargable, nếu range match **quá nhiều rows** (ví dụ 50% bảng) → optimizer có thể vẫn chọn full scan vì thấy rẻ hơn. Thu hẹp range (ví dụ 1 ngày thay vì 1 năm) sẽ thấy optimizer chọn index.

#### Anti-pattern 2: Phép tính trên cột

```sql
-- ❌ Non-sargable
SELECT * FROM orders WHERE total_amount + 100 > 1000;

-- ✅ Sargable: đẩy phép tính sang phải
SELECT * FROM orders WHERE total_amount > 900;
```

#### Anti-pattern 3: Implicit type conversion

```sql
-- ❌ phone là VARCHAR, truyền số → MySQL convert từng row → mất index + mất số 0 đầu
SELECT * FROM users WHERE phone = 0901234567;

-- ✅ Truyền đúng kiểu
SELECT * FROM users WHERE phone = '0901234567';
```

#### Bảng tổng hợp

| Anti-pattern | Fix |
|---|---|
| `WHERE YEAR(col) = 2024` | `WHERE col >= '2024-01-01' AND col < '2025-01-01'` |
| `WHERE col + 100 > 1000` | `WHERE col > 900` |
| `WHERE phone = 0901234567` | `WHERE phone = '0901234567'` |
| `WHERE LOWER(email) = 'a@b.com'` | Functional Index hoặc lưu sẵn lowercase |

---

### 2. Pagination

#### Offset Pagination — đơn giản nhưng chậm

```sql
-- LIMIT offset, count = bỏ qua offset rows, lấy count rows tiếp theo
SELECT * FROM orders ORDER BY id LIMIT 0, 20;       -- trang đầu: 12ms
SELECT * FROM orders ORDER BY id LIMIT 1000000, 20;  -- trang xa: 159ms
```

MySQL phải **đọc qua 1,000,000 rows rồi bỏ**, chỉ lấy 20 rows cuối. Càng trang sau càng chậm.

#### Keyset Pagination — nhanh nhất

Thay vì "bỏ qua N rows", nói "lấy rows **sau** id cuối cùng của trang trước":

```sql
-- Offset: 123ms
SELECT * FROM orders ORDER BY id LIMIT 1000000, 20;

-- Keyset: 5ms — nhanh gấp 25 lần!
SELECT * FROM orders WHERE id > 1000000 ORDER BY id LIMIT 20;
```

Keyset nhanh vì `WHERE id > 1000000` nhảy thẳng đến vị trí trong B+Tree → chỉ đọc 20 rows.

```
┌──────────────────────────────────────────────────────────┐
│  Offset: LIMIT 1000000, 20                               │
│  [đọc][đọc][đọc]...... 1,000,000 rows ......[lấy 20]   │
│   ↑ đọc hết rồi bỏ = lãng phí                          │
│                                                          │
│  Keyset: WHERE id > 1000000 LIMIT 20                     │
│  ──── nhảy thẳng đến ────→ [lấy 20]                    │
│   ↑ B+Tree seek = O(log n)                              │
└──────────────────────────────────────────────────────────┘
```

**Hạn chế**: không nhảy được đến trang bất kỳ (ví dụ trang 500) vì ID có gaps (rows bị xóa), không biết trang 500 bắt đầu từ id nào.

#### Deferred Join — cải thiện offset

```sql
-- Offset thường: scan 1M full rows → 131ms
SELECT * FROM orders ORDER BY id LIMIT 1000000, 20;

-- Deferred Join: scan 1M id (nhẹ) → rồi mới lấy 20 full rows → 108ms
SELECT o.* FROM orders o
INNER JOIN (SELECT id FROM orders ORDER BY id LIMIT 1000000, 20) AS t
ON o.id = t.id;
```

Hiệu quả hơn khi bảng có **nhiều cột hoặc cột nặng** (TEXT, BLOB, JSON).

#### So sánh 3 chiến thuật

| | Offset | Keyset | Deferred Join |
|---|---|---|---|
| Nhảy đến trang bất kỳ | Được | **Không** | Được |
| Trang xa | Chậm | **Nhanh** | Trung bình |
| Phù hợp | Admin panel | Feed, infinite scroll | Cải thiện offset |

Thực tế: Facebook, Instagram, Shopee feed dùng **keyset**. Admin panel dùng offset nhưng giới hạn số trang tối đa.

---

### 3. Subquery vs JOIN vs EXISTS

Bài toán: **Tìm users có ít nhất 1 order**.

```sql
-- Cách 1: IN — 235ms
EXPLAIN ANALYZE SELECT * FROM users WHERE id IN (SELECT user_id FROM orders);

-- Cách 2: EXISTS — 268ms
EXPLAIN ANALYZE SELECT * FROM users u
WHERE EXISTS (SELECT 1 FROM orders o WHERE o.user_id = u.id);

-- Cách 3: JOIN DISTINCT — 1s (chậm nhất!)
EXPLAIN ANALYZE SELECT DISTINCT u.* FROM users u
INNER JOIN orders o ON u.id = o.user_id;
```

IN/EXISTS dừng sớm khi tìm thấy match đầu tiên cho mỗi user. JOIN phải match **tất cả** 2.4M orders rồi mới DISTINCT → lãng phí.

```
┌──────────────────────────────────────────────────────────┐
│  Kiểm tra TỒN TẠI → dùng IN hoặc EXISTS                │
│  Cần DATA từ bảng kia → dùng JOIN                       │
└──────────────────────────────────────────────────────────┘
```

---

### 4. Batch Operations

#### Batch DELETE

```sql
-- ❌ 1 query lớn: lock 1M rows cùng lúc, block mọi thao tác
DELETE FROM orders WHERE created_at < '2023-01-01';

-- ✅ Batch: lock 10K rows mỗi lần, release, rồi tiếp
DELETE FROM orders WHERE created_at < '2023-01-01' LIMIT 10000;
-- Chạy lại cho đến khi affected rows = 0
```

```
┌──────────────────────────────────────────────────────────┐
│  1 query lớn:                                            │
│  ████████████████████████████████ lock 30 giây           │
│  → Mọi query khác bị block 30 giây                      │
│                                                          │
│  Batch 10K mỗi lần:                                     │
│  ██ gap ██ gap ██ gap ██ gap ██ gap ██                   │
│  → Mỗi batch lock ~100ms                                │
│  → Giữa các batch, query khác vẫn chạy được             │
└──────────────────────────────────────────────────────────┘
```

#### Multi-row INSERT

```sql
-- ❌ Chậm: mỗi INSERT = 1 transaction, 1 lần flush redo log
INSERT INTO orders VALUES (1, ...);
INSERT INTO orders VALUES (2, ...);

-- ✅ Nhanh gấp 10-50 lần: 1 transaction, 1 lần flush
INSERT INTO orders VALUES (1, ...), (2, ...), (3, ...);
```

---

### 5. Tránh SELECT *

```sql
-- ❌ SELECT * → buộc bookmark lookup về Clustered Index
SELECT * FROM orders WHERE user_id = 1;

-- ✅ Chỉ lấy cột cần → có thể Covering Index
SELECT user_id, status, created_at FROM orders WHERE user_id = 1;
-- Extra: Using index (Covering!) ✅
```

Lý do tránh `SELECT *`:
1. **Mất Covering Index** — buộc bookmark lookup
2. **Tốn bandwidth** — trả về cột không cần
3. **Dễ break** — schema thay đổi → code phụ thuộc thứ tự cột bị lỗi

---

## Q&A trong quá trình học

### Q1: "Tại sao viết sargable rồi mà EXPLAIN vẫn full scan?"

Vì `created_at` chỉ nằm ở vị trí thứ 3 trong composite index `idx_user_status_created(user_id, status, created_at)` → **leftmost prefix rule** không cho phép dùng. Cần tạo index riêng `idx_created(created_at)`.

Và ngay cả khi có index riêng, nếu range match quá nhiều rows (ví dụ 50% bảng) → optimizer vẫn chọn full scan vì bookmark lookup 50% bảng đắt hơn full scan.

### Q2: "InnoDB lock row chứ sao DELETE lớn lại block cả bảng?"

Đúng — InnoDB lock **từng row**, không phải table lock. Nhưng DELETE 1M rows = **1M row locks** trong cùng 1 transaction. Thêm vào đó, InnoDB đặt **gap lock** trên range → block cả INSERT rows mới trong range đó.

Hiệu ứng: không phải table lock, nhưng 1M row locks + gap locks ≈ block gần hết phần data đó.

SELECT vẫn đọc được nhờ MVCC (đọc snapshot cũ), nhưng UPDATE/INSERT trên cùng range phải chờ.

### Q3: "Multi-row INSERT nhanh hơn vì đỡ tạo connection?"

Đúng một phần — tiết kiệm network round-trip. Nhưng lý do quan trọng hơn: mỗi INSERT đơn = **1 transaction riêng** (autocommit) → flush redo log 1 lần. 1000 INSERT đơn = 1000 lần flush disk. Multi-row = 1 transaction → flush **1 lần**.

---

## Tổng kết

| Chủ đề | Key takeaway |
|---|---|
| **Sargable** | Không bọc cột trong hàm, giữ cột "sạch" bên trái |
| **Pagination** | Keyset (nhanh nhất) > Deferred Join > Offset |
| **IN/EXISTS vs JOIN** | Kiểm tra tồn tại → IN/EXISTS, cần data → JOIN |
| **Batch operations** | Chia nhỏ DELETE/UPDATE lớn, multi-row INSERT |
| **SELECT *** | Tránh — mất Covering Index, tốn bandwidth |

---

## Production Notes

1. **Sargable trong ORM**: Laravel `whereYear('created_at', 2024)` generate `YEAR(created_at) = 2024` → non-sargable! Nên dùng `whereBetween('created_at', ['2024-01-01', '2025-01-01'])`
2. **Keyset pagination**: Shopee/Tiki feed dùng keyset. User hiếm khi lật quá trang 10, nhưng bot/crawler có thể request trang 100,000 → offset sẽ kill database
3. **Batch DELETE production**: Nên thêm `SLEEP(0.1)` giữa các batch để slave kịp replicate, tránh replication lag
4. **Multi-row INSERT limit**: Đừng INSERT 1M rows trong 1 query — chia thành batch 1000-5000 rows mỗi lần. Query quá lớn tốn memory parse và có thể vượt `max_allowed_packet`
