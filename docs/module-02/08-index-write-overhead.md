# Bài 8: Index Overhead — Chi phí write khi có nhiều Index

## Mục tiêu

Hiểu rằng index **không miễn phí** — mỗi index thêm vào sẽ làm chậm INSERT/UPDATE/DELETE. Biết cách cân bằng giữa **read performance** và **write cost**.

---

## Lý thuyết

### Tại sao index làm chậm write?

Mỗi khi INSERT 1 row, MySQL phải cập nhật **tất cả index** trên bảng đó:

```
INSERT 1 row vào bảng có 5 index:

  ┌────────────────────────────────────────────────┐
  │  1. Ghi row vào Clustered Index (bắt buộc)     │
  │  2. Ghi vào Secondary Index #1                  │
  │  3. Ghi vào Secondary Index #2                  │
  │  4. Ghi vào Secondary Index #3                  │
  │  5. Ghi vào Secondary Index #4                  │
  │  6. Ghi vào Secondary Index #5                  │
  │                                                  │
  │  → 6 lần ghi B-Tree thay vì 1!                  │
  │  → Mỗi ghi có thể gây page split               │
  │  → Nhiều index = nhiều random I/O               │
  └────────────────────────────────────────────────┘
```

### Chi phí của mỗi thao tác write

```
┌────────────┬──────────────────────────────────────────────┐
│ Thao tác   │ Ảnh hưởng lên Index                         │
├────────────┼──────────────────────────────────────────────┤
│ INSERT     │ Thêm entry vào TẤT CẢ index                │
│ DELETE     │ Đánh dấu xóa trong TẤT CẢ index            │
│ UPDATE col │ Chỉ cập nhật index CHỨA cột bị thay đổi    │
└────────────┴──────────────────────────────────────────────┘

  💡 UPDATE thông minh: nếu UPDATE total_amount
  và không có index nào chứa total_amount
  → KHÔNG có index nào phải cập nhật!
```

### Change Buffer — InnoDB giảm đau cho write

```
  Khi ghi vào Secondary Index mà page CHƯA ở trong Buffer Pool:

  ┌─ Không có Change Buffer ─────────────────────┐
  │  1. Đọc page từ disk vào Buffer Pool (I/O!)  │
  │  2. Cập nhật page                              │
  │  3. Flush lại disk                             │
  └────────────────────────────────────────────────┘

  ┌─ Có Change Buffer ───────────────────────────┐
  │  1. Ghi thay đổi vào Change Buffer (memory)  │
  │  2. Merge sau khi page được đọc lên           │
  │  → Giảm random I/O đáng kể!                   │
  └────────────────────────────────────────────────┘

  ⚠️ Change Buffer CHỈ áp dụng cho Secondary Index
     (Clustered Index luôn cập nhật trực tiếp)
```

---

## Thực hành

### Bước 1: Tạo 2 bảng test

```sql
-- Bảng 1: Không có secondary index
CREATE TABLE sandbox.write_no_index (
    id INT AUTO_INCREMENT PRIMARY KEY,
    col1 VARCHAR(50),
    col2 VARCHAR(50),
    col3 INT,
    col4 INT,
    col5 DATETIME
);

-- Bảng 2: Có 5 secondary index
CREATE TABLE sandbox.write_with_index (
    id INT AUTO_INCREMENT PRIMARY KEY,
    col1 VARCHAR(50),
    col2 VARCHAR(50),
    col3 INT,
    col4 INT,
    col5 DATETIME,
    INDEX idx_col1 (col1),
    INDEX idx_col2 (col2),
    INDEX idx_col3 (col3),
    INDEX idx_col4 (col4),
    INDEX idx_col5 (col5)
);
```

### Bước 2: Benchmark INSERT 500K rows

```sql
-- INSERT vào bảng KHÔNG index
INSERT INTO sandbox.write_no_index (col1, col2, col3, col4, col5)
SELECT
    CONCAT('user_', FLOOR(RAND() * 100000)),
    CONCAT('data_', FLOOR(RAND() * 100000)),
    FLOOR(RAND() * 1000000),
    FLOOR(RAND() * 1000000),
    DATE_ADD('2023-01-01', INTERVAL FLOOR(RAND() * 730) DAY)
FROM sandbox.users
LIMIT 500000;

-- INSERT vào bảng CÓ 5 index
INSERT INTO sandbox.write_with_index (col1, col2, col3, col4, col5)
SELECT
    CONCAT('user_', FLOOR(RAND() * 100000)),
    CONCAT('data_', FLOOR(RAND() * 100000)),
    FLOOR(RAND() * 1000000),
    FLOOR(RAND() * 1000000),
    DATE_ADD('2023-01-01', INTERVAL FLOOR(RAND() * 730) DAY)
FROM sandbox.users
LIMIT 500000;
```

