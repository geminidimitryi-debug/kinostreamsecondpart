@echo off
chcp 65001 >nul
cd /d "%~dp0"
echo Запуск сервера KinoStream...
python server.py %*
if errorlevel 1 (
  echo.
  echo Не удалось запустить. Проверьте, что установлен Python 3.9+ и команда "python" доступна.
  pause
)
