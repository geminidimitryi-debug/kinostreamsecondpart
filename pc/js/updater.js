// Проверка и установка обновлений KinoStream для ПК (Windows) из GitHub Releases.
(function () {
  'use strict';

  function createUpdateOverlay(info) {
    if (document.getElementById('ksUpdateOverlay')) return;
    const remote = info.remote || {};
    const local = info.local || {};

    const overlay = document.createElement('div');
    overlay.id = 'ksUpdateOverlay';
    overlay.className = 'overlay update-overlay';

    const card = document.createElement('div');
    card.className = 'update-sheet';

    const icon = document.createElement('div');
    icon.className = 'update-icon';
    icon.textContent = '↻';

    const title = document.createElement('div');
    title.className = 'update-title';
    title.textContent = 'Доступно обновление ' + (remote.versionName || '');

    const meta = document.createElement('div');
    meta.className = 'update-meta';
    meta.textContent = 'Установлена: ' + (local.versionName || '—') +
      (remote.sha ? '  •  Сборка: ' + remote.sha : '');

    card.appendChild(icon);
    card.appendChild(title);
    card.appendChild(meta);

    if (remote.notes) {
      const notes = document.createElement('div');
      notes.className = 'update-notes';
      notes.textContent = remote.notes;
      card.appendChild(notes);
    }

    const progressWrap = document.createElement('div');
    progressWrap.className = 'update-progress-wrap hidden';
    const progressTrack = document.createElement('div');
    progressTrack.className = 'update-progress-track';
    const progressFill = document.createElement('div');
    progressFill.className = 'update-progress-fill';
    progressTrack.appendChild(progressFill);
    const progressText = document.createElement('div');
    progressText.className = 'update-progress-text';
    progressText.textContent = 'Подготовка загрузки…';
    progressWrap.appendChild(progressTrack);
    progressWrap.appendChild(progressText);
    card.appendChild(progressWrap);

    const errBox = document.createElement('div');
    errBox.className = 'update-error hidden';
    card.appendChild(errBox);

    const actions = document.createElement('div');
    actions.className = 'update-actions';

    const laterBtn = document.createElement('button');
    laterBtn.type = 'button';
    laterBtn.className = 'btn';
    laterBtn.textContent = 'Позже';

    const installBtn = document.createElement('button');
    installBtn.type = 'button';
    installBtn.className = 'btn primary';
    installBtn.textContent = 'Обновить и перезапустить';

    laterBtn.addEventListener('click', function () {
      overlay.remove();
    });

    let busy = false;
    installBtn.addEventListener('click', async function () {
      if (busy) return;
      busy = true;
      errBox.classList.add('hidden');
      progressWrap.classList.remove('hidden');
      laterBtn.disabled = true;
      installBtn.disabled = true;
      installBtn.textContent = 'Загрузка…';

      if (window.ks && typeof window.ks.onUpdateProgress === 'function') {
        window.ks.onUpdateProgress(function (p) {
          const pct = Math.max(0, Math.min(100, Number(p && p.percent) || 0));
          progressFill.style.width = pct + '%';
          progressText.textContent = 'Загрузка установщика… ' + pct + '%';
        });
      }

      try {
        const res = await window.ks.installUpdate(remote.installerUrl);
        if (res && res.ok) {
          progressFill.style.width = '100%';
          progressText.textContent = 'Запуск установщика…';
        } else {
          busy = false;
          laterBtn.disabled = false;
          installBtn.disabled = false;
          installBtn.textContent = 'Повторить';
          errBox.textContent = 'Ошибка обновления: ' + ((res && res.error) || 'не удалось скачать файл');
          errBox.classList.remove('hidden');
        }
      } catch (e) {
        busy = false;
        laterBtn.disabled = false;
        installBtn.disabled = false;
        installBtn.textContent = 'Повторить';
        errBox.textContent = 'Ошибка обновления: ' + String((e && e.message) || e);
        errBox.classList.remove('hidden');
      }
    });

    actions.appendChild(laterBtn);
    actions.appendChild(installBtn);
    card.appendChild(actions);
    overlay.appendChild(card);
    document.body.appendChild(overlay);
  }

  async function checkPcUpdate() {
    if (!window.ks || typeof window.ks.checkUpdate !== 'function') return;
    try {
      const info = await window.ks.checkUpdate();
      if (info && info.available && info.remote && info.remote.installerUrl) {
        createUpdateOverlay(info);
      }
    } catch (_e) { /* тихо игнорируем отсутствие сети */ }
  }

  window.addEventListener('DOMContentLoaded', function () {
    setTimeout(checkPcUpdate, 2200);
  });
})();
