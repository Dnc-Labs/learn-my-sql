# Bài 1: Clustered Index — Bảng InnoDB chính là 1 B+Tree

## Mục tiêu

Hiểu cấu trúc B+Tree, cách InnoDB tổ chức data theo Primary Key (Clustered Index), và tại sao query theo PK nhanh hơn hàng trăm lần so với query không có index.

---

## Lý thuyết

### B+Tree là gì?

Tưởng tượng tìm từ trong từ điển:

```
Cách 1: KHÔNG có index (Full Table Scan)
→ Lật từng trang từ đầu đến cuối để tìm từ "MySQL"
→ Từ điển 1000 trang → lật 1000 trang

Cách 2: CÓ index (B+Tree)
→ Mở mục lục: M... → trang 500-600
→ My... → trang 520-530
→ MyS... → trang 523
→ Tìm thấy! Chỉ cần 3-4 bước
```

### Cấu trúc B+Tree

```
                    ┌─────────────┐
                    │  Root Node  │
                    │  [50, 100]  │
                    └──┬────┬────┬┘
                       │    │    │
            ┌──────────┘    │    └──────────┐
            ▼               ▼               ▼
     ┌─────────┐     ┌──────────┐    ┌──────────┐
     │ [10,30] │     │ [60, 80] │    │[120,150] │
     │Internal │     │ Internal │    │ Internal │
     └─┬──┬──┬┘     └─┬──┬───┬─┘    └─┬──┬──┬──┘
       │  │  │         │  │   │        │  │  │
       ▼  ▼  ▼         ▼  ▼   ▼        ▼  ▼  ▼
     ┌──┐┌──┐┌──┐   ┌──┐┌──┐┌──┐   ┌──┐┌──┐┌───┐
     │1 ││20││35│   │55││70││90│   │110││130││160│
     │..││..││..│   │..││..││..│   │..││..││...│
     │9 ││29││49│   │59││79││99│   │119││149││...│
     └─►┘└─►┘└─►┘   └─►┘└─►┘└─►┘   └─►┘└─►┘└───┘
      Leaf nodes liên kết nhau (linked list) →→→→→→
```

**Đặc điểm B+Tree:**

| Đặc điểm | Giải thích |
|-----------|-----------|
| **Internal nodes** | Chỉ chứa key (dùng để navigate) |
| **Leaf nodes** | Chứa data thật (hoặc pointer đến data) |
| **Leaf liên kết nhau** | Linked list → range scan hiệu quả |
| **Balanced** | Mọi leaf node cùng độ sâu → lookup luôn O(log N) |
| **Depth 3-4** | Bảng 10 triệu rows chỉ cần 3-4 level! |

### Clustered Index — Bảng InnoDB = 1 cây B+Tree

Concept **quan trọng nhất**: bảng InnoDB KHÔNG phải "danh sách rows xếp hàng". Bảng InnoDB = 1 cây B+Tree LỚN, sắp xếp theo PRIMARY KEY.

```
                    ┌──────────┐
                    │ Root     │
                    │ PK: 500  │
                    └────┬─────┘
                         │
              ┌──────────┴──────────┐
              ▼                     ▼
        ┌──────────┐          ┌──────────┐
        │ PK < 500 │          │ PK > 500 │
        └────┬─────┘          └────┬─────┘
             │                     │
    ┌────────┴────────┐    ┌───────┴────────┐
    ▼                 ▼    ▼                ▼
┌────────┐   ┌────────┐ ┌────────┐  ┌────────┐
│id=1    │   │id=250  │ │id=501  │  │id=750  │
│email=..│   │email=..│ │email=..│  │email=..│
│name=.. │   │name=.. │ │name=.. │  │name=.. │
│ALL COLS│   │ALL COLS│ │ALL COLS│  │ALL COLS│
└───►────┘   └───►────┘ └───►────┘  └───►────┘
  Leaf node chứa TOÀN BỘ row data
```

**Key insight:**
- `WHERE id = 500000` → đi theo B+Tree, 3-4 bước → tìm ngay
- `WHERE email = 'abc@test.com'` → email không phải PK → phải scan toàn bộ leaf nodes (Full Table Scan)

---

## Thực hành

### Setup: Tạo bảng users 7.8M rows

