# Bài 5: Index Condition Pushdown & EXPLAIN ANALYZE

## Mục tiêu

Hiểu cơ chế **Index Condition Pushdown (ICP)** — MySQL "đẩy" điều kiện filter xuống tầng storage engine để giảm số rows phải đọc từ bảng. Và thành thạo **EXPLAIN ANALYZE** — công cụ đo thời gian thực tế từng bước thực thi query.

---

## Lý thuyết

### Kiến trúc 2 tầng của MySQL

```
┌──────────────────────────────────────────────────────────┐
│  ┌────────────────────────────────────┐                  │
│  │  Server Layer                      │                  │
│  │  → Nhận query, parse, optimize     │                  │
│  │  → Gọi storage engine              │                  │
│  │  → Nhận data, filter thêm nếu cần │                  │
│  │  → Trả kết quả cho client          │                  │
│  └──────────────┬─────────────────────┘                  │
│                 │ gọi / trả data                         │
│  ┌──────────────▼─────────────────────┐                  │
│  │  Storage Engine (InnoDB)           │                  │
│  │  → Đọc/ghi data từ disk/buffer    │                  │
│  │  → Quản lý index, transaction     │                  │
│  └────────────────────────────────────┘                  │
│                                                          │
│  Mọi query đều đi qua CẢ 2 TẦNG                        │
│  Khác nhau ở: filter XẢY RA Ở ĐÂU                      │
└──────────────────────────────────────────────────────────┘
```

### Index Condition Pushdown (ICP)

ICP cho phép Storage Engine **kiểm tra thêm điều kiện WHERE ngay trên index** trước khi đọc row đầy đủ từ bảng (bookmark lookup). Rows không khớp → bỏ luôn → tiết kiệm I/O.

```
┌──────────────────────────────────────────────────────────┐
│  KHÔNG CÓ ICP (Using where):                            │
│                                                          │
│  Storage Engine          Server Layer                    │
│  ┌───────────────┐      ┌──────────────────┐            │
│  │ Index tìm rows│      │ Nhận 269 rows    │            │
│  │ user_id = 1   │─ALL─→│ Filter thêm:     │            │
│  │               │ 269  │ status='shipped'? │            │
│  │ Trả TẤT CẢ  │ rows │ created_at > 6/1? │            │
│  └───────────────┘      │ → Còn 22 rows    │            │
│                          └──────────────────┘            │
│  → Đọc 269 rows đầy đủ từ bảng (269 bookmark lookups)  │
│                                                          │
│  ─────────────────────────────────────────────────────    │
│                                                          │
│  CÓ ICP (Using index condition):                         │
│                                                          │
│  Storage Engine          Server Layer                    │
│  ┌───────────────┐      ┌──────────────────┐            │
│  │ Index tìm rows│      │ Nhận 22 rows     │            │
│  │ user_id = 1   │──22─→│ (đã filter sẵn)  │            │
│  │               │ rows │                    │            │
│  │ CHECK THÊM   │      └──────────────────┘            │
│  │ trên index:   │                                      │
│  │ status? ✓    │                                      │
│  │ created_at? ✓│                                      │
│  │ Bỏ 247 rows! │                                      │
│  └───────────────┘                                      │
│  → Chỉ đọc 22 rows từ bảng (tiết kiệm 247 lookups!)   │
└──────────────────────────────────────────────────────────┘
```

### ICP hoạt động khi nào?

```
┌──────────────────────────────────────────────────────────┐
│  ICP CHỈ CÓ TÁC DỤNG KHI:                              │
│                                                          │
│  ✅ Dùng secondary index (không phải PK)                │
│  ✅ Có điều kiện WHERE trên cột TRONG index             │
│  ✅ Query cần quay về bảng (bookmark lookup)             │
│                                                          │
│  ICP KHÔNG CẦN / KHÔNG HOẠT ĐỘNG KHI:                   │
│                                                          │
│  ❌ Covering index (Using index)                         │
│     → Đã đọc mọi thứ từ index, không quay về bảng      │
│     → ICP vô nghĩa                                      │
│                                                          │
│  ❌ Full table scan (type = ALL)                         │
│     → Không dùng index → không có ICP                   │
│                                                          │
│  ❌ Clustered index (PK lookup)                          │
│     → Đọc PK = đọc row luôn, không cần filter trước    │
└──────────────────────────────────────────────────────────┘
```

