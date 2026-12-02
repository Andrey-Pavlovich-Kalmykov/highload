#!/usr/bin/env python3
"""Fixed-Window Rate Limiter in Redis using INCR + EXPIRE under concurrent load."""
import concurrent.futures
import os
import random
import statistics
import time
import redis


REDIS_HOST = os.getenv("REDIS_HOST", "localhost")
REDIS_PORT = int(os.getenv("REDIS_PORT", "6379"))
TOTAL_REQUESTS = int(os.getenv("TOTAL_REQUESTS", "12000"))
NUM_CLIENTS = int(os.getenv("NUM_CLIENTS", "200"))
RATE_LIMIT = int(os.getenv("RATE_LIMIT", "20"))
WINDOW_SEC = int(os.getenv("WINDOW_SEC", "5"))
CONCURRENCY = int(os.getenv("CONCURRENCY", "16"))


def check_rate_limit(client: redis.Redis, client_id: str, limit: int, window_sec: int) -> tuple[bool, int, float]:
    """Increment counter for current time window; set EXPIRE on first hit."""
    t0 = time.perf_counter()
    bucket = int(time.time() // window_sec)
    key = f"rl:{client_id}:{bucket}"

    count = client.incr(key)
    if count == 1:
        client.expire(key, window_sec)

    elapsed_ms = (time.perf_counter() - t0) * 1000.0
    allowed = count <= limit
    return allowed, count, elapsed_ms


def worker(worker_id: int, num_ops: int, pool: redis.ConnectionPool) -> dict:
    r = redis.Redis(connection_pool=pool)
    rng = random.Random(42 + worker_id)
    allowed_cnt = 0
    blocked_cnt = 0
    latencies = []

    for _ in range(num_ops):
        # Skewed client distribution: 20% hot clients generate 65% of traffic
        if rng.random() < 0.65:
            cid = f"user_{rng.randint(1, max(1, NUM_CLIENTS // 5))}"
        else:
            cid = f"user_{rng.randint(1, NUM_CLIENTS)}"

        allowed, _cnt, lat_ms = check_rate_limit(r, cid, RATE_LIMIT, WINDOW_SEC)
        latencies.append(lat_ms)
        if allowed:
            allowed_cnt += 1
        else:
            blocked_cnt += 1

    return {
        "allowed": allowed_cnt,
        "blocked": blocked_cnt,
        "latencies": latencies,
    }


def main() -> None:
    pool = redis.ConnectionPool(host=REDIS_HOST, port=REDIS_PORT, max_connections=CONCURRENCY + 4, decode_responses=True)
    r = redis.Redis(connection_pool=pool)
    r.ping()

    print(f"=== Redis Rate Limiter Load Test ===")
    print(f"Target: {REDIS_HOST}:{REDIS_PORT} | Requests: {TOTAL_REQUESTS} | Clients: {NUM_CLIENTS} | Limit: {RATE_LIMIT}/{WINDOW_SEC}s | Workers: {CONCURRENCY}")

    ops_per_worker = TOTAL_REQUESTS // CONCURRENCY
    remainder = TOTAL_REQUESTS % CONCURRENCY

    t_start = time.perf_counter()
    all_latencies = []
    total_allowed = 0
    total_blocked = 0

    with concurrent.futures.ThreadPoolExecutor(max_workers=CONCURRENCY) as ex:
        futures = [
            ex.submit(worker, i, ops_per_worker + (1 if i < remainder else 0), pool)
            for i in range(CONCURRENCY)
        ]
        for fut in concurrent.futures.as_completed(futures):
            res = fut.result()
            total_allowed += res["allowed"]
            total_blocked += res["blocked"]
            all_latencies.extend(res["latencies"])

    total_time = time.perf_counter() - t_start
    all_latencies.sort()
    p50 = statistics.median(all_latencies)
    p95 = all_latencies[int(0.95 * len(all_latencies))]
    p99 = all_latencies[int(0.99 * len(all_latencies))]

    print(f"\n--- Load Test Results ---")
    print(f"Total operations : {total_allowed + total_blocked}")
    print(f"Allowed (200 OK) : {total_allowed} ({total_allowed / TOTAL_REQUESTS * 100:.1f}%)")
    print(f"Limited (429)    : {total_blocked} ({total_blocked / TOTAL_REQUESTS * 100:.1f}%)")
    print(f"Elapsed time     : {total_time:.2f} s")
    print(f"Throughput       : {(total_allowed + total_blocked) / total_time:.1f} req/s")
    print(f"Latency (ms)     : p50={p50:.2f} | p95={p95:.2f} | p99={p99:.2f} | max={all_latencies[-1]:.2f}")

    mem_info = r.info("memory")
    pers_info = r.info("persistence")
    stats_info = r.info("stats")
    db_keys = r.dbsize()
    print(f"\n--- Redis Server Stats ---")
    print(f"DB keys (active) : {db_keys}")
    print(f"Used memory      : {mem_info.get('used_memory_human')} / maxmemory={mem_info.get('maxmemory_human')} (policy={mem_info.get('maxmemory_policy')})")
    print(f"AOF enabled      : {bool(pers_info.get('aof_enabled'))} | aof_current_size={pers_info.get('aof_current_size')} bytes")
    print(f"Total commands   : {stats_info.get('total_commands_processed')} | evicted_keys={stats_info.get('evicted_keys')} | expired_keys={stats_info.get('expired_keys')}")


if __name__ == "__main__":
    main()
