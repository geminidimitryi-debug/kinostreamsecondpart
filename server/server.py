#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
KinoStream Sync Server
======================
Лёгкий сервер аккаунтов и синхронизации истории просмотров для KinoStream
(Android / Android TV / iOS / Windows).

Работает на чистом Python 3.9+ (стандартная библиотека), без pip-зависимостей.
База данных — SQLite (файл создаётся автоматически).

Запуск:
    python server.py                 # запустить сервер (создаст БД при первом старте)
    python server.py --init-db       # только создать/проверить базу данных и выйти
    python server.py --config my.json
    python server.py --host 0.0.0.0 --port 8080

Настройки SMTP (Яндекс Почта) находятся в файле config.json рядом с этим файлом:
    smtp.username  — полный адрес ящика, например vasya@yandex.ru
    smtp.password  — ПАРОЛЬ ПРИЛОЖЕНИЯ из Яндекс ID (не обычный пароль от почты!)
    smtp.from_email — адрес отправителя (обычно совпадает с username)
Секретные значения можно положить в соседний файл config.local.json (он в .gitignore
и не попадает в git) — его поля перекрывают config.json.
Эти же значения можно задать переменными окружения:
    KINOSTREAM_SMTP_USER, KINOSTREAM_SMTP_PASSWORD, KINOSTREAM_SMTP_FROM

Пока smtp.username/password не заполнены (или передан флаг --debug-code),
код подтверждения печатается в консоль сервера и возвращается клиенту
в поле debugCode — удобно для проверки без почты.
"""

from __future__ import annotations

import argparse
import hashlib
import hmac
import json
import os
import re
import secrets
import smtplib
import socket
import sqlite3
import ssl
import sys
import threading
import time
from datetime import datetime, timezone
from email.message import EmailMessage
from email.utils import formataddr, make_msgid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import urlparse

BASE_DIR = Path(__file__).resolve().parent
DEFAULT_CONFIG_PATH = BASE_DIR / "config.json"
MAX_BODY_BYTES = 4 * 1024 * 1024
EMAIL_RE = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")
SYNC_ITEM_FIELDS = (
    "contentKey", "normalizedMediaKey", "title", "originalTitle", "year", "rating",
    "genre", "descriptionText", "posterURLString", "backdropURLString", "isSeries",
    "season", "episode", "lastPositionSeconds", "totalDurationSeconds",
    "providerName", "voiceoverName", "lastWatchedAt", "updatedAt",
)

db_lock = threading.RLock()
CONFIG: Dict[str, Any] = {}
DEBUG_CODE_MODE = False


# ----------------------------------------------------------------------------
# Конфигурация
# ----------------------------------------------------------------------------

def _merge_config(cfg: Dict[str, Any], override: Dict[str, Any]) -> None:
    """Рекурсивно накладывает override на cfg (для config.local.json и т.п.)."""
    for key, value in override.items():
        if isinstance(value, dict) and isinstance(cfg.get(key), dict):
            _merge_config(cfg[key], value)
        else:
            cfg[key] = value


def load_config(path: Optional[Path] = None) -> Dict[str, Any]:
    cfg_path = path or DEFAULT_CONFIG_PATH
    cfg: Dict[str, Any] = {}
    if cfg_path.exists():
        with open(cfg_path, "r", encoding="utf-8") as f:
            cfg = json.load(f)
    # Необязательный локальный файл с секретами (почта и т.п.), не попадает в git.
    local_path = cfg_path.parent / "config.local.json"
    if local_path.exists():
        try:
            with open(local_path, "r", encoding="utf-8") as f:
                local_cfg = json.load(f)
            if isinstance(local_cfg, dict):
                _merge_config(cfg, local_cfg)
        except (OSError, ValueError) as exc:
            print(f"[KinoStream] Не удалось прочитать {local_path.name}: {exc}", flush=True)
    smtp = cfg.setdefault("smtp", {})
    smtp.setdefault("host", "smtp.yandex.ru")
    smtp.setdefault("port", 465)
    smtp.setdefault("ssl", True)
    smtp.setdefault("username", "")
    smtp.setdefault("password", "")
    smtp.setdefault("from_email", smtp.get("username", ""))
    smtp.setdefault("from_name", "KinoStream")
    # Переменные окружения имеют приоритет над config.json
    if os.environ.get("KINOSTREAM_SMTP_USER"):
        smtp["username"] = os.environ["KINOSTREAM_SMTP_USER"]
    if os.environ.get("KINOSTREAM_SMTP_PASSWORD"):
        smtp["password"] = os.environ["KINOSTREAM_SMTP_PASSWORD"]
    if os.environ.get("KINOSTREAM_SMTP_FROM"):
        smtp["from_email"] = os.environ["KINOSTREAM_SMTP_FROM"]
    cfg.setdefault("host", "0.0.0.0")
    cfg.setdefault("port", 8080)
    cfg.setdefault("database_path", "data/kinostream.db")
    cfg.setdefault("code_ttl_minutes", 15)
    cfg.setdefault("code_resend_cooldown_seconds", 30)
    cfg.setdefault("public_url", "")
    return cfg


def db_path() -> Path:
    p = Path(CONFIG.get("database_path") or "data/kinostream.db")
    if not p.is_absolute():
        p = BASE_DIR / p
    return p


def connect_db() -> sqlite3.Connection:
    path = db_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(path), timeout=15.0)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("PRAGMA foreign_keys=ON")
    conn.execute("PRAGMA busy_timeout=15000")
    return conn


def init_db() -> None:
    with db_lock:
        conn = connect_db()
        try:
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS users (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    email TEXT NOT NULL UNIQUE,
                    name TEXT NOT NULL DEFAULT '',
                    password_hash TEXT NOT NULL,
                    password_salt TEXT NOT NULL,
                    verified INTEGER NOT NULL DEFAULT 0,
                    created_at INTEGER NOT NULL,
                    verified_at INTEGER
                );

                CREATE TABLE IF NOT EXISTS email_codes (
                    email TEXT PRIMARY KEY,
                    code_hash TEXT NOT NULL,
                    code_salt TEXT NOT NULL,
                    expires_at INTEGER NOT NULL,
                    attempts INTEGER NOT NULL DEFAULT 0,
                    created_at INTEGER NOT NULL,
                    sent_at INTEGER NOT NULL
                );

                CREATE TABLE IF NOT EXISTS sessions (
                    token_hash TEXT PRIMARY KEY,
                    user_id INTEGER NOT NULL,
                    created_at INTEGER NOT NULL,
                    last_seen_at INTEGER NOT NULL,
                    FOREIGN KEY(user_id) REFERENCES users(id) ON DELETE CASCADE
                );

                CREATE TABLE IF NOT EXISTS progress (
                    user_id INTEGER NOT NULL,
                    content_key TEXT NOT NULL,
                    data_json TEXT NOT NULL,
                    updated_at INTEGER NOT NULL,
                    deleted INTEGER NOT NULL DEFAULT 0,
                    deleted_at INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (user_id, content_key),
                    FOREIGN KEY(user_id) REFERENCES users(id) ON DELETE CASCADE
                );

                CREATE INDEX IF NOT EXISTS idx_progress_user ON progress(user_id);
                CREATE INDEX IF NOT EXISTS idx_sessions_user ON sessions(user_id);
                """
            )
            conn.commit()
        finally:
            conn.close()


