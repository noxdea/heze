---
layout: guide
title: PNG and PDF export
description: Export a viewport, a whole document, or PDF pages from the command line or Ruby.
---

## Export from the command line

```bash
heze notes.md --export notes.png --width 1200 --height 800 --theme light
```

`--export` writes a PNG instead of opening a preview. Export works without a graphical desktop and does not require `--backend headless`.

| Option | Default | Effect |
| --- | --- | --- |
| `--export PATH` | None | Write the image to this path |
| `--width N` | `900` | Image width in pixels |
| `--height N` | `1000` | Image height in pixels |
| `--full` | Off | Make the image as tall as the document, ignoring `--height` |
| `--theme NAME` | `dark` | Use `dark`, `light`, or `high_contrast` |

Use positive integer dimensions. The output is one viewport, and content below its height is outside the image. To export everything, use `--full`:

```bash
heze README.md --export readme.png --full
```

A full export holds at most 32,000,000 pixels, which is 35,555 pixels of height at the default width. Heze reports a longer document instead of cutting it.

An existing output file is overwritten. Create the destination directory before exporting there. When the input is a directory, Heze exports its first sorted Markdown file without the browser sidebar; pass a specific file to choose another document.

The renderer produces repeatable bytes for the same input, dimensions, theme, and rendering environment. Latin text uses a bundled font. Characters it lacks, such as Japanese, come from an installed font, so they and installed dependency versions can affect results across machines.

## Export a PDF

```bash
heze notes.md --export notes.pdf
```

A file name that ends in `.pdf` writes a PDF of the whole document, on A4 pages and in the `light` theme. `--width` and `--height` set the page size in points, so `--width 612 --height 792` is US Letter. The text stays searchable, links open their address or go to their heading in the document, and the headings become bookmarks.

Paragraphs, tables, and code blocks move to the next page when they do not fit. Those taller than a page continue on the next one between two lines. An SVG file becomes one page of its own size.

## Refresh an export on save

```bash
heze notes.md --export notes.png --width 1200 --height 800 --watch
```

Heze creates the initial PNG, then overwrites it when the Markdown or SVG file changes. It prints `heze: updated notes.md` after a successful refresh. Press Ctrl+C to stop. Watching a directory tracks only its first sorted Markdown file.

## Render from Ruby

Save this as `export.rb` and run `ruby export.rb`:

```ruby
require "heze"

document = Heze::Markdown.parse("# Hello\n\nRendered by Heze.")
renderer = Heze::Renderer.new(
  theme: Heze::Theme.resolve(:light),
  width: 1200,
  height: 630
)
File.binwrite("preview.png", renderer.render(document))
```

`render` returns PNG bytes. Without options, `Heze::Renderer.new` uses the dark theme and a `900 × 1000` viewport, matching the CLI defaults. `render(document, full: true)` returns the whole document.

`render_pdf(document)` returns a PDF whose pages have the renderer's width and height:

```ruby
renderer = Heze::Renderer.new(theme: Heze::Theme.resolve(:light), width: 595, height: 842)
File.binwrite("preview.pdf", renderer.render_pdf(document))
```

To read a Markdown or SVG file through Heze's encoding detection and supply its directory for local image paths:

```ruby
path = File.expand_path("notes.md")
document = Heze.load(path)
png = renderer.render(document, base_path: File.dirname(path))
File.binwrite("notes.png", png)
```

The same [Markdown rendering limits](preview.md#what-markdown-looks-like) apply to the Ruby API. Continue with [SVG files](svg.md), or return to [previewing documents](preview.md).
