# Bài 4: Selectivity & Cardinality

## Mục tiêu

Hiểu Cardinality và Selectivity — hai khái niệm giúp đánh giá index có hiệu quả hay không, và cách MySQL optimizer quyết định dùng hay bỏ index.

---

## Lý thuyết

### Cardinality là gì?

**Cardinality** = số lượng giá trị **distinct (không trùng)** trong một cột.

```
Ví dụ bảng orders (2.4M rows):

┌─────────────┬──────────────┬───────────────┐
│ Cột         │ Distinct     │ Cardinality   │
├─────────────┼──────────────┼───────────────┤
│ id (PK)     │ 2,397,726    │ Rất cao       │
│ user_id     │ 10,000       │ Cao           │
│ created_at  │ 730          │ Trung bình    │
│ status      │ 4            │ Rất thấp      │
└─────────────┴──────────────┴───────────────┘
```

### Selectivity là gì?

**Selectivity** = Cardinality / Total Rows — tỷ lệ giá trị unique.

```
Selectivity = Distinct Values / Total Rows

┌─────────────┬──────────────┬──────────────────────────────┐
│ Cột         │ Selectivity  │ Ý nghĩa                      │
├─────────────┼──────────────┼──────────────────────────────┤
│ id (PK)     │ 1.0 (100%)   │ Hoàn hảo — mỗi row unique   │
│ user_id     │ 0.0042 (0.4%)│ Mỗi giá trị ~240 rows       │
│ created_at  │ 0.0003       │ Mỗi ngày ~3,300 rows         │
│ status      │ 0.000002     │ Mỗi giá trị ~600K rows       │
└─────────────┴──────────────┴──────────────────────────────┘
```

### Ví von: Thư viện

```
Index trên "Thể loại" (4 loại)     →  Selectivity thấp
  → Tìm "Khoa học" → vẫn còn 25% sách → phải lọc tiếp

Index trên "Mã ISBN" (unique)       →  Selectivity cao
  → Tìm ISBN cụ thể → đúng 1 cuốn → xong ngay!
```

### MySQL optimizer dùng Cardinality để quyết định

Nếu selectivity quá thấp → MySQL có thể **bỏ qua index** và chọn Full Table Scan. Vì dùng index rồi bookmark lookup hàng trăm ngàn rows có thể chậm hơn scan thẳng.

---

## Thực hành

### Bước 1: Xem Cardinality của bảng orders

```sql
SHOW INDEX FROM orders;
```

Kết quả:

```
┌────────────────────────┬─────────────┬──────────────────────────────────┐
│ Index / Column         │ Cardinality │ Ghi chú                          │
├────────────────────────┼─────────────┼──────────────────────────────────┤
│ PRIMARY (id)           │ 2,400,652   │ Unique                           │
│ idx_user_status_created│             │                                  │
│   → user_id (cột 1)   │ 10,413      │ ~10K distinct users              │
│   → status  (cột 2)   │ 39,783      │ Tích lũy: user_id + status combo │
│   → created_at (cột 3)│ 2,293,968   │ Tích lũy: gần unique             │
│ idx_status             │ 3           │ Chỉ 3-4 giá trị — rất thấp!     │
└────────────────────────┴─────────────┴──────────────────────────────────┘
```

**Cardinality trong composite index là tích lũy (cumulative):**

```
user_id:               10,000 distinct values
                         │
                         ▼  × 4 status
user_id + status:       ~40,000 combinations
                         │
                         ▼  × ~730 ngày
user_id+status+created: ~2,300,000 combinations (gần unique!)
```

### Bước 2: So sánh estimate vs thực tế

```sql
SELECT
    COUNT(DISTINCT user_id) AS distinct_user_id,
    COUNT(DISTINCT status) AS distinct_status,
    COUNT(DISTINCT created_at) AS distinct_created_at,
    COUNT(*) AS total_rows,
    ROUND(COUNT(DISTINCT user_id) / COUNT(*), 6) AS selectivity_user_id,
    ROUND(COUNT(DISTINCT status) / COUNT(*), 6) AS selectivity_status
FROM orders;
```

