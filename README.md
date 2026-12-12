<picture>
  <source media="(prefers-color-scheme: dark)" srcset="media/clip-dark.svg">
  <img src="media/clip-light.svg" alt="Clip — история буфера обмена" width="100%">
</picture>

<picture><source media="(prefers-color-scheme: dark)" srcset="media/logo-dark.svg"><img src="media/logo-light.svg" width="24" height="24" alt=""></picture> Скопировал ссылку, потом картинку, потом файл? Открой историю с клавиатуры, найди нужное и вставь.

## Clip 0.8.0 · предварительная сборка

Вызови историю через Win + V или Ctrl + Alt + V. Найди текст, снимок или файл, закрепи важное и вставь запись. Нажми булавку у строки и выбери «Закреплённые» в фильтре. Кнопка паузы в шапке останавливает сохранение новых записей. Рядом появится кнопка снимка, если установлен Срез и разрешена связь. При захвате окно Clip скрывается.

Из меню в трее можно запустить Срез или открыть Hub, если они установлены и связаны.

[Проверки и тестовый установщик](https://github.com/native-rs/clip/actions/workflows/windows.yml) · [Предыдущий Буфер 0.6.1](https://github.com/svlktv/buffer/releases/tag/v0.6.1)

### Переход с Буфера

Закрой Буфер перед обновлением. Clip продолжает использовать его папку, внутреннее имя Buffer.exe, идентификатор установки, сочетания клавиш и историю Windows DPAPI. Обе версии используют одну блокировку процесса. При удалении история остаётся на компьютере. Если история не читается, программа не должна перезаписывать её.

### Сборка

Исходники перенесены из [Буфера](https://github.com/svlktv/buffer/tree/629c9d32a2f260ad49bb40f6f1b65404e5f33ada). Windows 11 x64, WebView2, Rust, Inno Setup. Скрипт сборки и проверок лежит в [.github/workflows/windows.yml](.github/workflows/windows.yml). Для повторной генерации графики установи Pillow и PyMuPDF и выполни `python make_assets.py`. Тема и знак взяты из Design 2.5.
