# Module 5: Query Optimization — Tổng kết

## Mindmap

```
                        ┌──────────────────────────┐
                        │  MODULE 5                │
                        │  Query Optimization      │
                        └────────────┬─────────────┘
                                     │
        ┌───────────────┬────────────┼────────────┬───────────────┐
        │               │            │            │               │
  ┌─────┴──────┐  ┌─────┴──────┐  ┌─┴──────────┐ ┌┴─────────────┐ ┌┴────────────┐
  │ Viết query │  │ Subquery   │  │ COUNT      │ │ JOIN         │ │ Thực chiến  │
  │ đúng cách  │  │ vs JOIN    │  │ Optimization│ │ Optimization │ │ Rewrite     │
  │ (Bài 1)    │  │ vs EXISTS  │  │ (Bài 3)    │ │ (Bài 4)      │ │ (Bài 5)     │
  │            │  │ (Bài 2)    │  │            │ │              │ │             │
  └─────┬──────┘  └─────┬──────┘  └─┬──────────┘ └┬─────────────┘ └┬────────────┘
        │               │           │              │                │
  ┌─────┴──────┐  ┌─────┴──────┐  ┌─┴──────────┐ ┌┴─────────────┐ ┌┴────────────┐
  │• Sargable  │  │• Semi-join │  │• COUNT(*)  │ │• Nested Loop │ │• Đọc EXPLAIN│
  │• Pagination│  │• NOT IN    │  │  vs column │ │• Hash Join   │ │  ANALYZE    │
  │• Batch ops │  │  bẫy NULL  │  │• Approx.   │ │• Join order  │ │• Tìm 5 vấn │
  │• SELECT *  │  │• Scalar    │  │• Summary   │ │• STRAIGHT_   │ │  đề & fix   │
  │            │  │  subquery  │  │  table     │ │  JOIN        │ │• 370ms→92ms │
  │            │  │• Derived   │  │• Cache     │ │• ON vs WHERE │ │             │
  │            │  │  table     │  │  (Redis)   │ │              │ │             │
  └────────────┘  └────────────┘  └────────────┘ └──────────────┘ └─────────────┘
```

## Chi tiết từng chủ đề

### Bài 1: Sargable, Pagination, Batch Operations

```
Sargable = Search ARGument ABLE
│
├── Anti-patterns:
│   ├── WHERE YEAR(col) = 2024        → WHERE col >= '2024-01-01' AND col < '2025-01-01'
│   ├── WHERE col + 100 > 1000        → WHERE col > 900
│   └── WHERE phone = 0901234567      → WHERE phone = '0901234567'
│
├── Pagination:
│   ├── Offset:    LIMIT 1000000, 20          → chậm (scan 1M rồi bỏ)
│   ├── Keyset:    WHERE id > last_id LIMIT 20 → nhanh nhất (B+Tree seek)
│   └── Deferred:  JOIN (SELECT id ... LIMIT)  → cải thiện offset
│
├── Batch Operations:
│   ├── DELETE lớn → chia LIMIT 10000 mỗi lần
│   └── INSERT → multi-row VALUES (...), (...) nhanh 10-50x
│
└── SELECT * → tránh (mất covering index, tốn bandwidth)
```

### Bài 2: Subquery vs JOIN vs EXISTS

```
3 cách viết cùng bài toán "tìm users có order tháng 6/2024":
│
├── IN (Subquery)     → 354ms  ─┐
├── EXISTS            → 318ms  ─┤── MySQL 8.0 biến cả hai thành SEMI-JOIN
│                               │   → execution plan giống hệt nhau!
│
├── JOIN + DISTINCT   → 615ms  ── Chậm gấp đôi (dedup muộn, temp table)
│
├── Semi-join: "JOIN nhưng chỉ cần biết có match"
│   → Dedup TRƯỚC khi join = nhanh
│   → JOIN dedup SAU = chậm
│
├── NOT IN vs NOT EXISTS:
│   ├── NOT → chậm hơn 11x (phải scan toàn bộ bảng, bản chất bài toán)
│   ├── NOT IN + NULL = MẤT TOÀN BỘ KẾT QUẢ! (bẫy chết người)
│   │   SELECT 4 NOT IN (1, 2, NULL) → NULL (không phải TRUE!)
│   └── → LUÔN dùng NOT EXISTS thay NOT IN
│
├── LEFT JOIN + IS NULL → chậm nhất (8.73M lần index lookup)
│
├── Scalar subquery:
│   ├── 10K users → 300ms (nhanh, mỗi lần lookup nhỏ)
│   └── Triệu users → N+1 problem → chậm
│
└── Derived table: GROUP BY trước, JOIN sau
    ├── JOIN + GROUP BY: 3,349ms (JOIN 2.4M rows → temp table → GROUP BY)
    └── Derived table:    295ms  (GROUP BY trước → temp 10K rows → JOIN)
```

### Bài 3: COUNT Optimization