```sql
USE sandbox;

CREATE TABLE users (
    id INT AUTO_INCREMENT PRIMARY KEY,
    email VARCHAR(100),
    name VARCHAR(50),
    created_at DATETIME
) ENGINE=InnoDB;

-- Seed 1000 rows
DELIMITER //
CREATE PROCEDURE seed_users()
BEGIN
    DECLARE i INT DEFAULT 1;
    WHILE i <= 1000 DO
        INSERT INTO users (email, name, created_at) VALUES (
            CONCAT('user', i, '@test.com'),
            CONCAT('User ', i),
            DATE_ADD('2023-01-01', INTERVAL FLOOR(RAND() * 730) DAY)
        );
        SET i = i + 1;
    END WHILE;
END //
DELIMITER ;

CALL seed_users();

-- Doubling technique: chạy câu này 10 lần (1K → 1M)
INSERT INTO users (email, name, created_at)
SELECT CONCAT('user', id + (SELECT COUNT(*) FROM users), '@test.com'),
       CONCAT('User ', id + (SELECT COUNT(*) FROM users)),
       DATE_ADD('2023-01-01', INTERVAL FLOOR(RAND() * 730) DAY)
FROM users;
-- Chạy lại 9 lần nữa...

SELECT COUNT(*) FROM users;
```

> **Kết quả:** 7,853,389 rows (chạy doubling nhiều hơn 10 lần)

### Thí nghiệm: PK lookup vs Full Table Scan

**Query 1: Tìm theo PRIMARY KEY**

```sql
SELECT * FROM users WHERE id = 500000;
```

> **Kết quả:** 0.0021 sec

**Query 2: Tìm theo email (không có index)**

```sql
SELECT * FROM users WHERE email = 'user500000@test.com';
```

> **Kết quả:** 1.190 sec (~566x chậm hơn!)

```
Tại sao:

WHERE id = 500000 (Clustered Index):
Root → Level 2 → Level 3 → Leaf → 1 row
= 3-4 page reads = ~0.002 sec

WHERE email = '...' (Full Table Scan):
Page 1 → Page 2 → Page 3 → ... → scan 7.8M rows
= hàng ngàn pages = ~1.2 sec
```

### EXPLAIN xác nhận

```sql
EXPLAIN SELECT * FROM users WHERE id = 500000;
EXPLAIN SELECT * FROM users WHERE email = 'user500000@test.com';
```

> **Kết quả:**

```
┌──────────────────┬─────────────────────┬─────────────────┐
│                  │  WHERE id = 500000  │ WHERE email=... │
├──────────────────┼─────────────────────┼─────────────────┤
│ type             │  const              │ ALL             │
│ possible_keys    │  PRIMARY            │ NULL            │
│ key              │  PRIMARY            │ NULL            │
│ key_len          │  4                  │ NULL            │
│ rows             │  1                  │ 7,713,725       │
│ filtered         │  100%               │ 10%             │
│ Extra            │  NULL               │ Using where     │
└──────────────────┴─────────────────────┴─────────────────┘
```

**Đọc hiểu:**
- `type = const` → tốt nhất! Tìm đúng 1 row qua unique index
- `type = ALL` → tệ nhất! Full Table Scan
- `rows = 1` vs `rows = 7,713,725` → khác biệt kinh hoàng

**Thang đo type (tốt → xấu):**

```
const ►── eq_ref ►── ref ►── range ►── index ►── ALL
✅ best                                          ❌ worst
```

---

## Kết luận

1. Bảng InnoDB = 1 cây B+Tree sắp xếp theo PRIMARY KEY (Clustered Index)
2. Query theo PK = đi theo cây B+Tree = O(log N) = cực nhanh
3. Query theo cột không có index = Full Table Scan = O(N) = cực chậm trên bảng lớn
4. Bảng 7.8M rows: PK lookup 0.002s vs Full Scan 1.2s = **566x chậm hơn**

---

## Production Notes

1. **Luôn có PRIMARY KEY** cho mọi bảng InnoDB. Nếu không có, InnoDB tự tạo hidden 6-byte row ID → bạn không control được, không query được.
2. **PK nên nhỏ và tăng dần** (INT AUTO_INCREMENT hoặc BIGINT). PK lớn (UUID random) → page split → fragmentation → chậm. Sẽ học chi tiết ở Module 6.
3. **PK ảnh hưởng mọi Secondary Index** — vì Secondary Index leaf chứa PK value. PK càng lớn → mọi index càng tốn space.
