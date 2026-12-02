# HW4: Большие данные и NoSQL (Hadoop, ClickHouse, Redis)

Репозиторий содержит три независимые части, каждая из которых разворачивается через `docker compose up` с автоматической инициализацией данных, схем и пользователей.

```text
hw4/
├── part1-hadoop/        # HDFS (1 NameNode + 3 DataNode) + YARN + MapReduce Streaming
├── part2-clickhouse/    # ClickHouse 24.8 + initdb (схема, analyst_ro, 10M строк) + queries.sql
├── part3-redis/         # Redis 7.4 (AOF + volatile-ttl) + нагрузочный rate limiter
├── screenshots/         # По 3 скриншота для каждой части
└── README.md
```

---

## Часть 1. Hadoop и MapReduce

### Архитектура и выбор параметров
Развёрнут кластер на базе `apache/hadoop:3.4.1`: `namenode`, `datanode1`, `datanode2`, `datanode3`, `resourcemanager`, `nodemanager` и одноразовый init-сервис `hdfs-init`.

- **`dfs.replication = 3`**: при 3 DataNode каждый блок данных хранится на всех трёх узлах, что обеспечивает отказоустойчивость при выходе из строя до двух узлов и максимальную локальность данных для Map-задач.
- **`dfs.blocksize = 16777216` (16 МиБ)**: уменьшенный размер блока (вместо стандартных 128 МиБ) позволяет наглядно разбить файл размером ~209 МБ на **13 блоков** и распределить их по DataNode.
- **`dfs.namenode.heartbeat.recheck-interval = 5000` и `dfs.heartbeat.interval = 2`**: ускоряют детектирование отказавшего DataNode (~30 секунд вместо ~10.5 минут по умолчанию) для воспроизводимости эксперимента с отказоустойчивостью.

### Запуск
```bash
cd part1-hadoop
docker compose up -d
docker logs -f hadoop-hdfs-init   # дождаться генерации ~209 МБ CSV и загрузки в /data/events/events.csv
```

### 1–2. Генерация данных и проверка блоков (`hdfs fsck`)
Сервис `hdfs-init` генерирует 4 600 000 строк (`209 058 164` байт, включая `4 600` намеренно битых строк для проверки счетчика) и загружает файл в `/data/events/events.csv`.

```bash
docker exec hadoop-namenode hdfs fsck /data/events/events.csv -files -blocks -locations
```
Файл разбился на **13 блоков** (12 блоков по 16 МиБ + 1 хвостовой блок 7.37 МиБ), каждый блок имеет `Live_repl=3` на всех трёх DataNode.

![HDFS fsck blocks and locations](screenshots/part1_1_fsck_blocks.png)

### 3–4. MapReduce Streaming и сравнение с Combiner
Задача реализована на Hadoop Streaming (`mapreduce/mapper.sh` + `mapreduce/reducer.sh` на GNU Awk):
- `mapper.sh` парсит CSV, пропускает заголовок, а битые строки (неверное число колонок или нечисловой `amount`) отправляет в пользовательский счетчик `reporter:counter:Events,MalformedRows,1`.
- `reducer.sh` ассоциативно и коммутативно суммирует `(count, amount)` по ключу `event_type`, поэтому используется и как `-combiner`, и как `-reducer`.

**Запуск без combiner и с combiner:**
```bash
# Без combiner
docker exec hadoop-namenode hadoop jar /opt/hadoop/share/hadoop/tools/lib/hadoop-streaming-3.4.1.jar \
  -files /opt/mapreduce/mapper.sh,/opt/mapreduce/reducer.sh \
  -mapper mapper.sh -reducer reducer.sh \
  -input /data/events/events.csv -output /data/output/no_combiner

# С combiner
docker exec hadoop-namenode hadoop jar /opt/hadoop/share/hadoop/tools/lib/hadoop-streaming-3.4.1.jar \
  -files /opt/mapreduce/mapper.sh,/opt/mapreduce/reducer.sh \
  -mapper mapper.sh -combiner reducer.sh -reducer reducer.sh \
  -input /data/events/events.csv -output /data/output/with_combiner
```