# ----------------------------------------------------------------------------
# Криптография / утилиты
# ----------------------------------------------------------------------------

def now_ms() -> int:
    return int(time.time() * 1000)


def now_s() -> int:
    return int(time.time())


def hash_password(password: str, salt: str) -> str:
    dk = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), bytes.fromhex(salt), 150_000)
    return dk.hex()


def hash_token(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def hash_code(code: str, salt: str) -> str:
    return hashlib.sha256((salt + ":" + code).encode("utf-8")).hexdigest()


def normalize_email(email: Any) -> str:
    return str(email or "").strip().lower()


def public_user(row: sqlite3.Row) -> Dict[str, Any]:
    return {"id": row["id"], "email": row["email"], "name": row["name"]}


# ----------------------------------------------------------------------------
# Почта (Яндекс SMTP)
# ----------------------------------------------------------------------------

def smtp_configured() -> bool:
    smtp = CONFIG.get("smtp", {})
    user = str(smtp.get("username") or "").strip()
    pwd = str(smtp.get("password") or "").strip()
    if not user or not pwd:
        return False
    if "ВАШ" in user.upper() or "ВАШ" in pwd.upper():
        return False
    return True


def build_code_email(to_email: str, code: str, ttl_minutes: int) -> EmailMessage:
    smtp = CONFIG.get("smtp", {})
    from_email = str(smtp.get("from_email") or smtp.get("username") or "").strip() or str(smtp.get("username") or "")
    from_name = str(smtp.get("from_name") or "KinoStream")
    msg = EmailMessage()
    msg["Subject"] = "KinoStream — код подтверждения"
    msg["From"] = formataddr((from_name, from_email))
    msg["To"] = to_email
    msg["Message-ID"] = make_msgid(domain="kinostream.local")
    msg["Date"] = datetime.now(timezone.utc).strftime("%a, %d %b %Y %H:%M:%S +0000")
    text = (
        "Здравствуйте!\n\n"
        f"Код подтверждения для входа в KinoStream: {code}\n\n"
        f"Код действует {ttl_minutes} минут. Если вы не регистрировались, просто проигнорируйте письмо.\n"
    )
    html = (
        "<div style=\"background:#0d0d12;color:#ffffff;font-family:Arial,sans-serif;padding:28px;border-radius:14px\">"
        "<h2 style=\"margin:0 0 12px;color:#ff8a3d\">KinoStream</h2>"
        "<p style=\"margin:0 0 10px;font-size:15px\">Ваш код подтверждения:</p>"
        f"<div style=\"font-size:34px;font-weight:bold;letter-spacing:8px;color:#ff8a3d;margin:12px 0\">{code}</div>"
        f"<p style=\"margin:12px 0 0;color:#a0a0ad;font-size:13px\">Код действует {ttl_minutes} минут. "
        "Если вы не регистрировались — просто проигнорируйте это письмо.</p></div>"
    )
    msg.set_content(text)
    msg.add_alternative(html, subtype="html")
    return msg


def send_email(to_email: str, msg: EmailMessage) -> None:
    smtp = CONFIG.get("smtp", {})
    host = str(smtp.get("host") or "smtp.yandex.ru")
    port = int(smtp.get("port") or 465)
    username = str(smtp.get("username") or "").strip()
    password = str(smtp.get("password") or "").strip()
    use_ssl = bool(smtp.get("ssl", True))
    context = ssl.create_default_context()
    if use_ssl:
        with smtplib.SMTP_SSL(host, port, timeout=25, context=context) as server:
            server.login(username, password)
            server.send_message(msg)
    else:
        with smtplib.SMTP(host, port, timeout=25) as server:
            server.ehlo()
            server.starttls(context=context)
            server.ehlo()
            server.login(username, password)
            server.send_message(msg)


def deliver_code(email: str, code: str, ttl_minutes: int) -> Tuple[bool, str, bool]:
    """Отправляет код. Возвращает (успех, текст ошибки, debug_режим)."""
    msg = build_code_email(email, code, ttl_minutes)
    if not smtp_configured() or DEBUG_CODE_MODE:
        print(f"[KinoStream] [DEBUG] Код для {email}: {code} (SMTP не настроен или включён --debug-code)", flush=True)
        return True, "", True
    try:
        send_email(email, msg)
        print(f"[KinoStream] Код отправлен на {email}", flush=True)
        return True, "", False
    except Exception as exc:  # noqa: BLE001
        print(f"[KinoStream] Ошибка отправки письма на {email}: {exc}", flush=True)
        return False, f"Не удалось отправить письмо: {exc}", False


# ----------------------------------------------------------------------------
# Бизнес-логика
# ----------------------------------------------------------------------------

class ApiError(Exception):
    def __init__(self, status: int, code: str, message: str = ""):
        super().__init__(message or code)
        self.status = status
        self.code = code
        self.message = message or code


def create_or_update_code(conn: sqlite3.Connection, email: str, ttl_minutes: int, cooldown: int) -> str:
    row = conn.execute("SELECT sent_at FROM email_codes WHERE email = ?", (email,)).fetchone()
    if row is not None:
        elapsed = now_s() - int(row["sent_at"])
        if elapsed < cooldown:
            raise ApiError(429, "send_limit", f"Подождите {cooldown - elapsed} сек. перед повторной отправкой кода")
    code = f"{secrets.randbelow(1_000_000):06d}"
    salt = secrets.token_hex(16)
    conn.execute(
        """
        INSERT INTO email_codes (email, code_hash, code_salt, expires_at, attempts, created_at, sent_at)
        VALUES (?, ?, ?, ?, 0, ?, ?)
        ON CONFLICT(email) DO UPDATE SET
            code_hash = excluded.code_hash,
            code_salt = excluded.code_salt,
            expires_at = excluded.expires_at,
            attempts = 0,
            created_at = excluded.created_at,
            sent_at = excluded.sent_at
        """,
        (email, hash_code(code, salt), salt, now_s() + ttl_minutes * 60, now_s(), now_s()),
    )
    return code


def api_register(body: Dict[str, Any]) -> Dict[str, Any]:
    email = normalize_email(body.get("email"))
    password = str(body.get("password") or "")
    name = str(body.get("name") or "").strip()[:80]
    if not EMAIL_RE.match(email) or len(email) > 200:
        raise ApiError(400, "invalid_email", "Некорректный email")
    if len(password) < 6:
        raise ApiError(400, "weak_password", "Пароль должен быть не короче 6 символов")
    ttl = int(CONFIG.get("code_ttl_minutes", 15))
    cooldown = int(CONFIG.get("code_resend_cooldown_seconds", 30))
    salt = secrets.token_hex(16)
    pwd_hash = hash_password(password, salt)
    with db_lock:
        conn = connect_db()
        try:
            existing = conn.execute("SELECT * FROM users WHERE email = ?", (email,)).fetchone()
            if existing is not None:
                if int(existing["verified"]) == 1:
                    raise ApiError(409, "email_taken", "Этот email уже зарегистрирован — войдите в аккаунт")
                # Пользователь не подтвердил email — обновляем пароль/имя и шлём новый код
                conn.execute(
                    "UPDATE users SET password_hash = ?, password_salt = ?, name = ? WHERE id = ?",
                    (pwd_hash, salt, name or existing["name"], existing["id"]),
                )
            else:
                conn.execute(
                    "INSERT INTO users (email, name, password_hash, password_salt, verified, created_at) VALUES (?, ?, ?, ?, 0, ?)",
                    (email, name, pwd_hash, salt, now_s()),
                )
            code = create_or_update_code(conn, email, ttl, cooldown)
            conn.commit()
        finally:
            conn.close()
    ok, err, debug = deliver_code(email, code, ttl)
    if not ok:
        raise ApiError(502, "mail_failed", err)
    result: Dict[str, Any] = {"status": "code_sent", "email": email, "ttlMinutes": ttl}
    if debug:
        result["debugCode"] = code
    return result


def api_resend(body: Dict[str, Any]) -> Dict[str, Any]:
    email = normalize_email(body.get("email"))
    if not email:
        raise ApiError(400, "invalid_email", "Укажите email")
    ttl = int(CONFIG.get("code_ttl_minutes", 15))
    cooldown = int(CONFIG.get("code_resend_cooldown_seconds", 30))
    with db_lock:
        conn = connect_db()
        try:
            user = conn.execute("SELECT * FROM users WHERE email = ?", (email,)).fetchone()
            if user is None:
                raise ApiError(404, "not_found", "Аккаунт с таким email не найден")
            if int(user["verified"]) == 1:
                raise ApiError(409, "already_verified", "Email уже подтверждён — просто войдите")
            code = create_or_update_code(conn, email, ttl, cooldown)
            conn.commit()
        finally:
            conn.close()
    ok, err, debug = deliver_code(email, code, ttl)
    if not ok:
        raise ApiError(502, "mail_failed", err)
    result: Dict[str, Any] = {"status": "code_sent", "email": email}
    if debug:
        result["debugCode"] = code
    return result


def create_session(conn: sqlite3.Connection, user_id: int) -> str:
    token = secrets.token_urlsafe(32)
    conn.execute(
        "INSERT INTO sessions (token_hash, user_id, created_at, last_seen_at) VALUES (?, ?, ?, ?)",
        (hash_token(token), user_id, now_s(), now_s()),
    )
    return token


def api_verify(body: Dict[str, Any]) -> Dict[str, Any]:
    email = normalize_email(body.get("email"))
    code = str(body.get("code") or "").strip()
    if not email or not code:
        raise ApiError(400, "invalid_request", "Укажите email и код")
    with db_lock:
        conn = connect_db()
        try:
            user = conn.execute("SELECT * FROM users WHERE email = ?", (email,)).fetchone()
            if user is None:
                raise ApiError(404, "not_found", "Аккаунт не найден — зарегистрируйтесь")
            if int(user["verified"]) == 1:
                token = create_session(conn, int(user["id"]))
                conn.commit()
                return {"token": token, "user": public_user(user)}
            row = conn.execute("SELECT * FROM email_codes WHERE email = ?", (email,)).fetchone()
            if row is None:
                raise ApiError(400, "invalid_code", "Код не запрашивался — запросите код заново")
            if now_s() > int(row["expires_at"]):
                raise ApiError(400, "code_expired", "Срок действия кода истёк — запросите новый")
            if int(row["attempts"]) >= 5:
                raise ApiError(429, "too_many_attempts", "Слишком много попыток — запросите новый код")
            expected = str(row["code_hash"])
            actual = hash_code(code, str(row["code_salt"]))
            if not hmac.compare_digest(expected, actual):
                conn.execute("UPDATE email_codes SET attempts = attempts + 1 WHERE email = ?", (email,))
                conn.commit()
                raise ApiError(400, "invalid_code", "Неверный код подтверждения")
            conn.execute("UPDATE users SET verified = 1, verified_at = ? WHERE id = ?", (now_s(), user["id"]))
            conn.execute("DELETE FROM email_codes WHERE email = ?", (email,))
            token = create_session(conn, int(user["id"]))
            conn.commit()
            user = conn.execute("SELECT * FROM users WHERE id = ?", (user["id"],)).fetchone()
            return {"token": token, "user": public_user(user)}
        finally:
            conn.close()


def api_login(body: Dict[str, Any]) -> Dict[str, Any]:
    email = normalize_email(body.get("email"))
    password = str(body.get("password") or "")
    if not email or not password:
        raise ApiError(400, "invalid_request", "Укажите email и пароль")
    with db_lock:
        conn = connect_db()
        try:
            user = conn.execute("SELECT * FROM users WHERE email = ?", (email,)).fetchone()
            if user is None:
                raise ApiError(401, "invalid_credentials", "Неверный email или пароль")
            actual = hash_password(password, str(user["password_salt"]))
            if not hmac.compare_digest(str(user["password_hash"]), actual):
                raise ApiError(401, "invalid_credentials", "Неверный email или пароль")
            if int(user["verified"]) != 1:
                raise ApiError(403, "not_verified", "Email не подтверждён — введите код из письма (или запросите код заново)")
            token = create_session(conn, int(user["id"]))
            conn.commit()
            return {"token": token, "user": public_user(user)}
        finally:
            conn.close()


def auth_user(conn: sqlite3.Connection, headers: Any) -> sqlite3.Row:
    auth = headers.get("Authorization") or ""
    if not auth.lower().startswith("bearer "):
        raise ApiError(401, "unauthorized", "Требуется авторизация")
    token = auth[7:].strip()
    if not token:
        raise ApiError(401, "unauthorized", "Требуется авторизация")
    row = conn.execute(
        "SELECT u.* FROM sessions s JOIN users u ON u.id = s.user_id WHERE s.token_hash = ?",
        (hash_token(token),),
    ).fetchone()
    if row is None:
        raise ApiError(401, "unauthorized", "Сессия истекла — войдите заново")
    conn.execute("UPDATE sessions SET last_seen_at = ? WHERE token_hash = ?", (now_s(), hash_token(token)))
    return row


def api_logout(headers: Any) -> Dict[str, Any]:
    auth = headers.get("Authorization") or ""
    if auth.lower().startswith("bearer "):
        token = auth[7:].strip()
        if token:
            with db_lock:
                conn = connect_db()
                try:
                    conn.execute("DELETE FROM sessions WHERE token_hash = ?", (hash_token(token),))
                    conn.commit()
                finally:
                    conn.close()
    return {"ok": True}


def sanitize_sync_item(raw: Any) -> Optional[Dict[str, Any]]:
    if not isinstance(raw, dict):
        return None
    key = str(raw.get("contentKey") or "").strip()
    title = str(raw.get("title") or "").strip()
    if not key or not title or len(key) > 300 or len(title) > 500:
        return None
    out: Dict[str, Any] = {}
    for field in SYNC_ITEM_FIELDS:
        if field in raw:
            out[field] = raw[field]
    out["contentKey"] = key
    out["title"] = title
    out["normalizedMediaKey"] = str(raw.get("normalizedMediaKey") or key)[:300]
    out["originalTitle"] = str(raw.get("originalTitle") or "")[:500]
    out["year"] = str(raw.get("year") or "—")[:20]
    out["genre"] = str(raw.get("genre") or "")[:300]
    out["descriptionText"] = str(raw.get("descriptionText") or "")[:4000]
    for opt_field in ("posterURLString", "backdropURLString"):
        val = raw.get(opt_field)
        out[opt_field] = str(val)[:1500] if val not in (None, "") else None
    out["providerName"] = str(raw.get("providerName") or "")[:200]
    out["voiceoverName"] = str(raw.get("voiceoverName") or "")[:200]
    try:
        out["rating"] = float(raw.get("rating", 7.5))
    except (TypeError, ValueError):
        out["rating"] = 7.5
    out["isSeries"] = bool(raw.get("isSeries", False))
    for int_field, default in (("season", 1), ("episode", 1)):
        try:
            out[int_field] = max(1, int(raw.get(int_field, default)))
        except (TypeError, ValueError):
            out[int_field] = default
    for num_field in ("lastPositionSeconds", "totalDurationSeconds"):
        try:
            out[num_field] = max(0.0, float(raw.get(num_field, 0.0)))
        except (TypeError, ValueError):
            out[num_field] = 0.0
    try:
        last_watched = int(float(raw.get("lastWatchedAt", 0)))
    except (TypeError, ValueError):
        last_watched = 0
    if last_watched <= 0:
        last_watched = now_ms()
    try:
        updated = int(float(raw.get("updatedAt", last_watched)))
    except (TypeError, ValueError):
        updated = last_watched
    if updated <= 0:
        updated = last_watched
    out["lastWatchedAt"] = last_watched
    out["updatedAt"] = updated
    return out


def api_sync(conn: sqlite3.Connection, user: sqlite3.Row, body: Dict[str, Any]) -> Dict[str, Any]:
    user_id = int(user["id"])
    raw_items = body.get("items") if isinstance(body.get("items"), list) else []
    raw_deleted = body.get("deleted") if isinstance(body.get("deleted"), list) else []

    items: List[Dict[str, Any]] = []
    for raw in raw_items[:5000]:
        clean = sanitize_sync_item(raw)
        if clean is not None:
            items.append(clean)

    tombstones: List[Tuple[str, int]] = []
    for raw in raw_deleted[:5000]:
        if not isinstance(raw, dict):
            continue
        key = str(raw.get("contentKey") or "").strip()
        if not key or len(key) > 300:
            continue
        try:
            deleted_at = int(float(raw.get("deletedAt", 0)))
        except (TypeError, ValueError):
            deleted_at = 0
        if deleted_at <= 0:
            deleted_at = now_ms()
        tombstones.append((key, deleted_at))

    with db_lock:
        try:
            # 1. Применяем удаления клиента (побеждают, если удаление не старше записи)
            for key, deleted_at in tombstones:
                row = conn.execute(
                    "SELECT updated_at, deleted FROM progress WHERE user_id = ? AND content_key = ?",
                    (user_id, key),
                ).fetchone()
                if row is None:
                    conn.execute(
                        "INSERT INTO progress (user_id, content_key, data_json, updated_at, deleted, deleted_at) VALUES (?, ?, ?, ?, 1, ?)",
                        (user_id, key, "{}", deleted_at, deleted_at),
                    )
                else:
                    existing_updated = int(row["updated_at"])
                    if deleted_at >= existing_updated:
                        conn.execute(
                            "UPDATE progress SET deleted = 1, deleted_at = ?, updated_at = ? WHERE user_id = ? AND content_key = ?",
                            (deleted_at, deleted_at, user_id, key),
                        )
            # 2. Применяем элементы клиента (last-write-wins по updatedAt; удаление новее — не воскрешаем)
            for item in items:
                key = item["contentKey"]
                updated_at = int(item["updatedAt"])
                row = conn.execute(
                    "SELECT updated_at, deleted, deleted_at FROM progress WHERE user_id = ? AND content_key = ?",
                    (user_id, key),
                ).fetchone()
                if row is None:
                    conn.execute(
                        "INSERT INTO progress (user_id, content_key, data_json, updated_at, deleted, deleted_at) VALUES (?, ?, ?, ?, 0, 0)",
                        (user_id, key, json.dumps(item, ensure_ascii=False), updated_at),
                    )
                else:
                    if int(row["deleted"]) == 1 and int(row["deleted_at"]) >= updated_at:
                        continue
                    if updated_at >= int(row["updated_at"]):
                        conn.execute(
                            "UPDATE progress SET data_json = ?, updated_at = ?, deleted = 0, deleted_at = 0 WHERE user_id = ? AND content_key = ?",
                            (json.dumps(item, ensure_ascii=False), updated_at, user_id, key),
                        )
            conn.commit()

            # 3. Возвращаем полное состояние пользователя
            result_items: List[Dict[str, Any]] = []
            result_deleted: List[Dict[str, Any]] = []
            rows = conn.execute(
                "SELECT content_key, data_json, updated_at, deleted, deleted_at FROM progress WHERE user_id = ?",
                (user_id,),
            ).fetchall()
            for row in rows:
                if int(row["deleted"]) == 1:
                    result_deleted.append({"contentKey": row["content_key"], "deletedAt": int(row["deleted_at"])})
                else:
                    try:
                        data = json.loads(row["data_json"])
                    except (TypeError, ValueError):
                        continue
                    if not isinstance(data, dict):
                        continue
                    data["contentKey"] = row["content_key"]
                    data["updatedAt"] = int(row["updated_at"])
                    result_items.append(data)
            result_items.sort(key=lambda x: int(x.get("lastWatchedAt") or 0), reverse=True)
            return {"items": result_items, "deleted": result_deleted, "serverTime": now_ms()}
        finally:
            conn.close()


# ----------------------------------------------------------------------------
# HTTP-слой
# ----------------------------------------------------------------------------

class Handler(BaseHTTPRequestHandler):
    server_version = "KinoStreamSync/1.0"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt: str, *args: Any) -> None:  # noqa: A003
        ts = datetime.now().strftime("%H:%M:%S")
        sys.stdout.write(f"[{ts}] {self.address_string()} {fmt % args}\n")
        sys.stdout.flush()

    # -- helpers --
    def _send_json(self, status: int, payload: Dict[str, Any]) -> None:
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, Authorization")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def _read_json(self) -> Dict[str, Any]:
        try:
            length = int(self.headers.get("Content-Length") or "0")
        except ValueError:
            length = 0
        if length <= 0:
            return {}
        if length > MAX_BODY_BYTES:
            raise ApiError(413, "too_large", "Слишком большой запрос")
        raw = self.rfile.read(length)
        try:
            parsed = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, ValueError):
            raise ApiError(400, "invalid_json", "Некорректный JSON")
        if not isinstance(parsed, dict):
            raise ApiError(400, "invalid_json", "Ожидался JSON-объект")
        return parsed

    def _handle(self, method: str) -> None:
        parsed = urlparse(self.path)
        path = parsed.path.rstrip("/") or "/"
        try:
            if method == "OPTIONS":
                self._send_json(200, {"ok": True})
                return
            if method == "GET" and path in ("/", "/api/health"):
                self._send_json(200, {
                    "ok": True,
                    "service": "kinostream-sync",
                    "version": "1.0",
                    "smtpConfigured": smtp_configured() and not DEBUG_CODE_MODE,
                    "time": now_ms(),
                })
                return
            if method == "GET" and path == "/api/me":
                with db_lock:
                    conn = connect_db()
                    try:
                        user = auth_user(conn, self.headers)
                        conn.commit()
                        self._send_json(200, {"user": public_user(user)})
                    finally:
                        conn.close()
                return
            if method != "POST":
                raise ApiError(404, "not_found", "Метод не найден")

            body = self._read_json()
            if path == "/api/auth/register":
                self._send_json(200, api_register(body))
            elif path == "/api/auth/resend":
                self._send_json(200, api_resend(body))
            elif path == "/api/auth/verify":
                self._send_json(200, api_verify(body))
            elif path == "/api/auth/login":
                self._send_json(200, api_login(body))
            elif path == "/api/auth/logout":
                self._send_json(200, api_logout(self.headers))
            elif path == "/api/sync":
                with db_lock:
                    conn = connect_db()
                    try:
                        user = auth_user(conn, self.headers)
                        result = api_sync(conn, user, body)
                        self._send_json(200, result)
                    finally:
                        conn.close()
            else:
                raise ApiError(404, "not_found", "Неизвестный метод API")
        except ApiError as err:
            self._send_json(err.status, {"error": err.code, "message": err.message})
        except Exception as exc:  # noqa: BLE001
            print(f"[KinoStream] Внутренняя ошибка: {exc!r}", flush=True)
            self._send_json(500, {"error": "server_error", "message": "Внутренняя ошибка сервера"})

    def do_GET(self) -> None:  # noqa: N802
        self._handle("GET")

    def do_POST(self) -> None:  # noqa: N802
        self._handle("POST")

    def do_OPTIONS(self) -> None:  # noqa: N802
        self._handle("OPTIONS")


