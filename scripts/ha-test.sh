#!/usr/bin/env bash
# Calls the app through the router once a second and prints which pod answered.
# Leave it running while you switch off a node: replies should keep coming.
URL=${1:-http://localhost}
while true; do
  R=$(curl -s -m 2 "$URL" | grep -i "server name" || echo "NO REPLY")
  echo "$(date +%T)  $R"
  sleep 1
done
