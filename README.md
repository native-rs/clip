<picture>
  <source media="(prefers-color-scheme: dark)" srcset="media/clip-dark.svg">
  <img src="media/clip-light.svg" alt="Clip — история буфера обмена" width="100%">
</picture>

<picture><source media="(prefers-color-scheme: dark)" srcset="media/logo-dark.svg"><img src="media/logo-light.svg" width="24" height="24" alt=""></picture> Скопировал ссылку, потом картинку, потом файл? Открой историю с клавиатуры, найди нужное и вставь.

**[Скачать Clip для Windows 11 x64](https://github.com/native-rs/clip/releases/latest)** · [Все выпуски](https://github.com/native-rs/clip/releases)

В последнем выпуске **Clip-Setup-….exe** обновляет обычную установку. Для Clip из Hub нажми **Обновить** в Hub или выбери **Clip-Preview-Setup-…-x64.exe**. У каждого файла рядом есть его `.sha256`.

Открой историю через **Ctrl + Alt + V**. Если хочешь открывать Clip через **Win + V**, включи это сочетание в настройках. При чистой установке оно остаётся у Windows. 

Введи часть текста или выбери фильтр. Стрелками выбери запись и нажми Enter. Запись попадёт в буфер. Если Clip показывает «Вставить», он попробует сразу вставить её в ранее активное стандартное поле Windows. В остальных приложениях нажми Ctrl + V. Нажми на булавку справа от записи и выбери «Важное» в фильтре. В настройках можно приостановить сохранение новых записей. В шапке появится кнопка снимка, если установлен Срез и разрешена связь. При захвате окно Clip скрывается.

## Как выглядит Clip

![Clip 0.9.8: поиск, фильтры, список и миниатюра изображения](docs/ui/v0.9.8/history.png)

**Кадр 0.9.8.** Окно Windows-сборки из [тега v0.9.8](https://github.com/native-rs/clip/releases/tag/v0.9.8), запущенной с демонстрационной историей (`--preview`). [Исходный снимок проверки](https://github.com/native-rs/clip/actions/runs/50475085153/artifacts/17304419670). Это не снимок после установки и не проверка вставки в стороннее приложение. Для проектирования используй [макет «История · Clip» в Design](https://github.com/native-rs/design/blob/main/docs/desktop.md#история--clip); [старый снимок 0.9.3](docs/history.png) оставлен для сравнения.

### Что переключает Hub

| Установка Clip | Что происходит с Win + V |
| --- | --- |
| Из Hub (native-setup), Clip 0.9.8 и Hub 0.6.14 | Отключение связи освобождает сочетание у работающего Clip. При включении Clip возвращает его только с ранее данным согласием. Hub показывает результат после ответа приложения. |
| Обычный Clip-Setup (Inno) или версия, которую Hub не распознал | Переключатель меняет только связь компонентов. Win + V настраивается в самом Clip. |

Собственное сочетание **Ctrl + Alt + V** работает и без Hub или Shell. [Что поддерживает Hub 0.6.14](https://github.com/native-rs/hub/releases/tag/v0.6.14).

Из меню в трее можно запустить Срез или открыть Hub, если они установлены и связаны.

[Проверки Windows](https://github.com/native-rs/clip/actions/workflows/windows.yml) · [Предыдущий Буфер 0.6.1](https://github.com/svlktv/buffer/releases/tag/v0.6.1)

### Переход с Буфера

Закрой Буфер перед обновлением. Clip продолжает использовать его папку, внутреннее имя Buffer.exe, идентификатор установки, сочетания клавиш и историю Windows DPAPI. Обе версии используют одну блокировку процесса. При удалении история остаётся на компьютере. Если история не читается, программа не должна перезаписывать её.

### Сборка

Исходники перенесены из [Буфера](https://github.com/svlktv/buffer/tree/629c9d32a2f260ad49bb40f6f1b65404e5f33ada). Windows 11 x64, GPUI, Rust, Inno Setup. Скрипт сборки и проверок лежит в [.github/workflows/windows.yml](.github/workflows/windows.yml). Для повторной генерации графики установи Pillow и PyMuPDF и выполни `python make_assets.py`. В выпущенном Clip 0.9.8 общие элементы GPUI используют [токены Design 2.9.0 из SDK](https://github.com/native-rs/clip/blob/v0.9.8/vendor/native-ui/tokens/SOURCE). Знак для Windows собирается из [assets/clip.svg](assets/clip.svg); происхождение графики указано в [media/NOTICE.md](media/NOTICE.md).