def detect_local_ips() -> List[str]:
    """Возвращает IPv4-адреса этого компьютера в локальной сети (для адреса сервера в приложениях)."""
    ips: List[str] = []

    def add(ip: str) -> None:
        if ip and not ip.startswith("127.") and not ip.startswith("169.254.") and ip not in ips:
            ips.append(ip)

    # Основной сетевой интерфейс (UDP-connect пакетов не отправляет).
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            sock.connect(("8.8.8.8", 80))
            add(sock.getsockname()[0])
        finally:
            sock.close()
    except OSError:
        pass
    # Остальные адреса (Wi-Fi, Ethernet, Tailscale и т.п.).
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            add(str(info[4][0]))
    except OSError:
        pass
    # Адреса Tailscale (диапазон 100.64.0.0/10) — они работают из любой сети, ставим их первыми.
    ips.sort(key=lambda ip: 0 if is_tailscale_ip(ip) else 1)
    return ips


def is_tailscale_ip(ip: str) -> bool:
    """True для адреса Tailscale из диапазона 100.64.0.0/10."""
    parts = ip.split(".")
    if len(parts) != 4 or not all(p.isdigit() for p in parts):
        return False
    a, b = int(parts[0]), int(parts[1])
    return a == 100 and 64 <= b <= 127


