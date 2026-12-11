#!/usr/bin/env bash
# Destroy, then build again from code (asks for the sudo password once)
set -e
cd "$(dirname "$0")/../ansible"
read -s -p "BECOME (sudo) password: " PW; echo
ansible-playbook destroy.yml -e "ansible_become_password=$PW"
ansible-playbook site.yml    -e "ansible_become_password=$PW"
