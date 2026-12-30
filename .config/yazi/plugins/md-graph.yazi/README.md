# md-graph для Yazi на macOS

Локальный предпросмотр Markdown. Yazi передаёт путь и размер панели программе `render`.
Она форматирует текст в скрытом WKWebView и записывает текущую и следующую страницы в кэш Yazi. Тема подобрана под Catppuccin Mocha. Страницы сохраняются в виде PNG с правами 0600. После правок стилей или движка измените номер версии в префиксе кэша в `main.lua`.

## Управление

- `J` и `K` листают страницы. После изменения ширины разбиение на страницы пересчитывается.
- `T` разворачивает и восстанавливает панель с помощью [toggle-pane](https://github.com/yazi-rs/plugins/tree/main/toggle-pane.yazi).
- `Enter` открывает исходный файл с обычными настройками Yazi.

Файлы в UTF-8 до 2 МиБ включительно. Работает с локальными файлами Markdown в терминалах, которые поддерживают графику, например Ghostty. В Apple Terminal, при слишком узкой панели и при сбое рендера Yazi использует текстовый просмотр. Для диаграмм используйте блок кода с меткой `mermaid`. При ошибке Mermaid видны сообщение и код проблемной схемы. Содержимое HTML показывается в виде текста. Вместо картинок по ссылкам выводится их описание. Сетевые запросы из документа запрещены.

## Сборка

В папке плагина с установленными Xcode Command Line Tools выполните

```sh
swiftc -swift-version 6 -O render.swift -o render
```

В каталоге `vendor` лежат готовые браузерные сборки npm и их лицензии. Для работы плагина Node.js и npm не нужны.

| Пакет | Версия | Файл в пакете |
| --- | --- | --- |
| markdown-it | 15.2.2 | dist/browser/markdown-it.umd.min.js |
| mermaid | 13.0.0 | dist/mermaid.min.js |
| @highlightjs/cdn-assets | 11.13.0 | highlight.min.js |

## Подключение на другом Mac

Скопируйте папку `md-graph.yazi` в `~/.config/yazi/plugins` и соберите программу на целевом Mac. Установите `ya pkg add yazi-rs/plugins:toggle-pane` для клавиши `T`. Добавьте параметры в существующие секции `yazi.toml` и `keymap.toml`, не дублируя их.

```toml
# yazi.toml
[preview]
max_width = 4096
max_height = 3072

[plugin]
prepend_previewers = [
  { url = "local://*.{md,markdown,mdown,mkd,mkdn}", run = "md-graph" },
]
```

```toml
# keymap.toml
[[mgr.prepend_keymap]]
on = "T"
run = "plugin toggle-pane max-preview"
desc = "Maximize or restore preview"
```