Kết quả:

```
┌──────────────────┬─────────────────┬─────────────────────┬────────────┐
│ distinct_user_id │ distinct_status │ distinct_created_at  │ total_rows │
├──────────────────┼─────────────────┼─────────────────────┼────────────┤
│ 10,000           │ 4               │ 730                  │ 2,397,726  │
├──────────────────┼─────────────────┼─────────────────────┼────────────┤
│ selectivity_user_id = 0.0042       │ selectivity_status = 0.0000      │
└──────────────────┴─────────────────┴─────────────────────┴────────────┘
```

**Cardinality là estimate (random sampling), không chính xác 100%!**

### Bước 3: Chứng minh — Selectivity thấp ảnh hưởng performance

Tạo index riêng cho `status` (selectivity rất thấp):

```sql
ALTER TABLE orders ADD INDEX idx_status (status);
```

**Test COUNT(*): Index thắng**

```sql
SELECT SQL_NO_CACHE COUNT(*) FROM orders WHERE status = 'paid';
-- Dùng index:   ~0.080s ✅
-- IGNORE INDEX:  ~0.179s
```

COUNT(*) chỉ cần đọc index entries (nhỏ gọn), không cần bookmark lookup → index nhanh hơn.

**Test SELECT *: Full Scan thắng**

```sql
SELECT SQL_NO_CACHE * FROM orders WHERE status = 'paid' LIMIT 100000;
-- Dùng index:   ~0.0074s
-- IGNORE INDEX:  ~0.0025s ✅
```

```
Tại sao SELECT * + low selectivity → index CHẬM hơn?

Index scan:
  index entry → bookmark lookup PK → lấy full row  (random I/O)
  index entry → bookmark lookup PK → lấy full row  (random I/O)
  ... × 100,000 lần!

Full Table Scan:
  đọc sequential → gặp 'paid' thì lấy luôn
  → 25% rows match → cứ 4 rows gặp 1 → ít I/O hơn
```

**Rule of thumb:** Query trả về > 20-30% bảng → Full Scan thường nhanh hơn index.

### Bước 4: ANALYZE TABLE — Cập nhật Cardinality

```sql
ANALYZE TABLE orders;
```

Kết quả sau nhiều lần ANALYZE:

```
┌─────────────┬───────────┬───────────┬───────────┐
│ Column      │ Lần 1     │ Lần 2     │ Lần 3     │
├─────────────┼───────────┼───────────┼───────────┤
│ user_id     │ 10,413    │ 10,680    │ 10,413    │
│ idx_status  │ 3         │ 3         │ 3         │
└─────────────┴───────────┴───────────┴───────────┘
→ Dao động mỗi lần! Random sampling ≠ exact count
```

Khi nào dùng `ANALYZE TABLE`:

- Sau INSERT/DELETE lượng lớn data (>10-20% bảng)
- Khi EXPLAIN cho kết quả lạ (optimizer chọn sai index)
- InnoDB tự động re-estimate, nhưng đôi khi cần force

### Cleanup

```sql
ALTER TABLE orders DROP INDEX idx_status;
```

---

## Tổng kết

```
Selectivity = Distinct Values / Total Rows

┌────────────────────┬─────────────┬──────────────────────────────┐
│ Selectivity        │ Đánh giá    │ Ví dụ                        │
├────────────────────┼─────────────┼──────────────────────────────┤
│ > 0.1 (10%)        │ Tốt         │ email, phone, username        │
│ 0.01 - 0.1         │ Khá         │ user_id trong bảng orders     │
│ < 0.01 (1%)        │ Thấp        │ status, gender, is_active     │
└────────────────────┴─────────────┴──────────────────────────────┘

Selectivity thấp + SELECT * → index có thể CHẬM hơn Full Scan!
Selectivity thấp + COUNT(*) → index vẫn nhanh (chỉ đọc index)
```

---

## Production Notes

1. **Đánh giá index bằng selectivity trước khi tạo**: `SELECT COUNT(DISTINCT col) / COUNT(*) FROM table` — nếu < 1% và query trả về nhiều rows → cân nhắc không tạo index riêng cho cột đó.

