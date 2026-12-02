#!/usr/bin/env bash
exec awk -F'\t' '
{
  gsub(/\r$/, "", $0);
  if ($0 == "") next;
  split($2, vals, ",");
  key = $1;
  cnt = vals[1] + 0;
  amt = vals[2] + 0;
  if (key == cur_key) {
    cur_cnt += cnt;
    cur_amt += amt;
  } else {
    if (cur_key != "") {
      printf "%s\t%d,%.2f\n", cur_key, cur_cnt, cur_amt;
    }
    cur_key = key;
    cur_cnt = cnt;
    cur_amt = amt;
  }
}
END {
  if (cur_key != "") {
    printf "%s\t%d,%.2f\n", cur_key, cur_cnt, cur_amt;
  }
}'
