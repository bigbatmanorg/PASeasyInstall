#!/bin/sh
# SSH_ASKPASS helper: prints labPassword from the repository's .env (four levels above this folder).
repo=$(cd "$(dirname "$0")/../../../.." && pwd)
grep '^labPassword=' "$repo/.env" | cut -d= -f2- | tr -d '\r'
