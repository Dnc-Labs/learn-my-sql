# Module 4: EXPLAIN & Execution Plan — Tổng kết

## Mindmap

```
                    ┌──────────────────────────┐
                    │  MODULE 4                │
                    │  EXPLAIN & Execution Plan│
                    └────────────┬─────────────┘
                                 │
        ┌────────────────────────┼────────────────────────┐
        │                        │                        │
  ┌─────┴──────┐          ┌──────┴──────┐          ┌─────┴──────┐
  │ Đọc EXPLAIN│          │ Phát hiện   │          │ Can thiệp  │
  │ (Bài 1-2)  │          │ vấn đề      │          │ Optimizer  │
  │             │          │ (Bài 3-5)   │          │ (Bài 6)    │
  └─────┬──────┘          └──────┬──────┘          └─────┬──────┘
        │                        │                        │
  ┌─────┴──────────┐      ┌──────┴──────────┐      ┌─────┴──────────┐
  │ EXPLAIN output │      │ JOIN & Nested   │      │ USE INDEX      │
  │ • type (access)│      │ Loop (Bài 3)    │      │ FORCE INDEX    │
  │ • key, key_len │      ├─────────────────┤      │ IGNORE INDEX   │
  │ • rows, Extra  │      │ Using filesort  │      ├────────────────┤
  │                │      │ Using temporary │      │ /*+ INDEX() */ │
  │ key_len        │      │ (Bài 4)         │      │ /*+ JOIN_ORDER │
  │ detective      │      ├─────────────────┤      │     () */      │
  │ (Bài 2)        │      │ ICP (Bài 5)     │      │ /*+ SET_VAR() │
  │                │      │ EXPLAIN ANALYZE │      │     */         │
  │                │      │ (Bài 5)         │      ├────────────────┤
  │                │      │                 │      │ ANALYZE TABLE  │
  └────────────────┘      └─────────────────┘      └────────────────┘
```

## Bảng tổng hợp EXPLAIN columns

| Cột | Ý nghĩa | Giá trị quan trọng |
|---|---|---|
| **type** | Cách MySQL truy cập bảng | `const` > `eq_ref` > `ref` > `range` > `index` > `ALL` |
| **possible_keys** | Index optimizer XÉT | Nếu NULL → không có index phù hợp |
| **key** | Index optimizer CHỌN | Nếu NULL → full scan |
| **key_len** | Bao nhiêu byte index được dùng | Nhỏ = ít cột composite index được dùng |
| **rows** | Ước tính số rows scan | Càng nhỏ càng tốt |
| **filtered** | % rows còn lại sau filter | 100% = perfect, thấp = scan nhiều bỏ nhiều |
| **Extra** | Thông tin bổ sung | Xem bảng bên dưới |

## Bảng tổng hợp Extra column

| Extra | Ý nghĩa | Tốt/Xấu |
|---|---|---|
| **Using index** | Covering index — chỉ đọc index | Tốt nhất |
| **Using index condition** | ICP — filter trên index trước bookmark lookup | Tốt |
| **Using where** | Server Layer filter sau khi đọc | Bình thường |
| **Using filesort** | Sort ngoài index | Xấu — cần xem lại index |
| **Using temporary** | Cần temp table | Xấu — thường do GROUP BY / DISTINCT |
| **Using index; Using filesort** | Covering nhưng vẫn sort | Trung bình |

## key_len cheat sheet

| Data type | key_len (NOT NULL) | key_len (NULLABLE) |
|---|---|---|
| INT | 4 | 5 |
| BIGINT | 8 | 9 |
| DATETIME | 5 | 6 |
| TIMESTAMP | 4 | 5 |
| VARCHAR(n) utf8mb4 | 4n + 2 | 4n + 3 |
| CHAR(n) utf8mb4 | 4n | 4n + 1 |

Ví dụ composite index `(user_id INT, status VARCHAR(20), created_at DATETIME)`:
- `WHERE user_id = 1` → key_len = **4**
- `WHERE user_id = 1 AND status = 'paid'` → key_len = **4 + 82 = 86**
- `WHERE user_id = 1 AND status = 'paid' AND created_at > ...` → key_len = **4 + 82 + 5 = 91**

## Bảng tổng hợp 4 mức filter

```
┌──────────────────────────────────────────────────────────┐
│  Từ xấu → tốt:                                          │
│                                                          │
│  Full scan     <  Using where  <  ICP           < Covering│
│  (đọc hết)       (SE trả hết,   (SE check thêm   (chỉ   │
│                   Server filter)  trên index)      index) │
└──────────────────────────────────────────────────────────┘
```