### Bảng tổng hợp 4 mức filter

```
┌──────────────────────────────────────────────────────────┐
│  ┌──────────────────┬────────────────────────────────┐  │
│  │ Extra            │ Filter ở đâu                   │  │
│  ├──────────────────┼────────────────────────────────┤  │
│  │ (không gì)       │ Full scan, không filter        │  │
│  │ Using where      │ Server Layer filter            │  │
│  │ Using index      │ Storage Engine filter           │  │
│  │  condition (ICP) │ trên index trước bookmark lookup│  │
│  │ Using index      │ Covering — chỉ đọc index,     │  │
│  │                  │ không cần về bảng              │  │
│  └──────────────────┴────────────────────────────────┘  │
│                                                          │
│  Từ xấu → tốt: Using where < ICP < Covering Index      │
└──────────────────────────────────────────────────────────┘
```

---

## Thực hành

### Thực hành 1: So sánh ICP bật vs tắt

**ICP bật (mặc định):**

```sql
EXPLAIN SELECT * FROM orders
WHERE user_id = 1 AND status = 'shipped' AND created_at > '2024-06-01';
```

| table | type | key | key_len | rows | Extra |
|---|---|---|---|---|---|
| orders | range | idx_user_status_created | 10 | 22 | **Using index condition** |

**Tắt ICP:**

```sql
SET optimizer_switch='index_condition_pushdown=off';

EXPLAIN SELECT * FROM orders
WHERE user_id = 1 AND status = 'shipped' AND created_at > '2024-06-01';
```

| table | type | key | key_len | rows | Extra |
|---|---|---|---|---|---|
| orders | range | idx_user_status_created | 10 | 22 | **Using where** |

Cùng index, cùng key_len, cùng rows — nhưng khác chỗ filter:
- `Using index condition` → InnoDB check thêm trên index, bỏ rows sớm
- `Using where` → InnoDB trả hết lên, Server Layer filter sau

```sql
-- Nhớ bật lại!
SET optimizer_switch='index_condition_pushdown=on';
```

### Thực hành 2: Covering index — ICP không cần

```sql
-- Chỉ SELECT cột trong index
EXPLAIN SELECT user_id, status, created_at FROM orders
WHERE user_id = 1 AND status = 'shipped' AND created_at > '2024-06-01';
```

| table | type | key | key_len | rows | Extra |
|---|---|---|---|---|---|
| orders | range | idx_user_status_created | 10 | 22 | **Using where; Using index** |

Extra = `Using index` (covering) — không cần ICP vì đã đọc mọi thứ từ index, không quay về bảng.

### Thực hành 3: EXPLAIN ANALYZE — ước tính chính xác

```sql
EXPLAIN ANALYZE SELECT * FROM orders
WHERE user_id = 1 AND status = 'shipped' AND created_at > '2024-06-01';
```

Output:

```
-> Index range scan on orders using idx_user_status_created
   over (user_id = 1 AND status = 'shipped' AND '2024-06-01' < created_at),
   with index condition: ...
   (cost=18.9 rows=22) (actual time=0.265..0.275 rows=22 loops=1)
```

**Cách đọc:**

```
┌──────────────────────────────────────────────────────────┐
│  (cost=18.9 rows=22)                                     │
│   ↑ ƯỚC TÍNH — MySQL dự đoán trước khi chạy           │
│                                                          │
│  (actual time=0.265..0.275 rows=22 loops=1)              │
│   ↑ THỰC TẾ — sau khi chạy query thật                  │
│                                                          │
│  time=0.265..0.275: thời gian ms (first row..last row)  │
│  rows=22: số rows thật sự trả về                        │
│  loops=1: chạy 1 lần                                    │
│                                                          │
│  Ở đây: estimated 22 = actual 22 → chính xác!          │
└──────────────────────────────────────────────────────────┘
```

