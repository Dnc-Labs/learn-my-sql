# Bài 6: Crash Recovery — InnoDB vs MyISAM

## Mục tiêu

Hiểu cách InnoDB **bảo vệ data khi MySQL crash** (mất điện, kill process, OOM kill). So sánh với MyISAM để thấy tại sao InnoDB là lựa chọn duy nhất cho production.

---

## Lý thuyết

### Vấn đề: Tại sao crash nguy hiểm?

Khi chạy `UPDATE`, MySQL không ghi thẳng vào disk. Data nằm trong **memory (Buffer Pool)** trước, rồi flush xuống disk sau.

```
App ──► UPDATE ──► Buffer Pool (memory) ──── ✖ CRASH ────► Disk (.ibd file)
                   ✅ data mới                              ❌ data cũ
                   (chưa kịp flush)                         (chưa được update)
```

### InnoDB giải quyết bằng WAL (Write-Ahead Logging)

**Nguyên tắc**: Trước khi thay đổi data, **ghi log trước** (redo log). Log được flush xuống disk **trước** khi báo COMMIT thành công.

```
┌──────────────────────────────────────────────────────┐
│                    InnoDB Write Flow                  │
│                                                       │
│  1. UPDATE balance=5000                               │
│     │                                                 │
│     ▼                                                 │
│  2. Ghi vào Redo Log Buffer (memory)                  │
│     │                                                 │
│     ▼                                                 │
│  3. Flush Redo Log → disk (redo log file)  ← BẮT BUỘC│
│     │                                      trước COMMIT│
│     ▼                                                 │
│  4. COMMIT → trả kết quả cho app ✅                   │
│     │                                                 │
│     ▼ (lúc nào rảnh thì flush)                        │
│  5. Buffer Pool → flush dirty page → .ibd file (disk) │
│     (có thể sau vài giây, vài phút)                   │
└──────────────────────────────────────────────────────┘
```

### Khi crash xảy ra (sau bước 4, trước bước 5):

```
Sau crash, MySQL restart:
┌─────────────────────────────────────────┐
│         InnoDB Crash Recovery           │
│                                          │
│  1. Đọc Redo Log từ disk                │
│     "balance=5000 cho row id=1"         │
│                                          │
│  2. Kiểm tra .ibd file                  │
│     "row id=1 vẫn là balance=1000" (cũ) │
│                                          │
│  3. Apply redo log → cập nhật .ibd      │
│     "balance=1000 → 5000" ✅ RECOVERED!  │
│                                          │
│  4. Đọc Undo Log                        │
│     Rollback transaction chưa commit     │
└─────────────────────────────────────────┘
```

### MyISAM thì sao?

```
MyISAM: KHÔNG có redo log, KHÔNG có undo log

App ──► UPDATE ──► Memory ──── ✖ CRASH ────► Disk (.MYD file)

→ Data mất, KHÔNG THỂ recover
→ Table có thể bị CORRUPT (hỏng cấu trúc)
→ Phải chạy REPAIR TABLE (có thể mất data thêm)
```

### MyISAM corrupt vì 3 file riêng biệt

```
MyISAM lưu 3 file riêng biệt:
┌──────────────┐  ┌──────────────┐  ┌──────────────┐
│  .frm        │  │  .MYD        │  │  .MYI        │
│  (structure) │  │  (data)      │  │  (index)     │
└──────────────┘  └──────────────┘  └──────────────┘

Khi INSERT, MyISAM ghi .MYD trước, rồi update .MYI sau.
Crash giữa chừng → .MYD và .MYI không đồng bộ → CORRUPT!

InnoDB lưu tất cả trong 1 file .ibd + có redo log bảo vệ
→ Crash → redo log replay → luôn nhất quán
```

### So sánh tổng quan

| | InnoDB | MyISAM |
|---|---|---|
| Redo Log (WAL) | ✅ Có | ❌ Không |
| Undo Log | ✅ Có | ❌ Không |
| Crash Recovery | ✅ Tự động, không mất data đã commit | ❌ Có thể mất data, corrupt table |
| Doublewrite Buffer | ✅ Chống partial page write | ❌ Không |
| Thời gian recovery | Vài giây → vài phút | Phải REPAIR TABLE (có thể hàng giờ) |

---

## Thực hành

### Setup

```sql
USE sandbox;

-- Bảng InnoDB
CREATE TABLE crash_innodb (
    id INT PRIMARY KEY,
    data VARCHAR(100)
) ENGINE=InnoDB;

INSERT INTO crash_innodb VALUES (1, 'before crash - InnoDB');

-- Bảng MyISAM
CREATE TABLE crash_myisam (
    id INT PRIMARY KEY,
    data VARCHAR(100)
) ENGINE=MyISAM;

INSERT INTO crash_myisam VALUES (1, 'before crash - MyISAM');
```

