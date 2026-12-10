<p>
  <picture>
    <source media="(prefers-reduced-motion: no-preference)" srcset="media/showcase.webp" type="image/webp">
    <img src="media/showcase.png" alt="Clip — история буфера обмена" width="1160">
  </picture>
</p>

Скопировал ссылку, потом картинку, потом файл? Открой историю с клавиатуры, найди нужное и вставь.

**[Скачать действующий Буфер](https://github.com/svlktv/buffer/releases/latest)** · [Исходники Буфера](https://github.com/svlktv/buffer)

## Возможности

- **Верни нужное за пару нажатий.** Открой историю через Win + V. Начни печатать, чтобы найти фрагмент текста, ссылку или имя файла.
- **Оставь важное под рукой.** Закрепи шаблоны, команды и ссылки, к которым возвращаешься. Картинки проще узнать по миниатюрам.
- **История остаётся на компьютере.** Текущий Буфер хранит её локально и использует шифрование Windows для учётной записи.

## Пример

**От поиска до вставки.** Открой историю с клавиатуры, начни печатать и выбери нужный фрагмент. Чтобы возвращаться к нему постоянно, закрепи запись.

<p align="center">
  <a href="https://github.com/svlktv/buffer/blob/main/docs/media/workflow.gif"><img src="media/current-app.png" width="820" alt="Поиск и выбор записи в действующем Буфере"></a>
  <br>
  <a href="https://github.com/svlktv/buffer/blob/main/docs/media/workflow.gif">Посмотреть запись экрана</a>
</p>

## Переход в native.

Clip задуман как следующая версия Буфера. Планируем взять существующее ядро на Rust и переработать интерфейс истории под native., включая поиск, превью записей и настройки. Открытие через <kbd>Win</kbd> + <kbd>V</kbd>, закрепление и локальная история входят в план.

Установщик и история выпусков пока доступны в [текущем Буфере](https://github.com/svlktv/buffer/releases).

## В составе native.

[Срез](https://github.com/native-rs/srez)

[Весь каталог](https://github.com/native-rs#компоненты)
