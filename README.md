<picture>
  <source media="(prefers-color-scheme: dark)" srcset="media/clip-dark.svg">
  <img src="media/clip-light.svg" alt="Clip — история буфера обмена" width="100%">
</picture>

<picture><source media="(prefers-color-scheme: dark)" srcset="media/logo-dark.svg"><img src="media/logo-light.svg" width="24" height="24" alt=""></picture> Скопировал ссылку, потом картинку, потом файл? Открой историю с клавиатуры, найди нужное и вставь.

## Clip 0.9.3 · предварительная сборка

**[Скачать Clip 0.9.3 Preview для Windows 11 x64](https://github.com/native-rs/clip/releases/download/v0.9.3/Clip-Preview-Setup-0.9.3-x64.exe)** · [SHA-256](https://github.com/native-rs/clip/releases/download/v0.9.3/Clip-Preview-Setup-0.9.3-x64.exe.sha256) · [Все выпуски](https://github.com/native-rs/clip/releases)

Вызови историю через Win + V или Ctrl + Alt + V. Введи часть текста или выбери фильтр. Стрелками выбери запись и нажми Enter. Запись попадёт в буфер. Если Clip показывает «Вставить», он попробует сразу вставить её в ранее активное стандартное поле Windows. В остальных приложениях нажми Ctrl + V. Нажми на булавку справа от записи и выбери «Важное» в фильтре. В настройках можно приостановить сохранение новых записей. В шапке появится кнопка снимка, если установлен Срез и разрешена связь. При захвате окно Clip скрывается.

![История Clip в тёмной теме на Windows](docs/history.png)

Из меню в трее можно запустить Срез или открыть Hub, если они установлены и связаны.

[Проверки Windows](https://github.com/native-rs/clip/actions/workflows/windows.yml) · [Предыдущий Буфер 0.6.1](https://github.com/svlktv/buffer/releases/tag/v0.6.1)

### Переход с Буфера

Закрой Буфер перед обновлением. Clip продолжает использовать его папку, внутреннее имя Buffer.exe, идентификатор установки, сочетания клавиш и историю Windows DPAPI. Обе версии используют одну блокировку процесса. При удалении история остаётся на компьютере. Если история не читается, программа не должна перезаписывать её.

### Сборка

Исходники перенесены из [Буфера](https://github.com/svlktv/buffer/tree/629c9d32a2f260ad49bb40f6f1b65404e5f33ada). Windows 11 x64, GPUI, Rust, Inno Setup. Скрипт сборки и проверок лежит в [.github/workflows/windows.yml](.github/workflows/windows.yml). Для повторной генерации графики установи Pillow и PyMuPDF и выполни `python make_assets.py`. Тема и знак взяты из Design 2.5.