### Thí nghiệm 1: Kill đơn giản sau INSERT nhỏ

```sql
INSERT INTO crash_innodb VALUES (2, 'right before kill - InnoDB');
INSERT INTO crash_myisam VALUES (2, 'right before kill - MyISAM');
```

```bash
# Terminal — kill ngay (SIGKILL, không cho shutdown gracefully)
docker kill mysql-master
docker start mysql-master
```

```sql
-- Kiểm tra sau restart
SELECT 'InnoDB' as engine, id, data FROM crash_innodb
UNION ALL
SELECT 'MyISAM' as engine, id, data FROM crash_myisam;
```

> **Kết quả:** Cả 2 bảng còn đủ 2 rows. Data ít nên MySQL kịp flush trước khi bị kill.

---

### Thí nghiệm 2: Kill giữa lúc INSERT lớn (50K rows)

```sql
-- Tạo procedure insert 50K rows
DELIMITER //
CREATE PROCEDURE insert_crash_innodb()
BEGIN
    DECLARE i INT DEFAULT 1;
    WHILE i <= 50000 DO
        INSERT INTO crash_innodb VALUES (i, CONCAT('InnoDB row ', i));
        SET i = i + 1;
    END WHILE;
END //
DELIMITER ;

DELIMITER //
CREATE PROCEDURE insert_crash_myisam()
BEGIN
    DECLARE i INT DEFAULT 1;
    WHILE i <= 50000 DO
        INSERT INTO crash_myisam VALUES (i, CONCAT('MyISAM row ', i));
        SET i = i + 1;
    END WHILE;
END //
DELIMITER ;

-- Reset data
TRUNCATE TABLE crash_innodb;
TRUNCATE TABLE crash_myisam;
```

**Chạy cả 2 procedure đồng thời ở 2 session:**

```sql
-- Session 1:
CALL insert_crash_innodb();

-- Session 2:
CALL insert_crash_myisam();
```

**Kill giữa chừng (2-3 giây sau khi bắt đầu):**

```bash
docker kill mysql-master
docker start mysql-master
```

**Kiểm tra sau restart:**

```sql
SELECT 'InnoDB' as engine, COUNT(*) as rows_count FROM crash_innodb
UNION ALL
SELECT 'MyISAM' as engine, COUNT(*) as rows_count FROM crash_myisam;
```

> **Kết quả:**
> - InnoDB: **1377 rows**
> - MyISAM: **4461 rows**

**Check table integrity:**

```sql
CHECK TABLE crash_innodb;
CHECK TABLE crash_myisam;
```

> **Kết quả InnoDB:** `OK` — hoàn hảo, mọi committed transaction được recover
>
> **Kết quả MyISAM:** `Corrupt`!
> ```
> ⚠ "1 client is using or hasn't closed the table properly"
> ⚠ "Size of datafile is: 120940  Should be: 120912"
> ❌ "Record-count is not ok; is 4462  Should be: 4461"
> ⚠ "Found 4462 key parts. Should be: 4461"
> ❌ "Corrupt"
> ```
>
> **Giải thích:** MyISAM ghi data file (.MYD) và index file (.MYI) riêng biệt. Crash giữa chừng → .MYD có 4462 rows nhưng .MYI chỉ biết 4461 → DATA và INDEX không đồng bộ → CORRUPT!

---

### Thí nghiệm 3: REPAIR TABLE cho MyISAM

```sql
REPAIR TABLE crash_myisam;
SELECT COUNT(*) FROM crash_myisam;
```

> **Kết quả:** Repair thành công, 4462 rows (rebuild index từ data file)

**Vấn đề REPAIR TABLE trong production:**

```
┌────────────────────────────────────────────────┐
│  ⚠ Phải LOCK TABLE toàn bộ thời gian repair   │
│  ⚠ Bảng 100GB → repair mất hàng giờ           │
│  ⚠ Trong lúc repair → app KHÔNG đọc/ghi được  │
│  ⚠ Có thể MẤT DATA (rows bị ghi dở)          │
│  ⚠ Không biết data sau repair có đúng không    │
│                                                 │
│  InnoDB: crash recovery tự động trong vài giây  │
│  → App không biết có crash xảy ra              │
└────────────────────────────────────────────────┘
```

---

## Q&A

### Q1: docker kill vs docker stop khác gì?

