# Bài 6: Optimizer Hints — Can thiệp chiến lược MySQL

## Mục tiêu

Biết cách **can thiệp vào quyết định của optimizer** khi MySQL chọn sai index hoặc join strategy. Hiểu khi nào nên dùng, khi nào KHÔNG nên dùng optimizer hints.

---

## Lý thuyết

### Tại sao optimizer chọn sai?

MySQL optimizer dựa vào **statistics** (thống kê sampling) để ước tính cost → chọn plan rẻ nhất. Nhưng statistics có thể **sai**:

```
┌──────────────────────────────────────────────────────────┐
│  Optimizer chọn sai khi nào?                             │
│                                                          │
│  1. Statistics cũ / không chính xác                      │
│     → Data thay đổi nhiều nhưng chưa ANALYZE TABLE      │
│                                                          │
│  2. Data phân bố không đều (skewed)                      │
│     → 90% orders có status='completed'                   │
│     → 1% có status='pending'                             │
│     → MySQL dùng AVG selectivity → sai cho cả 2         │
│                                                          │
│  3. Tương quan giữa các cột                              │
│     → city='HCM' thường đi kèm country='VN'            │
│     → MySQL giả sử các cột ĐỘC LẬP → nhân tỷ lệ      │
│     → Ước tính sai xa                                   │
│                                                          │
│  4. Query phức tạp nhiều JOIN                            │
│     → Sai lệch nhân lên qua từng bước                   │
│     → Estimated 100 rows → actual 100,000 rows          │
└──────────────────────────────────────────────────────────┘
```

### 3 cấp độ can thiệp

```
┌──────────────────────────────────────────────────────────┐
│                                                          │
│  Cấp 1: Index Hints (cú pháp cũ, MySQL truyền thống)    │
│  ┌────────────────────────────────────────────────────┐  │
│  │ USE INDEX(idx_name)    — gợi ý dùng index này     │  │
│  │ FORCE INDEX(idx_name)  — ÉP dùng index này        │  │
│  │ IGNORE INDEX(idx_name) — CẤM dùng index này       │  │
│  └────────────────────────────────────────────────────┘  │
│  Đặt SAU tên bảng: FROM orders FORCE INDEX(idx_user)    │
│                                                          │
│  ─────────────────────────────────────────────────────   │
│                                                          │
│  Cấp 2: Optimizer Hints (cú pháp mới, MySQL 5.7+)       │
│  ┌────────────────────────────────────────────────────┐  │
│  │ /*+ INDEX(t idx_name) */     — gợi ý index        │  │
│  │ /*+ NO_INDEX(t idx_name) */  — cấm index          │  │
│  │ /*+ JOIN_ORDER(t1, t2) */    — ép thứ tự join     │  │
│  │ /*+ SET_VAR(var=val) */      — set biến tạm       │  │
│  └────────────────────────────────────────────────────┘  │
│  Đặt SAU keyword đầu tiên:                              │
│  SELECT /*+ INDEX(orders idx_total) */ * FROM ...        │
│                                                          │
│  ─────────────────────────────────────────────────────   │
│                                                          │
│  Cấp 3: Cập nhật Statistics (fix gốc)                   │
│  ┌────────────────────────────────────────────────────┐  │
│  │ ANALYZE TABLE orders;                              │  │
│  │ → Cập nhật statistics → optimizer tự chọn đúng    │  │
│  └────────────────────────────────────────────────────┘  │
│                                                          │
│  Ưu tiên: Cấp 3 > Cấp 2 > Cấp 1                       │
│  (Fix gốc > hint mới > hint cũ)                        │
└──────────────────────────────────────────────────────────┘
```

### USE INDEX vs FORCE INDEX vs IGNORE INDEX

```
┌──────────────────────────────────────────────────────────┐
│                                                          │
│  USE INDEX   = "Anh ơi, thử đường này đi"               │
│               → Optimizer vẫn có thể từ chối            │
│                 → chọn full scan nếu thấy rẻ hơn        │
│                                                          │
│  FORCE INDEX = "Đi đường này, KHÔNG BÀN CÃI"            │
│               → Optimizer bắt buộc phải dùng            │
│                 → chỉ full scan khi index không match    │
│                                                          │
│  IGNORE INDEX = "ĐỪNG đi đường đó, kẹt xe lắm"         │
│               → Cấm dùng index cụ thể                   │
│               → Optimizer chọn index khác hoặc full scan │
└──────────────────────────────────────────────────────────┘
```

### Cú pháp cũ vs mới