def main() -> None:
    global CONFIG, DEBUG_CODE_MODE
    parser = argparse.ArgumentParser(description="KinoStream Sync Server")
    parser.add_argument("--config", default=str(DEFAULT_CONFIG_PATH), help="Путь к config.json")
    parser.add_argument("--host", default=None, help="Адрес прослушивания (по умолчанию из config.json)")
    parser.add_argument("--port", type=int, default=None, help="Порт (по умолчанию из config.json)")
    parser.add_argument("--init-db", action="store_true", help="Только создать базу данных и выйти")
    parser.add_argument("--debug-code", action="store_true", help="Не отправлять письма, а печатать код в консоль")
    args = parser.parse_args()

    CONFIG = load_config(Path(args.config))
    DEBUG_CODE_MODE = bool(args.debug_code)
    if args.host:
        CONFIG["host"] = args.host
    if args.port:
        CONFIG["port"] = args.port

    init_db()
    print(f"[KinoStream] База данных готова: {db_path()}", flush=True)
    if args.init_db:
        return

    if not smtp_configured() or DEBUG_CODE_MODE:
        print(
            "[KinoStream] ВНИМАНИЕ: SMTP Яндекса не настроен (или включён --debug-code).\n"
            "            Коды подтверждения будут печататься здесь и возвращаться в поле debugCode.\n"
            "            Впишите логин и пароль приложения Яндекса в server/config.json -> smtp.username / smtp.password.",
            flush=True,
        )
    else:
        print(f"[KinoStream] SMTP: {CONFIG['smtp'].get('host')}:{CONFIG['smtp'].get('port')} от {CONFIG['smtp'].get('username')}", flush=True)

    host = str(CONFIG.get("host") or "0.0.0.0")
    port = int(CONFIG.get("port") or 8080)
    ThreadingHTTPServer.allow_reuse_address = True
    try:
        httpd = ThreadingHTTPServer((host, port), Handler)
    except OSError as exc:
        print(f"[KinoStream] Не удалось открыть порт {port}: {exc}", flush=True)
        print(
            f"            Возможно, порт {port} уже занят другой программой (например, сайтом).\n"
            f"            Измените \"port\" в config.json на другой (например, 8090) и запустите сервер снова,\n"
            f"            а в приложениях укажите адрес с этим портом: http://IP:8090.",
            flush=True,
        )
        raise SystemExit(1)
    print("[KinoStream] Сервер запущен.", flush=True)
    if host in ("0.0.0.0", "::", ""):
        ips = detect_local_ips()
        if ips:
            print("[KinoStream] Адрес для приложений (Настройки -> Аккаунт и синхронизация -> Адрес сервера):", flush=True)
            for ip in ips:
                if is_tailscale_ip(ip):
                    print(f"           http://{ip}:{port}   <- Tailscale: работает из любой сети (если Tailscale включён)", flush=True)
                else:
                    print(f"           http://{ip}:{port}   <- только домашняя Wi-Fi / локальная сеть", flush=True)
        else:
            print("[KinoStream] Не удалось определить IP автоматически. Введите в командной строке ipconfig и возьмите IPv4-адрес.", flush=True)
    else:
        print(f"[KinoStream] Адрес сервера: http://{host}:{port}", flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\n[KinoStream] Остановка сервера...", flush=True)
    finally:
        httpd.server_close()


if __name__ == "__main__":
    main()
