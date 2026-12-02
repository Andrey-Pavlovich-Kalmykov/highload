#!/usr/bin/env bash
set -euo pipefail

echo "[hdfs-init] Waiting for NameNode safe mode to leave..."
hdfs dfsadmin -safemode wait

echo "[hdfs-init] Waiting for 3 live DataNodes..."
for i in $(seq 1 30); do
  LIVE_DNS=$(hdfs dfsadmin -report 2>/dev/null | grep -c "Hostname:" || true)
  echo "[hdfs-init] Live DataNodes: ${LIVE_DNS}/3"
  if [ "${LIVE_DNS}" -ge 3 ]; then
    break
  fi
  sleep 2
done

TARGET_PATH="/data/events/events.csv"
if hdfs dfs -test -e "${TARGET_PATH}"; then
  echo "[hdfs-init] ${TARGET_PATH} already exists in HDFS. Skipping generation."
  exit 0
fi

echo "[hdfs-init] Generating >200 MB CSV dataset at /tmp/events.csv..."
awk 'BEGIN {
  srand(42);
  split("view,click,add_to_cart,purchase,refund", types, ",");
  out = "/tmp/events.csv";
  print "event_id,user_id,type,produced_at,amount" > out;
  # ~4,600,000 rows -> ~215 MB
  total_rows = 4600000;
  valid = 0;
  malformed = 0;
  for (i = 1; i <= total_rows; i++) {
    if (i % 1000 == 0) {
      if (i % 2000 == 0) {
        printf "%d,BAD_ROW_MISSING_FIELDS\n", i > out;
      } else {
        printf "%d,%d,purchase,2026-10-05T12:00:00,not_a_number\n", i, int(rand() * 100000) + 1 > out;
      }
      malformed++;
      continue;
    }
    r = rand();
    if (r < 0.55) etype = types[1];
    else if (r < 0.77) etype = types[2];
    else if (r < 0.89) etype = types[3];
    else if (r < 0.97) etype = types[4];
    else etype = types[5];

    uid = int(rand() * 100000) + 1;
    day = int(rand() * 30) + 1;
    hr = int(rand() * 24);
    mn = int(rand() * 60);
    sc = int(rand() * 60);

    if (etype == "view" || etype == "click") {
      amt = 0.00;
    } else if (etype == "add_to_cart") {
      amt = 5.0 + rand() * 195.0;
    } else if (etype == "purchase") {
      amt = 10.0 + rand() * 490.0;
    } else {
      amt = 5.0 + rand() * 145.0;
    }

    printf "%d,%d,%s,2026-10-%02dT%02d:%02d:%02d,%.2f\n", i, uid, etype, day, hr, mn, sc, amt > out;
    valid++;
  }
  close(out);
  printf "[hdfs-init] Generated %s: valid_rows=%d, malformed_rows=%d\n", out, valid, malformed;
}'

ls -lh /tmp/events.csv

echo "[hdfs-init] Uploading to HDFS ${TARGET_PATH}..."
hdfs dfs -mkdir -p /data/events
hdfs dfs -put -f /tmp/events.csv "${TARGET_PATH}"
rm -f /tmp/events.csv
echo "[hdfs-init] Done!"