| Метрика | Без Combiner | С Combiner | Разница |
| :--- | ---: | ---: | :--- |
| `Map output records` | 4 595 400 | 4 595 400 | Одинаково |
| `Combine input records` | 0 | 4 595 400 | Агрегация на стороне Map |
| `Combine output records` | 0 | 65 | 13 мапперов × 5 типов событий |
| `Reduce input records` | 4 595 400 | 65 | **−99.9986%** (в 70 698 раз меньше) |
| `Reduce shuffle bytes` | 72 618 220 B | 1 662 B | **−99.9977%** сетевого трафика |
| `Events.MalformedRows` | 4 600 | 4 600 | Все битые строки учтены |

**Объяснение разницы:** без combiner каждая из 4 595 400 записей после Map передаётся по сети на фазу Shuffle & Sort и поступает на вход Reducer. При включённом combiner локальная пре-агрегация выполняется внутри каждого Map-таска (до отправки по сети), сжимая миллионы записей до `13 × 5 = 65` промежуточных сумм. Результат вычислений при этом полностью идентичен.

![MapReduce Combiner comparison](screenshots/part1_2_combiner_comparison.png)

### 5. Эксперимент с отказом и восстановлением DataNode

**Гипотеза перед экспериментом:**
При `dfs.replication = 3` остановка одного из трёх DataNode (`hadoop-datanode3`) приведёт к тому, что NameNode после истечения heartbeat-таймаута пометит узел как Dead. В отчёте `hdfs fsck` все 13 блоков перейдут в состояние `Under-replicated blocks: 13 (100.0 %)` с `Live_repl=2`, но при этом `Missing blocks` останется `0`, так как по две реплики каждого блока сохранятся на `datanode1` и `datanode2`. Чтение файла и запуск MapReduce-задачи продолжат работать без ошибок. После обратного запуска `datanode3` и отправки block report репликация вернётся к `Live_repl=3` и `Under-replicated blocks: 0`.

**Результаты эксперимента:**
1. После `docker stop hadoop-datanode3` и ожидания heartbeat-таймаута `fsck` показал `Number of data-nodes: 2`, `Live_repl=2`, `Under-replicated blocks: 13 (100.0 %)`, `Missing blocks: 0`, `Status: HEALTHY`.
2. Чтение файла (`hdfs dfs -cat /data/events/events.csv | head`) и MapReduce-задача (`EventsAgg_DegradedDN`) успешно отработали на оставшихся двух DataNode (`MalformedRows=4600`).
3. После `docker start hadoop-datanode3` узел переподключился к NameNode, и `fsck` снова показал `Number of data-nodes: 3`, `Live_repl=3`, `Under-replicated blocks: 0 (0.0 %)`. Гипотеза полностью подтвердилась.

![DataNode failover and recovery](screenshots/part1_3_datanode_failover.png)

---

## Часть 2. ClickHouse

### Настройка и схема данных
- Образ: `clickhouse/clickhouse-server:24.8` (фиксированная версия), именованный volume `clickhouse_data:/var/lib/clickhouse`, порты `8123` и `9000`.
- Пароль пользователя `default` задан непустым через `CLICKHOUSE_PASSWORD`.
- Init-скрипты смонтированы в `/docker-entrypoint-initdb.d`:
  - `01_schema.sql`: таблица `default.events` на движке `MergeTree`, `PARTITION BY toYYYYMM(event_time)` (партиционирование по месяцам для эффективного partition pruning), `ORDER BY (event_type, country, event_time, user_id)` — выбран такой ключ сортировки, чтобы эффективно обслуживать фильтрацию по `event_type` (запрос `b`) и группировки по `event_type`, `country`, `event_time` (запросы `a` и `c`).
  - `02_users.sql`: создан профиль `analyst_ro_profile` (`readonly = 1`, `max_memory_usage = 2147483648`, `max_execution_time = 30`), пользователь `analyst_ro` с SHA-256 хешем пароля (`IDENTIFIED WITH sha256_hash`), права `SELECT ON default.events` и квота `100` запросов в час.
  - `03_seed.sql`: генерация `10 000 000` строк через `numbers(10000000)` за 3 месяца (`2026-09-01` — `2026-11-29`), `user_id` в диапазоне `1..100 000` (со степенным перекосом), неравномерные веса `event_type`, логнормальное распределение `amount` (через `exp(3.5 + 1.1 * randNormal(0, 1))`, для `view` и `click` равно `0`).

