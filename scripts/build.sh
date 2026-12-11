#!/usr/bin/env bash
# Build the whole platform from code
set -e
cd "$(dirname "$0")/../ansible"
ansible-playbook site.yml -K