Kết quả:

```
┌────────────────────────────────────────────────────────┐
│  INSERT 500K rows:                                      │
│                                                         │
│  Không index:   1.244 sec                               │
│  Có 5 index:    5.122 sec                               │
│                                                         │
│  Chậm hơn: ~4.1x                                       │
│                                                         │
│  Mỗi row phải ghi vào 6 B-Tree (1 clustered + 5 sec.)  │
│  thay vì chỉ 1 B-Tree                                  │
└────────────────────────────────────────────────────────┘
```

### Bước 3: So sánh dung lượng trên disk

```sql
SELECT
    t.TABLE_NAME,
    ROUND(t.DATA_LENGTH / 1024 / 1024, 2) AS data_mb,
    ROUND(t.INDEX_LENGTH / 1024 / 1024, 2) AS index_mb,
    ROUND((t.DATA_LENGTH + t.INDEX_LENGTH) / 1024 / 1024, 2) AS total_mb
FROM information_schema.TABLES t
WHERE t.TABLE_SCHEMA = 'sandbox'
  AND t.TABLE_NAME IN ('write_no_index', 'write_with_index');
```

Kết quả:

```
┌──────────────────────────────────────────────────────┐
│  500K rows, cùng data:                                │
│                                                       │
│                    data_mb   index_mb   total_mb      │
│  Không index:      30.56     0.00       30.56 MB      │
│  Có 5 index:       30.56     72.64      103.20 MB     │
│                                                       │
│  → Data giống nhau (30.56 MB)                         │
│  → 5 index chiếm 72.64 MB = gấp 2.4x data!          │
│  → Tổng dung lượng: 103.20 vs 30.56 = gấp 3.4x      │
└──────────────────────────────────────────────────────┘
```

### Bước 4: Benchmark UPDATE

```sql
-- UPDATE cột CÓ index (col3 có idx_col3)
UPDATE sandbox.write_with_index
SET col3 = col3 + 1
WHERE id BETWEEN 1 AND 100000;

-- UPDATE cột KHÔNG có index
UPDATE sandbox.write_no_index
SET col3 = col3 + 1
WHERE id BETWEEN 1 AND 100000;
```

Kết quả:

```
┌───────────────────────────────────────────────────────┐
│  UPDATE 100K rows (SET col3 = col3 + 1):              │
│                                                       │
│  Có index trên col3:      0.483 sec                   │
│  Không index trên col3:   0.215 sec                   │
│                                                       │
│  Chậm hơn: ~2.2x                                     │
│                                                       │
│  UPDATE col3 → MySQL phải:                            │
│  - Xóa giá trị cũ khỏi idx_col3 B-Tree               │
│  - Thêm giá trị mới vào idx_col3 B-Tree              │
│  → 2 thao tác index/row                              │
└───────────────────────────────────────────────────────┘
```

### Dọn dẹp

```sql
DROP TABLE sandbox.write_no_index;
DROP TABLE sandbox.write_with_index;
```

---

## Tổng kết

```
┌──────────────────────────────────────────────────────────────┐
│         BENCHMARK TỔNG HỢP (500K rows, 5 index)             │
├──────────────────────────────────────────────────────────────┤
│                                                              │
│  Thao tác          │ Không index  │ Có 5 index  │ Overhead  │
│  ─────────────────┼──────────────┼─────────────┼────────── │
│  INSERT 500K       │ 1.244 sec    │ 5.122 sec   │ 4.1x     │
│  UPDATE 100K       │ 0.215 sec    │ 0.483 sec   │ 2.2x     │
│  Disk (data)       │ 30.56 MB     │ 30.56 MB    │ 1.0x     │
│  Disk (total)      │ 30.56 MB     │ 103.20 MB   │ 3.4x     │
│                                                              │
│  💡 KEY TAKEAWAYS:                                           │
│  1. INSERT chịu ảnh hưởng NẶNG nhất (phải ghi TẤT CẢ index)│
│  2. UPDATE nhẹ hơn (chỉ cập nhật index chứa cột thay đổi)  │
│  3. Index có thể chiếm NHIỀU HƠN cả data trên disk          │
│  4. Mỗi index thêm = thêm chi phí write + storage           │
└──────────────────────────────────────────────────────────────┘
```

