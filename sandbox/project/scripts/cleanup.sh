#!/usr/bin/env bash
# TODO: make retention configurable
find /tmp/app -mtime +7 -delete
