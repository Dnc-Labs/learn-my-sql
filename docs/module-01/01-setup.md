# Bài 1: Khởi tạo môi trường

## Kiến trúc Lab

```
┌─────────────────┐     ┌─────────────────┐     ┌─────────────────┐
│  mysql-master   │────▶│  mysql-slave-1   │     │  mysql-slave-2   │
│  port: 3306     │────▶│  port: 3307      │     │  port: 3308      │
│  server_id: 1   │     │  server_id: 2    │     │  server_id: 3    │
│  read/write     │     │  read-only       │     │  read-only       │
└─────────────────┘     └─────────────────┘     └─────────────────┘
        │                        ▲                        ▲
        └────────────────────────┴────────────────────────┘
                        GTID Replication
```

## Commands

```bash
# Start
docker compose up -d

# Stop
docker compose down

# Stop + xóa data (fresh start)
docker compose down -v

# Connect master
docker exec -it mysql-master mysql -uroot -proot123 sandbox

# Connect slave 1
docker exec -it mysql-slave-1 mysql -uroot -proot123 sandbox

# Connect slave 2
docker exec -it mysql-slave-2 mysql -uroot -proot123 sandbox

# Xem logs
docker logs mysql-master
```

## MySQL Workbench connections

| Name | Host | Port | User | Password | Note |
|---|---|---|---|---|---|
| learn-mysql-master | 127.0.0.1 | 3306 | root | root123 | Read/Write |
| learn-mysql-slave1 | 127.0.0.1 | 3307 | root | root123 | Read-only |
| learn-mysql-slave2 | 127.0.0.1 | 3308 | root | root123 | Read-only |

## Config highlights

Xem file `master/my.cnf` và `slave/my.cnf`:

- **GTID replication**: `gtid_mode=ON` — mỗi transaction có ID duy nhất, dễ failover
- **ROW-based binlog**: `binlog_format=ROW` — replicate row changes (an toàn nhất)
- **Slow query log**: `slow_query_log=ON`, `long_query_time=1` — log query chậm hơn 1s
- **Performance Schema**: `performance_schema=ON` — monitoring built-in