### Nguyên tắc cân bằng Read vs Write

```
┌─────────────────────────────────────────────────────────────┐
│                                                              │
│  ✅ NÊN thêm index khi:                                     │
│  ├── Query SELECT chạy thường xuyên (high read frequency)   │
│  ├── Bảng lớn, full scan quá chậm                           │
│  └── Index selectivity cao (giúp lọc nhiều data)            │
│                                                              │
│  ❌ KHÔNG NÊN thêm index khi:                                │
│  ├── Bảng write-heavy (INSERT/UPDATE liên tục)               │
│  ├── Cột ít khi xuất hiện trong WHERE/ORDER BY/GROUP BY     │
│  ├── Selectivity quá thấp (VD: cột gender chỉ có M/F)      │
│  └── Đã có index khác cover được query đó                   │
│                                                              │
│  🎯 NGUYÊN TẮC VÀNG:                                        │
│  Một bảng OLTP thường không nên có quá 5-6 index.           │
│  Mỗi index phải "trả giá" bằng write performance.           │
│  → Chỉ tạo index cho query THỰC SỰ cần!                     │
│                                                              │
└─────────────────────────────────────────────────────────────┘
```

---

## Production Notes

1. **Shopee — Bulk Product Import**: Seller upload CSV 50,000 sản phẩm. Bảng `products` có 8 index → INSERT cực chậm. Giải pháp production: `ALTER TABLE DISABLE KEYS` → import → `ENABLE KEYS` (chỉ MyISAM), hoặc `DROP INDEX` → import → `CREATE INDEX` (InnoDB). Rebuild index 1 lần nhanh hơn insert từng row.

2. **Tiki — Order Write Performance**: Bảng `orders` insert hàng nghìn đơn/phút vào peak time (flash sale). Chỉ giữ 3 index cần thiết: PRIMARY, `idx_user_status_created`, `idx_payment_status`. Mỗi index bỏ đi = throughput tăng ~15-20%.

3. **Grab — Ride Tracking Logs**: Bảng `ride_events` ghi hàng triệu event/ngày (GPS location mỗi 5 giây). Gần như KHÔNG có secondary index → write cực nhanh. Query analytics chạy trên replica (slave) có thêm index riêng.

4. **Pattern phổ biến: Write on Master, Read on Replica**:
   ```
   Master (write-heavy):  Ít index → INSERT/UPDATE nhanh
   Replica (read-heavy):  Thêm index → SELECT nhanh

   → Mỗi node tối ưu cho workload riêng!
   → Đây là lý do MySQL replication quan trọng
   ```

5. **Monitoring index usage**: Query unused index để xóa bớt:
   ```sql
   SELECT * FROM sys.schema_unused_indexes
   WHERE object_schema = 'your_db';
   ```
   Index không ai dùng = chỉ tốn write cost, không mang lại read benefit.

---

## Câu hỏi suy ngẫm

### Câu 1

**Q:** Bảng `chat_messages` nhận 10,000 INSERT/giây (ứng dụng chat real-time). Hiện có 4 secondary index. Admin muốn thêm index thứ 5 để tăng tốc một query report chạy 1 lần/ngày. Bạn có đồng ý không?

**A:** **Không nên!** Bảng write-heavy (10K INSERT/s), thêm 1 index = thêm 10K ghi B-Tree/giây. Query report chạy 1 lần/ngày → benefit quá ít so với cost. Giải pháp tốt hơn: chạy report trên **replica** (slave) có thêm index riêng, hoặc dùng scheduled job export data sang bảng analytics riêng.

### Câu 2

**Q:** Tại sao UPDATE chỉ chậm ~2.2x trong khi INSERT chậm ~4.1x? (cùng bảng 5 index)

**A:** INSERT phải thêm entry vào **tất cả 5** secondary index (luôn luôn). UPDATE `col3` chỉ phải cập nhật **1 index** chứa `col3` (`idx_col3`), 4 index còn lại không bị ảnh hưởng. Nếu UPDATE tất cả 5 cột có index → overhead sẽ gần bằng INSERT.