```
┌──────────────────────────────────────────────────────────┐
│  ┌──────────────────┬────────────────┬──────────────────┐│
│  │                  │ Index Hints    │ Optimizer Hints  ││
│  │                  │ (cũ)           │ (mới /*+*/)      ││
│  ├──────────────────┼────────────────┼──────────────────┤│
│  │ Vị trí           │ Sau tên bảng   │ Sau SELECT/      ││
│  │                  │                │ UPDATE/DELETE     ││
│  ├──────────────────┼────────────────┼──────────────────┤│
│  │ Phạm vi          │ Chỉ index      │ Index, JOIN,     ││
│  │                  │                │ subquery, ICP... ││
│  ├──────────────────┼────────────────┼──────────────────┤│
│  │ Hint sai tên     │ ERROR →        │ Warning →        ││
│  │ index            │ query FAIL     │ query VẪN CHẠY   ││
│  ├──────────────────┼────────────────┼──────────────────┤│
│  │ MySQL version    │ Mọi version    │ 5.7.7+           ││
│  └──────────────────┴────────────────┴──────────────────┘│
│                                                          │
│  → Production nên ưu tiên cú pháp mới /*+ ... */       │
└──────────────────────────────────────────────────────────┘
```

---

## Thực hành

### Thực hành 1: Optimizer tự chọn index — kiểm tra đúng/sai

```sql
-- Thêm index trên total_amount để tạo scenario 2 index cạnh tranh
ALTER TABLE orders ADD INDEX idx_total(total_amount);

-- Query có 2 index có thể dùng
EXPLAIN SELECT * FROM orders
WHERE user_id = 1 AND total_amount > 9900;
```

Optimizer chọn `idx_total` vì `total_amount > 9900` rất selective (ít rows match). Đây là chọn **đúng**.

### Thực hành 2: FORCE INDEX — ép dùng index khác

```sql
EXPLAIN SELECT * FROM orders FORCE INDEX(idx_user_status_created)
WHERE user_id = 1 AND total_amount > 9900;
```

Kết quả: rows = 264, Extra = `Using where`. Scan nhiều hơn rồi filter → kém hơn plan optimizer chọn.

Bài học: **đừng vội FORCE INDEX khi chưa kiểm chứng** — optimizer đúng hầu hết trường hợp.

### Thực hành 3: USE INDEX vs FORCE INDEX — sự khác biệt

```sql
-- USE INDEX: gợi ý idx_total nhưng total_amount > 500 match gần hết bảng
EXPLAIN SELECT * FROM orders USE INDEX(idx_total)
WHERE user_id = 1 AND total_amount > 500;
-- Kết quả: type=ALL, key=NULL, rows=2,399,169
-- → Optimizer TỪ CHỐI dùng index → full scan

-- FORCE INDEX: ép dùng idx_total
EXPLAIN SELECT * FROM orders FORCE INDEX(idx_total)
WHERE user_id = 1 AND total_amount > 500;
-- Kết quả: type=range, key=idx_total
-- → Optimizer BẮT BUỘC dùng index, dù kém
```

### Thực hành 4: Cú pháp mới — /*+ ... */

```sql
-- Ép dùng index
EXPLAIN SELECT /*+ INDEX(orders idx_total) */ * FROM orders
WHERE user_id = 1 AND total_amount > 500;

-- Cấm dùng index
EXPLAIN SELECT /*+ NO_INDEX(orders idx_user_status_created) */ * FROM orders
WHERE user_id = 1 AND total_amount > 500;
```

### Thực hành 5: Hint sai tên index — cú pháp mới an toàn hơn

```sql
-- Cú pháp mới: hint sai → Warning, query vẫn chạy bình thường
EXPLAIN SELECT /*+ INDEX(orders idx_khong_ton_tai) */ * FROM orders
WHERE user_id = 1 AND total_amount > 500;

-- Cú pháp cũ: hint sai → ERROR, query FAIL
EXPLAIN SELECT * FROM orders FORCE INDEX(idx_khong_ton_tai)
WHERE user_id = 1 AND total_amount > 500;
-- Error: Key 'idx_khong_ton_tai' doesn't exist in table 'orders'
```

### Thực hành 6: JOIN_ORDER — ép thứ tự JOIN

```sql
-- Mặc định: optimizer chọn orders trước (filter total_amount > 9000 ít rows)
EXPLAIN SELECT o.id, o.total_amount, u.email
FROM orders o JOIN users u ON o.user_id = u.id
WHERE o.total_amount > 9000;
-- orders: idx_total, rows=1 → users: PRIMARY, rows=1 ✅

-- Ép users trước → thảm họa
EXPLAIN SELECT /*+ JOIN_ORDER(u, o) */ o.id, o.total_amount, u.email
FROM orders o JOIN users u ON o.user_id = u.id
WHERE o.total_amount > 9000;
-- users: idx_email, rows=7,845,852 → orders: idx_total, rows=1
-- Phải lặp ~7.8M lần! ❌
```

