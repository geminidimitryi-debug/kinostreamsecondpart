#!/usr/bin/env bash
# Запуск сервера KinoStream (macOS / Linux)
cd "$(dirname "$0")"
exec python3 server.py "$@"
