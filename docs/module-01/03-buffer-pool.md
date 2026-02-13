# Bài 3: Buffer Pool — Bộ nhớ quan trọng nhất của MySQL

## Buffer Pool là gì?

Buffer Pool là **vùng RAM** mà InnoDB dùng để cache **data pages** và **index pages**.
Mọi thao tác đọc/ghi đều đi qua Buffer Pool — không bao giờ thao tác trực tiếp trên disk.

**Quan trọng: Buffer Pool chỉ thuộc về InnoDB**, không phải của MySQL server chung.
Mỗi storage engine quản lý bộ nhớ riêng:

```
MySQL Server
├── Connection handling, SQL parsing, optimizer   ← chung
│
├── InnoDB Engine
│   └── Buffer Pool (cache DATA + INDEX pages)
│   └── Redo Log Buffer
│   └── Change Buffer
│
├── MyISAM Engine
│   └── Key Buffer (chỉ cache INDEX, không cache data)
│   └── Data đọc qua OS filesystem cache
│
└── Memory Engine
    └── Data nằm hoàn toàn trong RAM (không có disk)
```

| | InnoDB Buffer Pool | MyISAM Key Buffer |
|---|---|---|
| Config | `innodb_buffer_pool_size` | `key_buffer_size` |
| Cache gì? | **Data + Index** | **Chỉ Index** |
| Data cache | Tự quản lý trong Buffer Pool | Nhờ **OS filesystem cache** |
| Kiểm soát | MySQL kiểm soát 100% | Phụ thuộc OS — có thể bị evict bất cứ lúc nào |

**→ InnoDB cho phép bạn kiểm soát hoàn toàn bộ nhớ. MyISAM phụ thuộc OS → performance không ổn định.**

```
Application → Query → Buffer Pool (RAM) → Disk
                          │
                          ├── Page có trong RAM? → đọc từ RAM (nanoseconds)
                          └── Không có? → đọc từ disk (milliseconds) → cache vào RAM
```

## Tốc độ đọc theo từng tầng

| Nguồn | Tốc độ | So sánh |
|---|---|---|
| RAM (Buffer Pool) | ~100 ns | 1x (baseline) |
| SSD | ~100 μs | Chậm hơn 1,000x |
| HDD | ~10 ms | Chậm hơn 100,000x |

**→ Mục tiêu: giữ càng nhiều data trong Buffer Pool càng tốt.**

## Page — đơn vị lưu trữ

- InnoDB đọc/ghi theo **page**, không phải từng row
- Mỗi page = **16 KB** (mặc định)
- 1 page chứa nhiều rows liền kề nhau
- Khi đọc 1 row → InnoDB load cả page chứa row đó vào Buffer Pool

```
Buffer Pool 256MB = 256 * 1024 / 16 = 16,384 pages
```

## Các loại pages trong Buffer Pool

| Metric | Ý nghĩa |
|---|---|
| `pages_total` | Tổng pages trong pool (= pool_size / 16KB) |
| `pages_data` | Pages đang chứa data thật |
| `pages_free` | Pages trống, chưa dùng |
| `pages_dirty` | Pages đã modify trong RAM nhưng chưa ghi disk |
| `pages_misc` | Pages dùng cho internal (lock, adaptive hash index) |

## Hit Rate — metric quan trọng nhất

```
Hit Rate = 1 - (disk_reads / total_read_requests) × 100%
```

| Hit Rate | Đánh giá |
|---|---|
| > 99% | Tốt — hầu hết đọc từ RAM |
| 95% - 99% | Cần chú ý — có thể cần tăng buffer pool |
| < 95% | Nghiêm trọng — quá nhiều disk I/O |

## Dirty Pages

- Khi UPDATE 1 row → page chứa row đó trở thành **dirty page**
- Dirty page nằm trong RAM, chưa ghi xuống disk
- InnoDB **flush dirty pages ở background** (không block query)
- Nếu crash → data trong dirty pages có bị mất? **KHÔNG** — vì đã ghi vào **redo log** (WAL) trước

```
UPDATE row → ghi redo log (disk, sequential) → modify page trong RAM (dirty)
                                                       │
                                              Background flush → ghi page xuống disk
```

## Commands thực hành

### Xem config

```sql
SELECT
  @@innodb_buffer_pool_size / 1024 / 1024 AS buffer_pool_mb,
  @@innodb_buffer_pool_instances AS pool_instances,
  @@innodb_buffer_pool_dump_at_shutdown AS dump_at_shutdown,
  @@innodb_buffer_pool_load_at_startup AS load_at_startup;
```

### Xem trạng thái pages

```sql
SELECT variable_name, variable_value
FROM performance_schema.global_status
WHERE variable_name IN (
  'Innodb_buffer_pool_pages_total',
  'Innodb_buffer_pool_pages_data',
  'Innodb_buffer_pool_pages_free',
  'Innodb_buffer_pool_pages_dirty',
  'Innodb_buffer_pool_read_requests',
  'Innodb_buffer_pool_reads'
)
ORDER BY variable_name;
```

### Tính hit rate

```sql
SELECT ROUND(
  (1 - (
    (SELECT variable_value FROM performance_schema.global_status
     WHERE variable_name = 'Innodb_buffer_pool_reads')
    /
    (SELECT variable_value FROM performance_schema.global_status
     WHERE variable_name = 'Innodb_buffer_pool_read_requests')
  )) * 100, 2
) AS hit_rate_pct;
```

### SHOW ENGINE INNODB STATUS (section quan trọng)

```sql
SHOW ENGINE INNODB STATUS\G
```

Tìm section **BUFFER POOL AND MEMORY**:

```
Buffer pool size   16384            ← tổng pages
Free buffers       14000            ← pages trống
Database pages     2000             ← pages chứa data
Modified db pages  100              ← dirty pages
Buffer pool hit rate 1000 / 1000    ← 100% hit (perfect)
```

**Nếu hit rate < 950 / 1000 → cần tăng `innodb_buffer_pool_size`.**

## Sizing cho production

| Loại server | innodb_buffer_pool_size |
|---|---|
| Dedicated DB server | 70-80% tổng RAM |
| Shared server (DB + App) | 50% tổng RAM |
| Dev/Docker | 256MB - 1GB |

Ví dụ: Server 64GB RAM, dedicated → set **~48GB**.

### Không phải lúc nào cũng cần chứa hết database

Database 200GB, Buffer Pool 48GB → chỉ cache ~24% data.
**Nhưng không sao** — vì thực tế chỉ ~20% data được truy cập thường xuyên (working set).
Buffer Pool cache hot data, cold data đọc từ disk khi cần.

## Tại sao hit rate 100% trong lab nhưng production chỉ 99.x%?

- Lab: data nhỏ (vài MB), Buffer Pool lớn hơn data → mọi thứ nằm trong RAM
- Production: data hàng trăm GB, Buffer Pool không chứa hết → có eviction
- Full table scan (report query) → load cold pages vào → đẩy hot pages ra
- Giải pháp: tách report query sang slave riêng, không ảnh hưởng Buffer Pool master

## Buffer Pool dump/load (warm up)

Khi restart MySQL, Buffer Pool trống → query đầu tiên chậm (cold start).

```
innodb_buffer_pool_dump_at_shutdown = ON   ← shutdown: lưu danh sách pages
innodb_buffer_pool_load_at_startup = ON    ← startup: load lại các pages đó
```

→ Sau restart, Buffer Pool được "hâm nóng" nhanh hơn → giảm cold start impact.