**A:**

| Command | Signal | MySQL behavior |
|---------|--------|---------------|
| `docker stop` | SIGTERM | MySQL shutdown **gracefully** — flush buffer pool, close files đàng hoàng |
| `docker kill` | SIGKILL | MySQL bị **tắt ngay lập tức** — như rút điện, không kịp làm gì |

Trong thí nghiệm crash recovery, phải dùng `docker kill` để simulate real crash. `docker stop` không thể hiện được vấn đề vì MySQL có thời gian dọn dẹp.

### Q2: InnoDB có 1377 rows, mất 48623 rows — vậy InnoDB cũng mất data?

**A:** Không! InnoDB **không mất data đã commit**. Trong procedure, mỗi INSERT là 1 auto-commit transaction riêng. 1377 rows đã commit thành công (redo log đã flush). 48623 rows còn lại chưa kịp commit trước khi crash → bị rollback đúng cách. Đây là behavior **đúng** — chỉ bảo toàn data đã commit.

**So sánh:**
- InnoDB: 1377 rows, table **OK**, data nhất quán
- MyISAM: 4461 rows, table **CORRUPT**, data/index không khớp

MyISAM có nhiều rows hơn vì nó ghi trực tiếp ra disk nhanh hơn (không cần redo log), nhưng đổi lại là **không đảm bảo tính nhất quán**.

---

## Production Notes

1. **Luôn dùng InnoDB cho production.** MyISAM chỉ còn dùng cho MySQL system tables (và MySQL 8.0 đã chuyển system tables sang InnoDB).

2. **`innodb_flush_log_at_trx_commit = 1`** (default) đảm bảo redo log flush mỗi commit. Đừng đổi thành 0 hoặc 2 cho hệ thống quan trọng (fintech, e-commerce) — sẽ học chi tiết ở Module 10.

3. **Crash recovery time** phụ thuộc vào kích thước redo log. Redo log lớn hơn → ít checkpoint → write nhanh hơn, nhưng recovery lâu hơn. Thường vài giây đến vài phút.

4. **Doublewrite Buffer**: InnoDB còn có cơ chế chống "partial page write" — khi crash xảy ra giữa lúc ghi 1 page 16KB (chỉ ghi được 8KB), doublewrite buffer cho phép recover page hoàn chỉnh.

5. **Real-world crash ở Vietnam**: Nhiều startup chạy MySQL trên server vật lý ở DC Viettel/FPT. Mất điện DC → MySQL crash → InnoDB tự recover trong 10 giây. Nếu dùng MyISAM → DBA phải thức dậy lúc 3 giờ sáng chạy REPAIR TABLE từng bảng.

---

## Câu hỏi suy ngẫm

### Q1: Nếu crash xảy ra giữa lúc InnoDB đang flush dirty page từ Buffer Pool xuống .ibd file (ghi được 8KB / 16KB), chuyện gì xảy ra? InnoDB xử lý thế nào?

**A:** Đây là vấn đề **partial page write** (torn page). InnoDB dùng **Doublewrite Buffer** để giải quyết:

```
Quy trình ghi page an toàn:
1. Trước khi ghi page vào .ibd file
   → ghi page vào Doublewrite Buffer (vùng đặc biệt trên disk) trước
2. Doublewrite Buffer ghi xong → mới ghi vào .ibd file

Khi crash giữa bước 2:
→ .ibd file có page bị ghi dở (8KB/16KB)
→ InnoDB restart → detect partial page
→ Copy page hoàn chỉnh từ Doublewrite Buffer → ghi lại vào .ibd
→ Sau đó apply redo log bình thường
```

Doublewrite Buffer tốn thêm ~2x write cho mỗi page, nhưng đảm bảo **không bao giờ có partial page** trên disk.

### Q2: Tại sao InnoDB chỉ có 1377 rows mà MyISAM có 4461 rows (MyISAM ghi nhanh hơn 3x)? Điều này có ý nghĩa gì cho performance?

**A:** MyISAM ghi nhanh hơn vì:
- Không cần ghi redo log
- Không cần flush log mỗi commit
- Ghi trực tiếp vào data file

Nhưng đổi lại: **không có crash safety, không có transaction, table-level lock**.

Đây là trade-off kinh điển: **Safety vs Speed**. Trong production, luôn chọn safety. Nếu cần tăng write speed cho InnoDB:
- `innodb_flush_log_at_trx_commit = 2` (chấp nhận mất max 1 giây data khi OS crash)
- Batch INSERT thay vì INSERT từng row
- Dùng SSD/NVMe (giảm latency flush redo log)
