# Bài 2: Spatial Index — Tìm kiếm theo vị trí địa lý (R-Tree)

## Mục tiêu

Hiểu cách MySQL lưu trữ và tìm kiếm dữ liệu địa lý (latitude, longitude), cách Spatial Index (R-Tree) hoạt động, và ứng dụng thực tế trong các app như Grab, Be, Shopee.

---

## Lý thuyết

### Bài toán

Bạn mở app Grab, app hiển thị "10 quán ăn gần bạn nhất trong bán kính 5km". Database có 50,000 cửa hàng — làm sao tìm nhanh?

### Cách "ngây thơ" — Không có Spatial Index

```
SELECT *, tính_khoảng_cách(store, user) AS dist
FROM stores                    ← Quét TOÀN BỘ 50K rows
ORDER BY dist                  ← Tính khoảng cách TỪNG row
LIMIT 10;

→ 50,000 phép tính khoảng cách
→ Full Table Scan, cực chậm khi data lớn
```

### Cách thông minh — Spatial Index (R-Tree)

B-Tree index sắp xếp data trên **1 chiều** (số, chữ cái). Nhưng toạ độ có **2 chiều** (lat, lng) → cần cấu trúc khác: **R-Tree** (Rectangle Tree).

```
┌──────────────────────────────────────────────────────┐
│              R-TREE (Rectangle Tree)                 │
│                                                      │
│  Chia bản đồ thành các "hộp" (MBR) lồng nhau:       │
│                                                      │
│  ┌─────────────────────────────────────────┐         │
│  │ Việt Nam                                │         │
│  │  ┌──────────────┐  ┌────────────────┐  │         │
│  │  │ Miền Bắc     │  │ Miền Nam       │  │         │
│  │  │ ┌────┐┌────┐ │  │ ┌─────┐┌────┐ │  │         │
│  │  │ │ HN ││ HP │ │  │ │ HCM ││ CT │ │  │         │
│  │  │ └────┘└────┘ │  │ └─────┘└────┘ │  │         │
│  │  └──────────────┘  └────────────────┘  │         │
│  └─────────────────────────────────────────┘         │
│                                                      │
│  MBR = Minimum Bounding Rectangle                    │
│  (Hình chữ nhật nhỏ nhất bao quanh nhóm điểm)       │
│                                                      │
│  User ở HCM → chỉ tìm trong "hộp HCM"              │
│  → Bỏ qua hàng nghìn store ở HN, HP, CT             │
└──────────────────────────────────────────────────────┘
```

### Các kiểu dữ liệu Spatial trong MySQL

| Kiểu | Mô tả | Ví dụ |
|---|---|---|
| `POINT` | Một điểm (lat, lng) | Vị trí cửa hàng |
| `LINESTRING` | Đường thẳng nối nhiều điểm | Tuyến đường |
| `POLYGON` | Vùng khép kín | Ranh giới quận/huyện |
| `GEOMETRY` | Kiểu tổng quát | Bất kỳ hình nào |

### SRID 4326 là gì?

- **SRID** = Spatial Reference Identifier
- **4326** = hệ toạ độ **WGS 84** — chuẩn GPS toàn cầu (Google Maps, Apple Maps đều dùng)
- Đơn vị: **độ** (degree), latitude từ -90 đến 90, longitude từ -180 đến 180
- Khi tính khoảng cách, MySQL sẽ tính trên **mặt cầu** (trái đất) chứ không phải mặt phẳng

---

## Thực hành

### Bước 1: Tạo bảng stores

```sql
CREATE TABLE stores (
    id INT AUTO_INCREMENT PRIMARY KEY,
    name VARCHAR(200) NOT NULL,
    location POINT NOT NULL SRID 4326,
    SPATIAL INDEX idx_location (location)
) ENGINE=InnoDB;
```

Giải thích:
- `POINT NOT NULL SRID 4326` — toạ độ GPS, bắt buộc NOT NULL cho SPATIAL INDEX
- `SPATIAL INDEX idx_location` — tạo R-Tree index ngay khi tạo bảng

### Bước 2: Insert 10K cửa hàng với toạ độ random ở Việt Nam