```
2 bài toán khác nhau:
│
├── COUNT(*) toàn bộ bảng (không WHERE):
│   ├── MySQL 8.0+ parallel count → 157ms
│   └── Approximate: information_schema.TABLE_ROWS → ~0ms (sai ~0.06%)
│
├── COUNT(*) có WHERE (vấn đề thật):
│   ├── Chiến thuật 1: Index phù hợp
│   │   skip scan 168ms → idx_status 112ms (giảm 33%)
│   │
│   ├── Chiến thuật 2: Summary table (2ms — nhanh 55x!)
│   │   ├── Trigger: real-time, overhead write, lock contention
│   │   ├── Application-level: real-time, phải sửa code
│   │   └── Periodic refresh: trễ vài phút, đơn giản nhất
│   │
│   └── Chiến thuật 3: Cache (Redis) → <1ms
│       App → check Redis → có? trả về : query DB → lưu Redis (TTL 5 phút)
│
├── COUNT(*) vs COUNT(column) vs COUNT(1):
│   ├── Cả 3 tương đương performance
│   ├── COUNT(*) = đếm tất cả rows
│   └── COUNT(column) = bỏ qua NULL → có thể khác COUNT(*)
│
└── Thực tế:
    ├── Shopee/Tiki: periodic refresh + Redis
    ├── MoMo/VNPay: Redis INCR/DECR real-time
    └── Grab: approximate + làm tròn
```

### Bài 4: JOIN Optimization

```
Đọc EXPLAIN ANALYZE:
│
├── Quy tắc đọc:
│   ├── Thụt sâu nhất = chạy đầu tiên
│   ├── cost/rows = ước tính, actual = thực tế
│   ├── loops = số lần lặp lại
│   ├── Thời gian thật = actual time × loops
│   └── rows ước tính ≠ actual → dấu hiệu plan tệ
│
├── Nested loop: 2 nhánh
│   ├── Nhánh trái (viết trước) = OUTER, loops=1
│   ├── Nhánh phải (viết sau) = INNER, loops=N
│   └── Dòng cha = nhãn tổng hợp, không phải bước riêng
│
├── 2 Join strategies:
│   ├── Nested Loop: outer nhỏ + inner có index → O(A × log B)
│   └── Hash Join: không có index, equi-join → O(A + B), MySQL 8.0.18+
│
├── Join order:
│   ├── Optimizer TỰ CHỌN — thứ tự trong FROM không ảnh hưởng
│   ├── SQL = ngôn ngữ khai báo: bạn nói CẦN GÌ, optimizer chọn CÁCH LÀM
│   ├── Optimizer có thể CHỌN SAI → STRAIGHT_JOIN / hints can thiệp
│   └── 95% tin optimizer, 5% can thiệp khi EXPLAIN ANALYZE chứng minh sai
│
└── ON vs WHERE:
    ├── INNER JOIN: ON = WHERE (giống nhau, optimizer gộp lại)
    └── LEFT JOIN: ON ≠ WHERE!
        ├── ON: filter TRƯỚC join → giữ tất cả left rows (NULL)
        └── WHERE: filter SAU join → loại NULL → biến thành INNER JOIN!
```

### Bài 5: Query Rewrite Challenge

```
Query gốc 370ms → tối ưu → 92ms (4x nhanh hơn):
│
├── Vấn đề 1 (Sargable): YEAR(created_at) = 2024
│   Fix: created_at >= '2024-01-01' AND < '2025-01-01'
│
├── Vấn đề 2 (Subquery): scalar subquery chạy 8,542 lần
│   Fix: bỏ ra, lấy từ cache/summary table
│
├── Vấn đề 3 (Index): order_items thiếu idx_product_id
│   Fix: ALTER TABLE ADD INDEX → optimizer đổi join order
│
├── Vấn đề 4 (COUNT): lifetime_orders không cần tính inline
│   Fix: lấy từ summary table / Redis
│
└── Vấn đề 5 (Derived table): filter orders trước JOIN
    Fix: SELECT id, user_id FROM orders WHERE ... → rồi JOIN
```

---

## Bảng tổng hợp: Khi nào dùng gì

### Subquery vs JOIN vs EXISTS

| Bài toán | Dùng | Lý do |
|---|---|---|
| Kiểm tra tồn tại | IN hoặc EXISTS | MySQL 8.0 semi-join tối ưu cả hai |
| Kiểm tra KHÔNG tồn tại | **NOT EXISTS** | NOT IN bẫy NULL → mất kết quả |
| Cần data từ cả 2 bảng | JOIN | Bắt buộc |
| Đếm/tổng hợp cho mỗi row (ít rows) | Scalar subquery hoặc Derived table | Nhanh khi outer query nhỏ |
| Đếm/tổng hợp cho mỗi row (nhiều rows) | Derived table (GROUP BY trước, JOIN sau) | Tránh temp table lớn |
| Tìm có tồn tại + DISTINCT | IN/EXISTS | Tốt hơn JOIN + DISTINCT (dedup sớm) |

### Pagination

| Bài toán | Dùng | Lý do |
|---|---|---|
| Feed, infinite scroll | **Keyset** | Nhanh nhất, O(log n) |
| Admin panel, nhảy trang | Offset hoặc Deferred Join | Cần nhảy trang bất kỳ |
| Bảng nặng (TEXT, BLOB) | Deferred Join | Scan id nhẹ trước, lấy full row sau |

