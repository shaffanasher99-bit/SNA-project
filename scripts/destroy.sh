#!/usr/bin/env bash
# Tear the platform down
set -e
cd "$(dirname "$0")/../ansible"
ansible-playbook destroy.yml -K
