# Module 3: Các loại Index nâng cao — Tổng kết

## Mindmap

```
                    ┌──────────────────────────┐
                    │  MODULE 3                │
                    │  Advanced Index Types     │
                    └────────────┬─────────────┘
                                 │
          ┌──────────────────────┼──────────────────────┐
          │                      │                      │
    ┌─────┴──────┐        ┌──────┴──────┐        ┌─────┴──────┐
    │ Text Search│        │ Geo Search  │        │ Smart Index│
    │ (Bài 1)    │        │ (Bài 2)     │        │ (Bài 3-5)  │
    └─────┬──────┘        └──────┬──────┘        └─────┬──────┘
          │                      │                      │
    ┌─────┴──────┐        ┌──────┴──────┐        ┌─────┴──────────┐
    │ FULLTEXT   │        │ SPATIAL     │        │ Functional     │
    │ Index      │        │ Index       │        │ Index (Bài 3)  │
    │            │        │ (R-Tree)    │        ├────────────────┤
    │ • Inverted │        │             │        │ Invisible      │
    │   Index    │        │ • POINT     │        │ Index (Bài 4)  │
    │ • TF-IDF   │        │ • POLYGON   │        ├────────────────┤
    │ • Boolean  │        │ • ST_Within │        │ JSON + Gen Col │
    │   Mode     │        │ • Geohash   │        │ Index (Bài 5)  │
    └────────────┘        └─────────────┘        └────────────────┘
```

## So sánh tất cả loại Index

| Index Type | Cấu trúc | Dùng cho | Query pattern |
|---|---|---|---|
| **B-Tree** (Module 2) | Sorted tree | Số, string, date | `=`, `<`, `>`, `BETWEEN`, `LIKE 'abc%'` |
| **FULLTEXT** (Bài 1) | Inverted Index | Text dài (body, description) | `MATCH() AGAINST()` |
| **SPATIAL** (Bài 2) | R-Tree | Toạ độ, hình học | `ST_Within()`, `ST_Contains()` |
| **Functional** (Bài 3) | B-Tree trên expression | Cột bị hàm bọc | `WHERE LOWER(email) = ?` |
| **Descending** (Bài 3) | B-Tree DESC | ORDER BY DESC | `ORDER BY created_at DESC` |
| **Hash** (Bài 4) | Hash table | Exact match | `=` only (Memory engine) |
| **Adaptive Hash** (Bài 4) | Hash (auto) | Hot data | InnoDB tự quản lý |
| **Generated Col** (Bài 5) | B-Tree | JSON fields | `WHERE brand = 'Apple'` |
| **Invisible** (Bài 4) | Bất kỳ | Test xoá index | N/A (quản lý) |

## Tổng kết: Khi nào dùng loại nào?

```
Tìm kiếm text dài (blog, mô tả)?
  └→ FULLTEXT Index (hoặc Elasticsearch cho scale lớn)

Tìm theo vị trí (gần nhất, trong vùng)?
  └→ SPATIAL Index (hoặc Geohash + B-Tree cho scale lớn)

Query dùng hàm trên cột (LOWER, YEAR, JSON_EXTRACT)?
  └→ Viết lại query cho sargable (ưu tiên)
  └→ Functional Index (nếu không đổi được query)
  └→ Generated Column + Index (nếu cần cột mới)

Muốn test xoá index an toàn?
  └→ Invisible Index → monitor → xoá

Lưu data linh hoạt (attributes, settings)?
  └→ JSON Column + Generated Column + Index

Cần ORDER BY mix ASC/DESC?
  └→ Descending Index
```

## Bài học đã hoàn thành

| Bài | Chủ đề | File |
|---|---|---|
| 1 | Fulltext Index (Inverted Index, TF-IDF, Boolean Mode) | `01-fulltext-index.md` |
| 2 | Spatial Index (R-Tree, POINT, ST_Distance_Sphere, Geohash) | `02-spatial-index.md` |
| 3 | Functional Index & Descending Index | `03-functional-index.md` |
| 4 | Invisible Index, Hash Index, Adaptive Hash Index | `04-invisible-index.md` |
| 5 | JSON Column + Generated Column + Index | `05-json-generated-column-index.md` |

## Use cases thực tế tổng hợp

| Công ty | Bài toán | Index type |
|---|---|---|
| **Shopee/Tiki** | Search bar tìm sản phẩm | FULLTEXT → Elasticsearch |
| **Grab/Be** | Tìm tài xế gần nhất | SPATIAL → Geohash + Redis |
| **Shopee** | Filter sản phẩm theo brand, size, color | JSON + Generated Column |
| **Mọi app** | Case-insensitive email lookup | Functional Index |
| **DBA** | Dọn index thừa trên production | Invisible Index + sys schema |

## Tiếp theo

→ **Module 4: EXPLAIN & Execution Plan** — Đọc hiểu chiến lược MySQL chọn index và JOIN