### COUNT

| Bài toán | Dùng | Lý do |
|---|---|---|
| Hiển thị "~2.4 triệu đơn" | Approximate (TABLE_ROWS) | ~0ms, sai <1% |
| Dashboard real-time | Redis cache | <1ms |
| Phân trang chính xác | Summary table | 2ms, real-time nếu dùng trigger |
| Query ad-hoc 1 lần | COUNT(*) + index | Chấp nhận scan |

---

## Quy trình tối ưu query

```
Query chậm
    │
    ▼
Bước 1: EXPLAIN ANALYZE
    → Đọc từ trong ra ngoài, từ dưới lên
    → So sánh actual rows vs estimated rows
    │
    ▼
Bước 2: Tìm vấn đề
    □ Non-sargable? (hàm bọc cột trong WHERE)
    □ Scalar subquery chạy N lần?
    □ Full table scan? (thiếu index)
    □ JOIN tạo bảng phình to rồi mới DISTINCT/GROUP BY?
    □ SELECT * khi chỉ cần vài cột?
    │
    ▼
Bước 3: Fix từng vấn đề
    → Sargable: viết lại WHERE
    → Subquery: bỏ hoặc đổi thành JOIN/derived table
    → Index: thêm index phù hợp
    → JOIN: derived table (GROUP BY trước, JOIN sau)
    → ANALYZE TABLE nếu statistics sai
    │
    ▼
Bước 4: Đo lại bằng EXPLAIN ANALYZE
    → So sánh trước/sau
    → Chỉ deploy khi cải thiện rõ rệt
```

---

## Cách đọc EXPLAIN ANALYZE — Cheat Sheet

```
┌────────────────────────────────────────────────────────────┐
│  1. Thụt sâu nhất = chạy đầu tiên                         │
│                                                             │
│  2. Nested loop có 2 nhánh:                                │
│     - Nhánh trái (viết trước, loops=1) = OUTER             │
│     - Nhánh phải (viết sau, loops=N) = INNER               │
│                                                             │
│  3. Dòng cha (Nested loop) = nhãn tổng hợp                │
│     Không phải bước xử lý riêng                            │
│                                                             │
│  4. Thời gian thật = actual time × loops                   │
│                                                             │
│  5. Stream results = truyền data, không phải bước xử lý   │
│                                                             │
│  6. rows ước tính ≠ actual → optimizer chọn sai plan       │
│     → ANALYZE TABLE hoặc hints                              │
└────────────────────────────────────────────────────────────┘
```

---

## So sánh cross-database

| Feature | MySQL 8.0 | PostgreSQL | Oracle |
|---|---|---|---|
| Semi-join | Có (IN/EXISTS → semi-join) | Có (rất mạnh) | Có |
| NOT IN bẫy NULL | **Giống** — SQL standard | **Giống** | **Giống** |
| Hash Join | 8.0.18+ | Mặc định cho large joins | Rất mạnh |
| Join strategies | NL + Hash | NL + Hash + **Merge Join** | NL + Hash + **Sort-Merge** |
| COUNT(*) toàn bảng | Parallel count (nhanh) | **Chậm** (MVCC phải scan) | Nhanh (internal count) |
| Approximate count | `TABLE_ROWS` | `pg_class.reltuples` | `USER_TABLES.NUM_ROWS` |
| Scalar subquery cache | Không | **Có** (cùng input → cache) | Có |
| Tuning | Dev tự tune (~50 params) | Trung bình (~30 params) | Enterprise (auto advisor) |

---

## Use cases thực tế tổng hợp

| Công ty | Bài toán | Kỹ thuật Module 5 |
|---|---|---|
| **Shopee/Tiki** | Feed sản phẩm pagination | Keyset pagination |
| **Shopee/Tiki** | "1,234 sản phẩm" | Periodic refresh + Redis cache |
| **MoMo/VNPay** | Dashboard giao dịch hôm nay | Redis INCR/DECR real-time |
| **Grab** | "5 triệu chuyến hoàn thành" | Approximate count + làm tròn |
| **Mọi team** | Query báo cáo JOIN 4 bảng chậm | EXPLAIN ANALYZE → tìm vấn đề → fix index + rewrite |
| **DBA team** | Optimizer chọn sai join order | STRAIGHT_JOIN / optimizer hints |

---

## Bài học đã hoàn thành

| Bài | Chủ đề | File |
|---|---|---|
| 1 | Sargable, Pagination, Batch Operations | `01-sargable-pagination-batch.md` |
| 2 | Subquery vs JOIN vs EXISTS — Deep Dive | `02-subquery-vs-join-vs-exists.md` |
| 3 | COUNT Optimization | `03-count-optimization.md` |
| 4 | JOIN Optimization | `04-join-optimization.md` |
| 5 | Query Rewrite Challenge | `05-query-rewrite-challenge.md` |

## Tiếp theo

→ **Module 6: Schema Design cho hiệu năng cao** — Data type, normalization vs denormalization, partitioning, UUID vs Auto Increment
