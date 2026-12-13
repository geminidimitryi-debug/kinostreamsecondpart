import os
import subprocess
import time
from pathlib import Path
import requests

# === НАСТРОЙКИ ===
GITHUB_REPO = os.getenv("GITHUB_REPO", "ТВОЙ_ЛОГИН/KinoStream")
GITHUB_TOKEN = os.getenv("GITHUB_TOKEN", "ТВОЙ_GITHUB_TOKEN")
POLL_INTERVAL_SECONDS = 30

ROOT_DIR = Path(__file__).resolve().parent.parent
RESOLVER_FILE = ROOT_DIR / "KinoStream" / "Services" / "AutoStreamResolver.swift"
REPORTS_FILE = ROOT_DIR / "reports_for_ai.txt"

HEADERS = {
    "Authorization": f"Bearer {GITHUB_TOKEN}",
    "Accept": "application/vnd.github+json",
}


def copy_to_clipboard(text: str):
    try:
        subprocess.run(["clip"], input=text.encode("utf-16le"), check=True)
        print("[BOT] Готовый текст скопирован в буфер обмена! Просто вставь (Ctrl+V) в чат с Gemini.")
    except Exception:
        pass


def fetch_new_reports():
    url = f"https://api.github.com/repos/{GITHUB_REPO}/issues"
    params = {"state": "open", "labels": "user-report", "per_page": 20}
    resp = requests.get(url, headers=HEADERS, params=params, timeout=15)
    resp.raise_for_status()

    pending = []
    for issue in resp.json():
        labels = {lbl["name"] for lbl in issue.get("labels", [])}
        if "collected" not in labels:
            pending.append(issue)
    return pending


def mark_collected(issue_number: int):
    label_url = f"https://api.github.com/repos/{GITHUB_REPO}/issues/{issue_number}/labels"
    requests.post(
        label_url,
        headers=HEADERS,
        json={"labels": ["collected"]},
        timeout=15,
    )


def main():
    print(f"[BOT] Ждём жалобы из {GITHUB_REPO} -> {REPORTS_FILE.name} (каждые {POLL_INTERVAL_SECONDS} сек)...")
    while True:
        try:
            reports = fetch_new_reports()
            if reports:
                swift_code = RESOLVER_FILE.read_text(encoding="utf-8")
                fence = "`" * 3
                blocks = []

                for issue in reports:
                    num = issue["number"]
                    print(f"\n[BOT] Получена жалоба #{num}: {issue['title']}")
                    entry = (
                        f"=== ЖАЛОБА #{num}: {issue['title']} ===\n"
                        f"{issue.get('body', '').strip()}\n"
                    )
                    blocks.append(entry)
                    mark_collected(num)

                combined_reports = "\n\n".join(blocks)

                with REPORTS_FILE.open("a", encoding="utf-8") as f:
                    f.write(combined_reports + "\n\n")

                prompt_for_chat = (
                    "Пришли новые жалобы из KinoStream. Исправь фильтр/логику в AutoStreamResolver.swift:\n\n"
                    f"{combined_reports}\n\n"
                    f"Текущий AutoStreamResolver.swift:\n{fence}swift\n{swift_code}\n{fence}"
                )
                copy_to_clipboard(prompt_for_chat)
                print(f"[BOT] Сохранено в {REPORTS_FILE}")
        except Exception as exc:
            print(f"[BOT] Ошибка: {exc}")

        time.sleep(POLL_INTERVAL_SECONDS)


if __name__ == "__main__":
    main()