### Thực hành 4: EXPLAIN ANALYZE — ước tính SAI

```sql
EXPLAIN ANALYZE SELECT * FROM orders
WHERE user_id BETWEEN 1 AND 100 AND total_amount > 9000;
```

Output:

```
-> Filter: (orders.total_amount > 9000.00)
   (cost=41045 rows=16454) (actual time=120..120 rows=0 loops=1)
    -> Index range scan on orders using idx_user_status_created
       over (1 <= user_id <= 100), with index condition: ...
       (cost=41045 rows=49368) (actual time=63..119 rows=24053 loops=1)
```

**Phân tích:**

```
┌──────────────────────────────────────────────────────────┐
│  Bước 1: Index range scan                                │
│  ┌──────────────┬──────────────┐                        │
│  │ Estimated    │ 49,368 rows  │                        │
│  │ Actual       │ 24,053 rows  │  ← sai gấp 2!        │
│  └──────────────┴──────────────┘                        │
│                                                          │
│  Bước 2: Filter total_amount > 9000                      │
│  ┌──────────────┬──────────────┐                        │
│  │ Estimated    │ 16,454 rows  │                        │
│  │ Actual       │ 0 rows       │  ← sai hoàn toàn!    │
│  └──────────────┴──────────────┘                        │
│                                                          │
│  Tại sao sai?                                            │
│  → MySQL dùng statistics (sampling) để ước tính         │
│  → Đặc biệt sai khi combine nhiều điều kiện            │
│    (MySQL nhân 2 tỷ lệ độc lập, nhưng thực tế          │
│    chúng có thể TƯƠNG QUAN)                              │
│  → ANALYZE TABLE cập nhật statistics nhưng không         │
│    fix được mọi trường hợp                               │
└──────────────────────────────────────────────────────────┘
```

### EXPLAIN vs EXPLAIN ANALYZE

| | EXPLAIN | EXPLAIN ANALYZE |
|---|---|---|
| Chạy query thật? | Không | **Có** |
| Rows | Ước tính | Ước tính **+ thực tế** |
| Thời gian | Không có | **Có** (ms) |
| An toàn production? | An toàn | **Cẩn thận** — query nặng sẽ chạy thật |
| Khi nào dùng? | Kiểm tra nhanh plan | Khi cần xác minh số liệu thật |

---

## Q&A trong quá trình học

### Q1: "ICP chỉ có tác dụng khi query có index và chưa là covering index đúng không?"

**Đúng!** ICP sinh ra để **giảm số lần bookmark lookup** (quay về bảng). Nếu:
- Không có index → full scan, không có ICP
- Covering index → không quay về bảng, ICP vô nghĩa

ICP chỉ hữu ích khi: **dùng secondary index + cần đọc row từ bảng**.

### Q2: "Nếu query không có index thì filter ở Server Layer, có index thì filter ở Storage Engine đúng không?"

**Không hẳn!** Cả 2 trường hợp đều đi qua cả 2 tầng. Storage Engine **luôn** là nơi đọc data. Sự khác biệt:

```
┌──────────────────────────────────────────────────────────┐
│  ┌──────────────────┬────────────────────────────────┐  │
│  │ Không có index   │ SE đọc TOÀN BỘ rows           │  │
│  │ (Full scan)      │ → trả lên Server Layer        │  │
│  │                  │ → Server filter bằng WHERE     │  │
│  ├──────────────────┼────────────────────────────────┤  │
│  │ Có index,        │ SE dùng index tìm rows match  │  │
│  │ KHÔNG ICP        │ phần đầu → trả lên Server    │  │
│  │ (Using where)    │ → Server filter phần còn lại  │  │
│  ├──────────────────┼────────────────────────────────┤  │
│  │ Có index,        │ SE dùng index tìm rows match  │  │
│  │ CÓ ICP           │ phần đầu → CHECK THÊM trên   │  │
│  │ (Using index     │ index → chỉ trả rows khớp    │  │
│  │  condition)       │ → Server nhận ít rows hơn    │  │
│  ├──────────────────┼────────────────────────────────┤  │
│  │ Covering index   │ SE đọc TỪ INDEX, không cần   │  │
│  │ (Using index)    │ về bảng → trả thẳng          │  │
│  └──────────────────┴────────────────────────────────┘  │
│                                                          │
│  Bản chất: SE luôn đọc data, khác nhau ở ĐỌC BAO NHIÊU│
│  và FILTER Ở ĐÂU                                       │
└──────────────────────────────────────────────────────────┘
```

---

## Tổng kết

### ICP — Tóm tắt

- ICP = MySQL **tự động bật** từ 5.6+, không cần cấu hình
- Nhận biết: EXPLAIN Extra = `Using index condition`
- Tác dụng: giảm bookmark lookups, tiết kiệm I/O
- Chỉ hoạt động với: secondary index + cần quay về bảng
- Không hoạt động với: covering index, PK lookup, full scan

### EXPLAIN ANALYZE — Tóm tắt

- Chạy query **thật** → cho estimated + actual
- So sánh `rows` estimated vs actual → phát hiện statistics sai
- Cẩn thận trên production: query nặng sẽ chạy thật, tốn tài nguyên
- Khi estimated sai nhiều → `ANALYZE TABLE` cập nhật statistics

---

## Production Notes

1. **ICP mặc định bật** — hầu như không cần can thiệp. Chỉ tắt để benchmark so sánh
2. **EXPLAIN ANALYZE trên production** — chỉ dùng cho query nhẹ hoặc có LIMIT. Query nặng (scan hàng triệu rows) sẽ chạy thật → ảnh hưởng performance
3. **Statistics sai** → optimizer chọn plan sai. Fix: `ANALYZE TABLE` hoặc tăng `innodb_stats_persistent_sample_pages` cho statistics chính xác hơn
4. **Ở Shopee/Tiki**: DBA nhận alert slow query → bước 1 luôn là `EXPLAIN ANALYZE` → so sánh estimated vs actual → nếu sai nhiều → `ANALYZE TABLE` → re-EXPLAIN

---

## Câu hỏi suy ngẫm

1. Bạn có index `(city, age, name)`. Query `SELECT * FROM users WHERE city = 'HCM' AND age > 25 AND name LIKE 'Ngu%'`. Phần nào dùng cho range scan? Phần nào được ICP check thêm?

<details>
<summary>Đáp án</summary>

- Range scan: `city = 'HCM' AND age > 25` — dùng 2 cột đầu index
- ICP check thêm: `name LIKE 'Ngu%'` — cột thứ 3 trong index, **sau** range condition nên không dùng cho range scan, nhưng ICP có thể check trên index trước khi bookmark lookup

Nếu không có ICP: MySQL lấy tất cả rows city='HCM' AND age > 25, quay về bảng đọc row đầy đủ, rồi Server Layer filter name LIKE 'Ngu%'.
Với ICP: InnoDB check name LIKE 'Ngu%' ngay trên index → bỏ rows không khớp → ít bookmark lookups hơn.

</details>

2. EXPLAIN cho query A ước tính 100 rows, nhưng EXPLAIN ANALYZE cho thấy actual = 50,000 rows. Hậu quả là gì? (Gợi ý: optimizer chọn plan dựa trên estimated rows)

<details>
<summary>Đáp án</summary>

Optimizer nghĩ chỉ có 100 rows → có thể chọn Nested Loop Join thay vì Hash Join, hoặc chọn index không tối ưu. Khi chạy thật, 50K rows khiến plan đó rất chậm.

Fix: `ANALYZE TABLE` cập nhật statistics → optimizer có estimated chính xác hơn → chọn plan tốt hơn.

</details>