2. **Composite index giải quyết low selectivity**: `status` alone chỉ có 4 giá trị, nhưng `(user_id, status)` có ~40K combinations → selectivity tăng mạnh.

3. **ANALYZE TABLE khi cần**: Sau migration, bulk insert, hoặc khi EXPLAIN cho kết quả bất thường. Đừng chạy quá thường xuyên vì nó lock bảng tạm thời.

4. **Thực tế Shopee/Tiki**: Cột `status` (pending/paid/shipped) luôn có selectivity thấp. Không bao giờ tạo index riêng cho `status` — luôn kết hợp trong composite index với cột selectivity cao hơn (user_id, shop_id, order_id).

---

## Câu hỏi suy ngẫm

### Câu 1

**Q:** Bảng `products` có 1 triệu sản phẩm, cột `gender` chỉ có 3 giá trị (nam/nữ/unisex). Tiki muốn query `WHERE gender = 'nam'` nhanh hơn. Tạo index cho `gender` có phải ý tưởng tốt không?

**A:** **Không!** Selectivity = 3/1,000,000 = cực thấp. `WHERE gender = 'nam'` trả về ~33% bảng → index + bookmark lookup 333K rows (random I/O) chậm hơn Full Table Scan (sequential I/O).

Giải pháp: Kết hợp trong composite index thay vì index riêng:

```sql
-- ❌ INDEX (gender)
-- ✅ INDEX (category_id, gender, price)
-- Vì query thường: WHERE category_id = ? AND gender = 'nam' AND price < ?
```

### Câu 2

**Q:** Đổi thứ tự `(user_id, status, created_at)` thành `(status, user_id, created_at)` — selectivity tổng thể có thay đổi không? Cái nào tốt hơn?

**A:** Selectivity tổng thể **KHÔNG thay đổi** (phép nhân có tính giao hoán: 10,000 × 4 = 4 × 10,000). Nhưng `(user_id, status, created_at)` **tốt hơn**.

```
(user_id first):  Cột 1 lọc 2.4M → 240 rows → cột 2 lọc → 60 rows
(status first):   Cột 1 lọc 2.4M → 600,000 rows → cột 2 lọc → 60 rows
```

Cột selectivity cao đặt trước → B+Tree thu hẹp nhanh nhất ngay từ bước đầu.

### Câu 3 (bonus)

**Q:** Database và index thay đổi thế nào nếu write quá nhiều?

**A:** 4 vấn đề chính:

**1. Write Amplification — Nhiều index = nhiều lần ghi**

```
1 INSERT vào bảng có 5 index = ghi vào 6 B+Tree (1 clustered + 5 secondary)

                    1 x INSERT
        ┌───────┼───────┼───────┼───────┐
        ▼       ▼       ▼       ▼       ▼
       PK      A       B       C       D
→ Càng nhiều index, INSERT/UPDATE/DELETE càng chậm!
```

**2. Page Split — Random PK (UUID) gây tách page**

```
Page đầy:
┌──────────────────────┐
│ aaa, bbb, ccc, ddd   │  ← đầy!
└──────────────────────┘

INSERT "bcx" → chèn giữa → PAGE SPLIT:
┌─────────────┐  ┌─────────────┐
│ aaa, bbb, bcx│  │ ccc, ddd    │  ← 2 page, mỗi page ~50% đầy
└─────────────┘  └─────────────┘
→ Fragmentation + lãng phí space
```

AUTO_INCREMENT PK luôn append cuối → không page split.

**3. Fragmentation — DELETE + INSERT nhiều**

```
Ban đầu:     ┌████████████┐ ← page đầy ~90%
Sau thời gian: ┌███  ██  ███┐ ← page ~50-60%, lãng phí

Fix: ALTER TABLE orders ENGINE=InnoDB;  -- rebuild bảng
```

**4. InnoDB Change Buffer — Tối ưu tự động**

InnoDB buffer thay đổi secondary index trong memory, không đọc index page từ disk ngay → giảm random I/O cho write-heavy workload.
