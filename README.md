<picture>
  <source media="(prefers-color-scheme: dark)" srcset="media/clip-dark.svg">
  <img src="media/clip-light.svg" alt="Clip — история буфера обмена" width="100%">
</picture>

<picture><source media="(prefers-color-scheme: dark)" srcset="media/logo-dark.svg"><img src="media/logo-light.svg" width="24" height="24" alt=""></picture> Скопировал ссылку, потом картинку, потом файл? Открой историю с клавиатуры, найди нужное и вставь.

**[Скачать Clip для Windows 11 x64](https://github.com/native-rs/clip/releases/latest)** · [Все выпуски](https://github.com/native-rs/clip/releases)

В последнем выпуске **Clip-Setup-….exe** обновляет обычную установку. Для Clip из Hub нажми **Обновить** в Hub или выбери **Clip-Preview-Setup-…-x64.exe**. У каждого файла рядом есть его `.sha256`.

Если Clip запущен, открой историю через **Ctrl + Alt + V**. Если Clip закрыт, запусти его из меню «Пуск». Чтобы открывать Clip через **Win + V**, включи «Открывать по Win + V» в настройках: рядом видно, кому назначено сочетание. При чистой установке оно остаётся у Windows. После обновления выбор сохраняется.

Введи часть текста или выбери фильтр. Стрелками выбери запись и нажми Enter. Запись попадёт в буфер. Если Clip показывает «Вставить», он попробует сразу вставить её в ранее активное стандартное поле Windows. В остальных приложениях нажми Ctrl + V. Нажми на булавку справа от записи и выбери «Важное» в фильтре. В настройках можно приостановить сохранение новых записей. В шапке появится кнопка снимка, если установлен Срез и разрешена связь. При захвате окно Clip скрывается.

## Как выглядит Clip

В **[Clip 0.9.12](https://github.com/native-rs/clip/releases/tag/v0.9.12)** миниатюры по-прежнему помещаются целиком. Фильтр «Изображения» показывает две колонки: стрелки выбирают картинку, Enter возвращает оригинал в буфер.

[![Clip 0.9.12: история с крупной миниатюрой](https://raw.githubusercontent.com/native-rs/design/c7852705e991ed4e9824e1019caef6f6f80508c2/docs/screens/releases/clip-0.9.12-history.png)](https://github.com/native-rs/design/blob/c7852705e991ed4e9824e1019caef6f6f80508c2/docs/screens/releases/clip-0.9.12-history.png)

[![Clip 0.9.12: панорама и вертикальный снимок целиком в сетке](https://raw.githubusercontent.com/native-rs/design/c7852705e991ed4e9824e1019caef6f6f80508c2/docs/screens/releases/clip-0.9.12-images.png)](https://github.com/native-rs/design/blob/c7852705e991ed4e9824e1019caef6f6f80508c2/docs/screens/releases/clip-0.9.12-images.png)

[Контур светлой панели](https://github.com/native-rs/design/blob/c7852705e991ed4e9824e1019caef6f6f80508c2/docs/screens/releases/clip-0.9.10-light-fringe.png) · [Контур тёмной панели](https://github.com/native-rs/design/blob/c7852705e991ed4e9824e1019caef6f6f80508c2/docs/screens/releases/clip-0.9.10-dark-fringe.png). Те же кадры сняты заново в 0.9.12 и побайтово совпадают с 0.9.10. Бирюзовый фон вокруг окна принадлежит тесту, а не Clip.

Это реальные окна после установки EXE, не режим `--preview` и не макет. [Проверены](https://github.com/native-rs/clip/actions/runs/51547972636/job/159319837037) пропорции, все четыре угла панорамы, портрета и обычного изображения, восстановление исходных PNG. [Сочетания и контур](https://github.com/native-rs/design/blob/c7852705e991ed4e9824e1019caef6f6f80508c2/docs/screens/releases/2026-12-24.md#clip-0912) повторно проверены на Windows Server 2025 x64 без обязательных Hub и Shell. На Windows 11 ARM64 при 100% и 150% подтверждены установка и запуск x64-процесса; системное окно перекрыло контрольное окно ещё до запуска Clip, интерактивная проверка Win+V и контура не состоялась. Проверка на физической Windows 11 x64 остаётся незакрытой. [Общая галерея](https://github.com/native-rs/design/blob/main/docs/released-ui.md#clip) · [макет](https://github.com/native-rs/design/blob/main/docs/desktop.md#история--clip) · архивы: [0.9.10](https://github.com/native-rs/design/blob/c7852705e991ed4e9824e1019caef6f6f80508c2/docs/screens/releases/2026-12-23.md#clip-0910), 0.9.9 ([история](docs/ui/v0.9.9/history.png), [сетка](docs/ui/v0.9.9/images.png)).

### Что переключает Hub

| Установка Clip | Что происходит с Win + V |
| --- | --- |
| Из Hub (native-setup), Clip 0.9.8 и Hub 0.6.14 | Отключение связи освобождает сочетание у работающего Clip. При включении Clip возвращает его только с ранее данным согласием. Hub показывает результат после ответа приложения. |
| Обычный Clip-Setup (Inno) или версия, которую Hub не распознал | Переключатель меняет только связь компонентов. Win + V настраивается в самом Clip. |

Hub подтверждает смену владельца клавиши только для проверенных сборок. Начиная с 0.9.12, процесс выпуска предусматривает подписанный манифест точных байтов нативного установщика и установленного Buffer.exe, который поддерживающая его версия Hub может проверить без списка будущих версий. Старый Hub продолжает действовать по своим правилам; подпись не включает Win + V без твоего согласия. Собственное сочетание **Ctrl + Alt + V** работает и без Hub или Shell. [Что поддерживает Hub 0.6.14](https://github.com/native-rs/hub/releases/tag/v0.6.14).

Из меню в трее можно запустить Срез или открыть Hub, если они установлены и связаны.

[Проверки Windows](https://github.com/native-rs/clip/actions/workflows/windows.yml) · [Предыдущий Буфер 0.6.1](https://github.com/svlktv/buffer/releases/tag/v0.6.1)

### Переход с Буфера

Закрой Буфер перед обновлением. Clip продолжает использовать его папку, внутреннее имя Buffer.exe, идентификатор установки, сочетания клавиш и историю Windows DPAPI. Обе версии используют одну блокировку процесса. При удалении история остаётся на компьютере. Если история не читается, программа не должна перезаписывать её.

### Сборка

Исходники перенесены из [Буфера](https://github.com/svlktv/buffer/tree/629c9d32a2f260ad49bb40f6f1b65404e5f33ada). Windows 11 x64, GPUI, Rust, Inno Setup. Скрипт сборки и проверок лежит в [.github/workflows/windows.yml](.github/workflows/windows.yml). Для повторной генерации графики установи Pillow и PyMuPDF и выполни `python make_assets.py`. В выпущенном Clip 0.9.12 общие элементы GPUI используют [SDK с токенами Design 2.11](https://github.com/native-rs/sdk/tree/67d01a2783b73f288c7a04e0262c3ce936ded147/crates/native-ui); [ревизии SDK и Bridge закреплены в сборке](https://github.com/native-rs/clip/blob/v0.9.12/Cargo.toml). Знак для Windows собирается из [assets/clip.svg](assets/clip.svg); происхождение графики указано в [media/NOTICE.md](media/NOTICE.md).
