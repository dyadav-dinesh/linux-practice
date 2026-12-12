#!/usr/bin/env bash
# A small job that writes normal output to stdout and problems to stderr.
echo "starting job"
echo "warning: disk usage at 81%" >&2
echo "processing batch 1"
echo "error: batch 2 checksum mismatch" >&2
echo "processing batch 3"
echo "warning: retrying connection to mq-01" >&2
echo "done"