### Запуск и проверка запросов
```bash
cd part2-clickhouse
docker compose up -d
# Выполнение аналитических запросов от имени analyst_ro:
docker exec -i clickhouse-hw4 clickhouse-client --user analyst_ro --password "AnalystRoPass2026!" --multiquery < queries.sql
```

**Запрос (a):** число событий по `event_type` и `toStartOfHour(event_time)` (+ проверка запрета `CREATE TABLE` для `analyst_ro`):

![ClickHouse Query A](screenshots/part2_1_query_a_hourly.png)

**Запрос (b):** топ-10 пользователей по сумме `amount` среди `purchase`:

![ClickHouse Query B](screenshots/part2_2_query_b_top_users.png)

**Запрос (c):** `quantiles(0.5, 0.9, 0.99)(amount)` по странам:

![ClickHouse Query C](screenshots/part2_3_query_c_quantiles.png)

---

## Часть 3. Redis

### Конфигурация и выбор политики вытеснения
Развёрнут `redis:7.4-alpine` с конфигурацией `part3-redis/redis.conf`:
- `appendonly yes`, `appendfsync everysec` — включён AOF-журнал для персистентности с минимальным влиянием на задержки.
- `maxmemory 64mb` — жёсткий лимит памяти.
- **`maxmemory-policy volatile-ttl`**: для сценария rate limiter каждый ключ (`rl:<client_id>:<bucket>`) создаётся с конечным TTL (размер окна). Политика `volatile-ttl` при нехватке памяти вытесняет в первую очередь ключи с наименьшим оставшимся временем жизни (то есть завершающиеся окна), сохраняя актуальные счётчики текущих окон.

### Сценарий: Rate Limiter на `INCR` + `EXPIRE`
Сервис `loadgen` (`part3-redis/loadgen/rate_limiter_load.py`) в 16 потоках выполняет **12 000** конкурентных запросов от 200 клиентов (с перекосом трафика на горячих клиентов) при лимите `20 запросов / 5 секунд` на клиента:
- `INCR rl:<client_id>:<bucket>` атомарно увеличивает счётчик окна.
- При `count == 1` выставляется `EXPIRE key 5`.
- Если `count <= 20` — запрос пропускается (`200 OK`), иначе отклоняется (`429 Too Many Requests`).

### Запуск
```bash
cd part3-redis
docker compose up --build -d
docker logs -f redis-loadgen
```

### Результаты нагрузочного тестирования
- Выполнено `12 000` операций за `1.09 с` (**10 983.8 req/s**).
- Пропущено: `3 771` (`31.4%`), ограничено: `8 229` (`68.6%`).
- Задержки: `p50 = 1.09 ms`, `p95 = 3.83 ms`, `p99 = 5.67 ms`, `max = 10.35 ms`.
- Redis: `aof_enabled: 1` (`621 528` байт), `used_memory: 1.12M / 64.00M`, `evicted_keys: 0`.

![Redis Load Test Results](screenshots/part3_1_load_results.png)

![Redis INFO Persistence and Memory](screenshots/part3_2_redis_info.png)

![Redis Throughput and Latency Dashboard](screenshots/part3_3_latency_chart.png)