```sql
-- Tạo procedure generate 10K stores
DELIMITER //
CREATE PROCEDURE generate_stores()
BEGIN
    DECLARE i INT DEFAULT 0;
    DECLARE lat DOUBLE;
    DECLARE lng DOUBLE;
    DECLARE store_name VARCHAR(200);

    -- Toạ độ Việt Nam: lat 8.5-23.5, lng 102-110
    WHILE i < 10000 DO
        SET lat = 8.5 + RAND() * 15;    -- 8.5 → 23.5
        SET lng = 102 + RAND() * 8;     -- 102 → 110
        SET store_name = CONCAT(
            ELT(FLOOR(1 + RAND() * 5), 'Quán', 'Nhà hàng', 'Tiệm', 'Cửa hàng', 'Shop'),
            ' ',
            ELT(FLOOR(1 + RAND() * 8), 'Phở', 'Bún', 'Cơm', 'Trà sữa', 'Cafe', 'Pizza', 'Gà', 'Bánh mì'),
            ' ',
            i
        );

        INSERT INTO stores (name, location)
        VALUES (store_name, ST_SRID(ST_GeomFromText(CONCAT('POINT(', lat, ' ', lng, ')')), 4326));

        SET i = i + 1;
    END WHILE;
END //
DELIMITER ;

-- Chạy procedure
CALL generate_stores();

-- Verify
SELECT COUNT(*) FROM stores;
-- → 10000

-- Xem vài dòng
SELECT id, name, ST_AsText(location) AS coords FROM stores LIMIT 5;
```

> **Lưu ý quan trọng:** Trong `ST_GeomFromText('POINT(lat lng)')`, MySQL SRID 4326 dùng thứ tự **(latitude longitude)** — khác với format (lng, lat) của GeoJSON.

### Bước 3: Query KHÔNG có Spatial Index — Full Table Scan

```sql
-- Giả sử user ở quận 1 HCM: lat=10.776, lng=106.700
-- Trước tiên, drop spatial index để test
ALTER TABLE stores DROP INDEX idx_location;

-- Tìm 10 cửa hàng gần nhất trong bán kính 5km
SELECT
    id, name,
    ST_Distance_Sphere(
        location,
        ST_SRID(ST_GeomFromText('POINT(10.776 106.700)'), 4326)
    ) AS distance_meters
FROM stores
WHERE ST_Distance_Sphere(
    location,
    ST_SRID(ST_GeomFromText('POINT(10.776 106.700)'), 4326)
) <= 5000
ORDER BY distance_meters
LIMIT 10;

-- Xem EXPLAIN
EXPLAIN SELECT id, name,
    ST_Distance_Sphere(
        location,
        ST_SRID(ST_GeomFromText('POINT(10.776 106.700)'), 4326)
    ) AS distance_meters
FROM stores
WHERE ST_Distance_Sphere(
    location,
    ST_SRID(ST_GeomFromText('POINT(10.776 106.700)'), 4326)
) <= 5000
ORDER BY distance_meters
LIMIT 10;
-- → type: ALL (full table scan), rows: 10000
```

### Bước 4: Thêm Spatial Index + dùng ST_Within để tận dụng index

```sql
-- Thêm lại spatial index
ALTER TABLE stores ADD SPATIAL INDEX idx_location (location);

-- ST_Distance_Sphere KHÔNG dùng được spatial index trực tiếp!
-- Phải dùng ST_Within hoặc MBRContains để tận dụng R-Tree

-- Tạo "hộp" bao quanh bán kính 5km rồi filter bằng ST_Within
-- 5km ≈ 0.045 độ (tại vĩ độ VN)
SET @user_lat = 10.776;
SET @user_lng = 106.700;
SET @radius_deg = 0.045;  -- ~5km

SELECT
    id, name,
    ST_Distance_Sphere(
        location,
        ST_SRID(ST_GeomFromText(CONCAT('POINT(', @user_lat, ' ', @user_lng, ')')), 4326)
    ) AS distance_meters
FROM stores
WHERE ST_Within(
    location,
    ST_SRID(ST_GeomFromText(CONCAT(
        'POLYGON((',
        @user_lat - @radius_deg, ' ', @user_lng - @radius_deg, ',',
        @user_lat + @radius_deg, ' ', @user_lng - @radius_deg, ',',
        @user_lat + @radius_deg, ' ', @user_lng + @radius_deg, ',',
        @user_lat - @radius_deg, ' ', @user_lng + @radius_deg, ',',
        @user_lat - @radius_deg, ' ', @user_lng - @radius_deg,
        '))'
    )), 4326)
)
ORDER BY distance_meters
LIMIT 10;
```

