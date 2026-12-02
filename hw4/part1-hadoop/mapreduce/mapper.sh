#!/usr/bin/env bash
exec awk -F',' '
{
  gsub(/\r$/, "", $0);
  if ($0 == "" || $1 == "event_id") next;
  if (NF != 5 || $3 == "") {
    print "reporter:counter:Events,MalformedRows,1" > "/dev/stderr";
    next;
  }
  if ($5 !~ /^-?[0-9]+(\.[0-9]+)?$/) {
    print "reporter:counter:Events,MalformedRows,1" > "/dev/stderr";
    next;
  }
  printf "%s\t1,%.2f\n", $3, $5 + 0;
}'
