# Changelog

## Unreleased

- Make links to headings and other places in the document, as in a table of contents, work in PDFs.
- Draw local SVG files, images inside links, and images in HTML such as `<p align="center"><img src="logo.svg" width="200"></p>`, with the width of the tag. They were shown as text.
- Draw the images of a paragraph that can be read when others cannot, and show a broken image as its text instead of an error.
- Color bold and italic text on computers without installed fonts too, where it looked like plain text.
- Keep `<s>`, `<strike>`, `<picture>`, and other inline HTML in the line of its text.
- Keep the place in the native preview: the text moved a little each time the window was drawn again or the file was reloaded.
- Read a watched file that was deleted and made again once instead of twice.

## 0.1.2 - 2026-12-28

- Export PDF pages with searchable text and bookmarks: `heze notes.md --export notes.pdf`, or `Renderer#render_pdf`.
- Give documents a margin, size headings clearly without their `#` markers, and drop the gaps for blank lines.
- Draw what a quote contains, such as lists and code, beside a bar.
- Wrap and style the text in table cells, and follow the alignment of the columns.
- Join the source lines of a paragraph, keep `<br>` and trailing-space line breaks, and keep the lines of `<pre>`.
- Leave out YAML front matter.
- Color keywords instead of names in code blocks, which is easier to read.
- Draw lists with aligned lines, checkboxes for tasks, and the code, tables, and images inside their items. A long list draws only
  the items in view.
- Show footnotes at the end of the document; their text was missing.
- Show alerts such as `> [!NOTE]` with a title and a color.
- Link plain addresses such as `https://example.com`.
- Read Markdown inside `<details>` and other HTML wrappers.
- Make links in PDF pages clickable.
- Require Zaniah 0.10 or newer.

## 0.1.1 - 2026-12-24

- Export a whole document with `--full` or `render(document, full: true)`.
- Style bold, italic, code, strikethrough, and link text in Markdown, and show the address of an autolink once.
- Accept the SVG features that the installed Zaniah supports, including gradients and masks, and report invalid references when the file is opened.
- Report a font loading failure instead of drawing a preview without text.
- Reload SVG files in the native preview and under `--watch`.
- Draw local images that stand alone in a paragraph.
- Render Markdown tables instead of a preview error.
- Show typographic quotes, dashes, entities, task-list markers, and HTML breaks as text instead of internal names.
- Size headings by level, indent nested lists, and keep the first number of an ordered list.
- Use installed fonts for characters that the bundled font lacks, such as Japanese.
- Map nested Markdown in linear time; a 12-level list took seconds.
- Load the syntax highlighter only for documents with code blocks.
- Exit when the preview window closes, honor `--no-watch` in the directory browser, and report missing arguments, invalid sizes, and unwritable paths without a backtrace.
- Add `Heze.load` to open a Markdown or SVG file.

## 0.1.0 - 2026-09-20

- Initial release.
