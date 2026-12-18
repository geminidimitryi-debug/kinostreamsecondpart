@echo off
chcp 65001 >nul
title KinoStream Sync Server
cd /d "%~dp0"
echo Запуск сервера KinoStream...
python server.py %*
if errorlevel 1 goto fail
goto end

:fail
echo.
echo Не удалось запустить сервер. Проверьте, что установлен Python 3.9+ и команда "python" доступна.
echo Если порт 8080 занят другой программой, измените "port" в config.json.
pause

:end
