<p align="center">
  <a href="media/showcase.webp">
    <picture>
      <source media="(prefers-reduced-motion: no-preference)" srcset="media/showcase.webp" type="image/webp">
      <img src="media/showcase.png" alt="Clip · Верни всё, что уже копировал" width="1160">
    </picture>
  </a>
</p>

<h1 align="center">Clip · Верни всё, что уже копировал</h1>

<p align="center">
  Скопировал ссылку, потом картинку, потом файл? Открой историю с клавиатуры, найди нужное и вставь.
</p>

<p align="center">
  <a href="https://github.com/svlktv/buffer/releases/latest"><img src="media/cta-1.png" width="199" height="39" alt="Скачать текущий Буфер"></a>
  <a href="https://github.com/svlktv/buffer"><img src="media/cta-2.png" width="172" height="39" alt="Текущие исходники"></a>
</p>

<p align="center">
  <img src="media/status-1.png" width="93" height="27" alt="Windows 11">
  <img src="media/status-2.png" width="223" height="27" alt="Переход в native. запланирован">
</p>

<p align="center">
  <a href="#возможности">Возможности</a> · <a href="#пример">Сценарий</a> · <a href="#переход-в-native">Переход в native.</a> · <a href="media/showcase.webp">Открыть анимацию</a> · <a href="media/logo.png">Логотип</a>
</p>

## Возможности

<table>
  <tr><td width="33%" valign="top"><strong>Верни нужное за пару нажатий</strong><br>Открой историю через Win + V. Начни печатать, чтобы найти фрагмент текста, ссылку или имя файла.</td><td width="33%" valign="top"><strong>Оставь важное под рукой</strong><br>Закрепи шаблоны, команды и ссылки, к которым возвращаешься. Картинки проще узнать по миниатюрам.</td><td width="33%" valign="top"><strong>История остаётся на компьютере</strong><br>Текущий Буфер хранит её локально и использует шифрование Windows для учётной записи.</td></tr>
</table>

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