## EXPLAIN vs EXPLAIN ANALYZE

| | EXPLAIN | EXPLAIN ANALYZE |
|---|---|---|
| Chạy query thật? | Không | **Có** |
| Rows | Ước tính | Ước tính **+ thực tế** |
| Thời gian | Không có | **Có** (ms) |
| An toàn production? | An toàn | **Cẩn thận** — query nặng chạy thật |
| Khi nào dùng? | Kiểm tra nhanh plan | Xác minh estimated vs actual |

## Optimizer Hints tổng hợp

| Cú pháp | Tác dụng | Mức độ |
|---|---|---|
| `USE INDEX(idx)` | Gợi ý index, có thể bị từ chối | Nhẹ |
| `FORCE INDEX(idx)` | Ép dùng index, hint sai → ERROR | Mạnh |
| `IGNORE INDEX(idx)` | Cấm dùng index cụ thể | Loại trừ |
| `/*+ INDEX(t idx) */` | Gợi ý index, hint sai → Warning | An toàn |
| `/*+ NO_INDEX(t idx) */` | Cấm index | An toàn |
| `/*+ JOIN_ORDER(t1,t2) */` | Ép thứ tự JOIN | Mạnh |
| `/*+ SET_VAR(var=val) */` | Set config cho 1 query | Tiện |

## Quy trình debug slow query

```
Query chậm → EXPLAIN ANALYZE
  │
  ├── type = ALL? → Thiếu index → Tạo index phù hợp
  │
  ├── Using filesort? → Index không cover ORDER BY → Sửa index
  │
  ├── Using temporary? → GROUP BY / DISTINCT cần temp → Sửa index hoặc query
  │
  ├── Estimated ≠ Actual? → Statistics sai → ANALYZE TABLE
  │   └── Vẫn sai? → FORCE INDEX / Optimizer Hints
  │
  └── rows quá lớn? → Index selectivity thấp → Tạo index tốt hơn
```

## So sánh cross-database

| Feature | MySQL | PostgreSQL | Oracle |
|---|---|---|---|
| EXPLAIN syntax | `EXPLAIN SELECT ...` | `EXPLAIN (ANALYZE) SELECT ...` | `EXPLAIN PLAN FOR SELECT ...` |
| Actual timing | `EXPLAIN ANALYZE` (8.0.18+) | `EXPLAIN (ANALYZE, BUFFERS)` | `DBMS_XPLAN.DISPLAY_CURSOR` |
| Index hints | `FORCE INDEX`, `/*+ ... */` | Không chính thức (pg_hint_plan ext) | `/*+ INDEX(t idx) */` |
| Statistics update | `ANALYZE TABLE` | `ANALYZE table` | `DBMS_STATS.GATHER_TABLE_STATS` |
| Auto statistics | InnoDB auto-recalc | autovacuum | Auto optimizer stats |
| Visual EXPLAIN | MySQL Workbench | pgAdmin, EXPLAIN.dalibo.com | Enterprise Manager |

## Use cases thực tế tổng hợp

| Công ty | Bài toán | Kỹ thuật Module 4 |
|---|---|---|
| **Mọi team** | Review slow query | EXPLAIN ANALYZE → xác định bottleneck |
| **Shopee/Tiki** | Query listing sản phẩm chậm | EXPLAIN type + key_len → kiểm tra index |
| **Tiki** | JOIN 5 bảng chạy 30s | EXPLAIN ANALYZE → phát hiện Nested Loop scan 2M rows → thêm index |
| **VNPay/ZaloPay** | Query thanh toán cần plan ổn định | FORCE INDEX cho critical query, review định kỳ |
| **DBA team** | Optimizer chọn sai index | ANALYZE TABLE → fix gốc, FORCE INDEX → workaround |

## Bài học đã hoàn thành

| Bài | Chủ đề | File |
|---|---|---|
| 1 | EXPLAIN basics (output columns, access type) | `01-explain-basics.md` |
| 2 | key_len detective (tính byte, composite index) | `02-key-len-detective.md` |
| 3 | EXPLAIN với JOIN (Nested Loop, eq_ref) | `03-explain-join.md` |
| 4 | Using filesort & Using temporary | `04-filesort-temporary.md` |
| 5 | Index Condition Pushdown & EXPLAIN ANALYZE | `05-icp-explain-analyze.md` |
| 6 | Optimizer Hints (FORCE INDEX, /*+ ... */, ANALYZE TABLE) | `06-optimizer-hints.md` |

## Tiếp theo

→ **Module 5: Query Optimization** — Viết query nhanh: sargable, pagination, subquery vs JOIN, batch operations