**Logic 2 bước:**
```
┌──────────────────────────────────────────────────┐
│  Bước 1: ST_Within + POLYGON (dùng R-Tree index)│
│  → Lọc nhanh: chỉ lấy stores trong "hộp vuông" │
│  → Từ 10,000 → ~vài chục stores                 │
│                                                  │
│  Bước 2: ST_Distance_Sphere (tính chính xác)    │
│  → Tính khoảng cách thật trên mặt cầu           │
│  → Chỉ tính cho vài chục stores (rất nhanh)     │
│                                                  │
│         ┌─────────────┐                          │
│         │  □ ○  □     │ □ = store trong hộp      │
│         │    ★     □  │ ○ = store trong bán kính  │
│         │  □    ○     │ ★ = user                  │
│         │     □       │                          │
│         └─────────────┘                          │
│         Hộp vuông (ST_Within) lọc trước          │
│         Vòng tròn (Distance) lọc chính xác sau   │
└──────────────────────────────────────────────────┘
```

### Bước 5: So sánh performance

```sql
-- Đo thời gian: không có index (đã drop ở bước 3)
-- vs có index (đã thêm lại ở bước 4)
-- So sánh rows examined trong EXPLAIN
```

| | Không có Spatial Index | Có Spatial Index |
|---|---|---|
| Rows examined | 10,000 (toàn bộ) | ~vài chục |
| EXPLAIN type | ALL | range |
| Phương pháp | Tính distance cho TẤT CẢ rows | R-Tree lọc "hộp" trước |

---

## So sánh B-Tree vs R-Tree

| | B-Tree Index | R-Tree (Spatial Index) |
|---|---|---|
| **Dữ liệu** | 1 chiều (số, string) | 2+ chiều (toạ độ, hình) |
| **Cấu trúc** | Sorted tree | Bounding rectangle tree |
| **Query** | `=`, `<`, `>`, `BETWEEN` | `ST_Within`, `ST_Contains`, `MBRContains` |
| **Dùng cho** | Hầu hết mọi cột | Dữ liệu địa lý |

---

## Kết luận

| Phương pháp | Tốc độ | Khi nào dùng |
|---|---|---|
| `ST_Distance_Sphere` trực tiếp | Chậm (full scan) | Bảng nhỏ (< 1K rows) |
| `ST_Within` + Spatial Index | Nhanh | Bảng lớn, tìm trong vùng |
| Geohash + B-Tree Index | Rất nhanh | Scale cực lớn (hàng triệu) |

### Production Notes

1. **`ST_Distance_Sphere` KHÔNG dùng Spatial Index trực tiếp** — phải kết hợp `ST_Within` hoặc `MBRContains` để R-Tree hoạt động
2. **SRID 4326 bắt buộc** — nếu không set SRID, MySQL tính trên mặt phẳng (sai khoảng cách)
3. **Cột POINT phải NOT NULL** — Spatial Index không hỗ trợ NULL
4. **Geohash trong thực tế**: Grab/Be encode toạ độ thành string (ví dụ `w3gvk1`) rồi dùng B-Tree index + prefix matching. Lý do: dễ cache, dễ partition, hoạt động tốt với Redis
5. **Với scale > 1M điểm**: cân nhắc PostGIS (PostgreSQL) hoặc Elasticsearch geo queries — mạnh hơn MySQL spatial

### Geohash — cách Grab/Be làm trong thực tế

```
Toạ độ: (10.776, 106.700) → Geohash: "w3gvk1"

┌────────────────────────────────────────────┐
│  Geohash chia bản đồ thành ô lưới:        │
│                                            │
│  ┌────┬────┬────┐                          │
│  │w3gv│w3gw│w3gx│  ← mỗi ô có mã riêng   │
│  ├────┼────┼────┤                          │
│  │w3gt│w3gu│w3gv│                          │
│  ├────┼────┼────┤                          │
│  │w3gs│w3gk│w3gm│                          │
│  └────┴────┴────┘                          │
│                                            │
│  Prefix dài hơn = ô nhỏ hơn = chính xác hơn│
│  "w3" = cả miền Nam VN                     │
│  "w3g" = khu vực HCM                       │
│  "w3gv" = vài km²                          │
│  "w3gvk1" = vài trăm m²                    │
│                                            │
│  Query: WHERE geohash LIKE 'w3gv%'         │
│  → Dùng B-Tree index, cực nhanh!           │
└────────────────────────────────────────────┘
```

---

## Câu hỏi suy ngẫm

1. Tại sao Grab không dùng MySQL Spatial Index mà lại dùng Geohash + Redis? Yếu tố nào quyết định khi hệ thống có hàng triệu tài xế cập nhật vị trí mỗi 3 giây?

2. Nếu bạn thiết kế tính năng "tìm bạn bè gần đây" cho app Zalo (10M users online), bạn sẽ lưu toạ độ ở đâu và query như thế nào?