### Thực hành 7: SET_VAR — thay đổi config cho 1 query

```sql
-- Tắt ICP chỉ cho query này, không ảnh hưởng session
EXPLAIN SELECT /*+ SET_VAR(optimizer_switch='index_condition_pushdown=off') */ *
FROM orders
WHERE user_id = 1 AND status = 'shipped' AND created_at > '2024-06-01';
-- Extra: Using where (ICP bị tắt)

-- Query khác vẫn có ICP bình thường, không cần SET lại
```

### Thực hành 8: ANALYZE TABLE — fix gốc

```sql
-- Xem statistics trước
SELECT TABLE_NAME, INDEX_NAME, COLUMN_NAME, CARDINALITY
FROM information_schema.STATISTICS
WHERE TABLE_SCHEMA = 'sandbox' AND TABLE_NAME = 'orders'
ORDER BY INDEX_NAME, SEQ_IN_INDEX;

-- Cập nhật statistics
ANALYZE TABLE orders;

-- Xem statistics sau → CARDINALITY thay đổi
-- InnoDB dùng random sampling → mỗi lần ANALYZE kết quả hơi khác
-- Sau INSERT/DELETE lớn, ANALYZE TABLE giúp optimizer ước tính chính xác hơn
```

---

## Quy trình xử lý khi optimizer chọn sai

```
┌──────────────────────────────────────────────────────────┐
│                                                          │
│  Query chậm bất thường                                   │
│        │                                                 │
│        ▼                                                 │
│  EXPLAIN ANALYZE → so sánh estimated vs actual           │
│        │                                                 │
│        ├── Estimated ≈ Actual → Plan đúng, query chậm   │
│        │   vì lý do khác → Tạo index mới phù hợp       │
│        │                                                 │
│        └── Estimated ≠ Actual → Statistics sai           │
│            │                                             │
│            ▼                                             │
│      ANALYZE TABLE                                       │
│            │                                             │
│            ├── Fix được → Done! ✅                       │
│            │                                             │
│            └── Vẫn sai → Data skewed / correlation       │
│                │                                         │
│                ▼                                         │
│          FORCE INDEX hoặc Optimizer Hints                │
│          + EXPLAIN ANALYZE verify                        │
│                │                                         │
│                ├── Nhanh hơn → Apply hint ✅             │
│                │   (document lý do trong code!)          │
│                │                                         │
│                └── Không nhanh hơn                       │
│                    → Redesign index / rewrite query     │
└──────────────────────────────────────────────────────────┘
```

---

## Tổng kết

### Index Hints (cú pháp cũ)

| Cú pháp | Mức độ | Dùng khi |
|---|---|---|
| `USE INDEX(idx)` | Gợi ý nhẹ | Muốn optimizer XÉT index cụ thể |
| `FORCE INDEX(idx)` | Ép buộc | Chắc chắn index đó tốt hơn |
| `IGNORE INDEX(idx)` | Loại trừ | Test impact trước khi xóa index |

### Optimizer Hints (cú pháp mới)

| Hint | Tác dụng |
|---|---|
| `/*+ INDEX(t idx) */` | Gợi ý dùng index |
| `/*+ NO_INDEX(t idx) */` | Cấm dùng index |
| `/*+ JOIN_ORDER(t1,t2) */` | Ép thứ tự JOIN |
| `/*+ SET_VAR(var=val) */` | Set biến cho 1 query |

### Nguyên tắc vàng

1. **ANALYZE TABLE trước** — fix gốc, không phải workaround
2. **EXPLAIN ANALYZE là bằng chứng** — không đoán, đo thật
3. **Hint là giải pháp cuối cùng** — khi optimizer thật sự sai và không fix được bằng cách khác
4. **Document mọi hint** — ghi rõ TẠI SAO, để người sau hiểu và biết khi nào bỏ
5. **Review hint định kỳ** — data thay đổi, hint cũ có thể trở thành bottleneck mới

---

## Production Notes

1. **Cú pháp mới an toàn hơn**: hint sai tên index → Warning (query vẫn chạy), cú pháp cũ → ERROR (query fail). Production nên ưu tiên `/*+ ... */`
2. **ANALYZE TABLE trên InnoDB**: an toàn, không lock bảng, chỉ đọc sample pages. Nên chạy sau INSERT/DELETE lượng lớn (>10% table)
3. **FORCE INDEX "đóng băng" quyết định**: data thay đổi nhưng hint không đổi → hint cũ có thể trở thành bottleneck. Review định kỳ
4. **Ở VNPay/ZaloPay**: critical query thanh toán dùng FORCE INDEX đảm bảo plan ổn định, mỗi quý review lại hint
